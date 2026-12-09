#!/usr/bin/env python3
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
"""The exit paths of a BUILT app with the Laya model, while the model is still loading.

    app_exit_check.py APP WORK_DIR [--only selftest,selftest-home,headless,terminate] [--no-hang]

APP is the input method app built with the model (build_app.sh with LAYA_ORT_DIR and
ZHIYI_LAYA_MODEL_DIR); WORK_DIR a folder that does not exist yet (made, and removed on success).

The load is held by a model folder of links to the app's model files plus a FIFO named
rl_agent_config.json (ZHIYI_RESOURCE_DIR points the app there): the loader thread stays inside the
load until this script closes the other end. So each path is checked without letting exit() run
under a load, which would crash:

  selftest   --selftest (main.swift, ProcessExit.end); also: its scratch folder is removed only
             after the load ended
  selftest-home  --selftest with ZHIYI_HOME set, as build_app.sh runs it: no scratch folder, so
             the only wait is main.swift's
  headless   --headless-typing (ProcessExit.end)
  terminate  --lifecycle-child, which sends itself SIGTERM: NSApplication terminate:
             (AppDelegate.applicationWillTerminate). Needs a login session (window server).

For each: (released) the process has done its work and is still there while the load is held, and
ends with status 0 once it is let go; (hang) the load is never let go: the process ends by itself
after the limit of ProcessExit with status 0 and its whole output (stdout is a pipe: flushed).

Nothing is installed; HOME, TMPDIR and ZHIYI_HOME are under WORK_DIR, except that --selftest is run
without ZHIYI_HOME: it then makes zhiyi-selftest-<pid> in the user's temporary folder (Foundation's
NSTemporaryDirectory does not follow TMPDIR) and removes it; this script removes that one folder if
the process did not. Only processes this script started are ever signalled.
Exit status: 0 all passed, 1 a check failed, 2 usage.
"""

import errno
import glob
import os
import pty
import select
import shutil
import subprocess
import sys
import time

MODEL_FILES = ["laya.feather.onnx", "tokenizer.json", "unified_vocab.json", "next_rows.json"]
CASE = "nihao{space}"


class Failed(Exception):
    pass


def check(condition, what):
    if not condition:
        raise Failed(what)
    print("  ok  " + what)


class Run:
    def __init__(self, app, work, path, terminal):
        self.work = work
        for name in ("home", "tmp", "res/laya"):
            os.makedirs(os.path.join(work, name))
        resources = os.path.join(app, "Contents", "Resources")
        for name in MODEL_FILES:
            os.symlink(os.path.join(resources, "laya", name), os.path.join(work, "res", "laya", name))
        if os.path.isdir(os.path.join(resources, "ngram")):
            os.symlink(os.path.join(resources, "ngram"), os.path.join(work, "res", "ngram"))
        self.gate = os.path.join(work, "res", "laya", "rl_agent_config.json")
        os.mkfifo(self.gate, 0o600)
        executable = glob.glob(os.path.join(app, "Contents", "MacOS", "*"))[0]
        env = {
            "PATH": "/usr/bin:/bin",
            "HOME": os.path.join(work, "home"),
            "TMPDIR": os.path.join(work, "tmp"),
            "ZHIYI_RESOURCE_DIR": os.path.join(work, "res"),
            "ZHIYI_LOG_STDERR": "1",
        }
        if path != "selftest":  # without it the self-test makes (and removes) its own
            env["ZHIYI_HOME"] = os.path.join(work, "home")
        if path.startswith("selftest"):
            arguments, self.marker = ["--selftest"], "selftest: PASSED"
        else:
            if path == "headless":
                cases = os.path.join(work, "cases.txt")
                with open(cases, "w", encoding="utf-8") as f:
                    f.write(CASE + "\n")
                arguments, self.marker = ["--headless-typing", "--cases", cases], '"line":"%s"' % CASE
            else:
                arguments, self.marker = ["--lifecycle-child"], "lifecycle-child: typed and composing"
        self.output = b""
        if terminal:  # a terminal, so that the app's stdout is line buffered: its progress is seen
            self.fd, slave = pty.openpty()
            self.process = subprocess.Popen([executable] + arguments, env=env, stdin=subprocess.DEVNULL,
                                            stdout=slave, stderr=slave, close_fds=True)
            os.close(slave)
        else:  # a pipe: stdout is block buffered, and only a flush before _exit delivers it
            self.process = subprocess.Popen([executable] + arguments, env=env, stdin=subprocess.DEVNULL,
                                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            self.fd = self.process.stdout.fileno()
        self.writer = None
        self.scratch = None
        if path == "selftest":
            user_tmp = subprocess.check_output(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], text=True).strip()
            self.scratch = os.path.join(user_tmp, "zhiyi-selftest-%d" % self.process.pid)

    def read(self, seconds):
        end = time.monotonic() + seconds
        while True:
            ready, _, _ = select.select([self.fd], [], [], 0.05)
            if ready:
                try:
                    data = os.read(self.fd, 65536)
                except OSError:
                    data = b""
                if data:
                    self.output += data
                    continue
                time.sleep(0.02)
            if time.monotonic() >= end:
                return

    def text(self):
        return self.output.decode("utf-8", "replace")

    def wait_for(self, predicate, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if predicate():
                return True
            self.read(0.05)
        return predicate()

    def arrive(self):
        """The writing end of the gate opens only once the loader reads it."""
        try:
            self.writer = os.open(self.gate, os.O_WRONLY | os.O_NONBLOCK)
        except OSError as error:
            if error.errno != errno.ENXIO:
                raise
        return self.writer is not None

    def release(self):
        os.write(self.writer, b"{}")
        os.close(self.writer)
        self.writer = None

    def finish(self, seconds):
        self.wait_for(lambda: self.process.poll() is not None, seconds)
        self.read(0.2)
        return self.process.poll()

    def close(self):
        if self.process.poll() is None:
            self.process.kill()  # only the process started above
            self.process.wait()
        if self.writer is not None:
            os.close(self.writer)
        if self.scratch and os.path.isdir(self.scratch):
            shutil.rmtree(self.scratch, ignore_errors=True)  # of the process above, by its pid


def released(run, path):
    arrived = run.wait_for(run.arrive, 60)
    # A status here: the process ended before this script reached the loader, so it did not wait.
    check(arrived, "%s: the loader is inside the load (process status %s)" % (path, run.process.poll()))
    check(run.wait_for(lambda: run.marker in run.text(), 120), "%s: the work is done, the load held" % path)
    run.read(2.0)  # long enough for an exit that does not wait
    check(run.process.poll() is None, "%s: the process waits for the load (status %s)" % (path, run.process.poll()))
    if path == "selftest":
        check(os.path.isdir(run.scratch), "selftest: its scratch folder is still there while the model loads")
    run.release()
    status = run.finish(30)
    check(status == 0, "%s: ends with status 0 once the load is done (status %s)" % (path, status))
    check("model loaded from" in run.text(), "%s: the model did load" % path)
    check("still running at exit" not in run.text(), "%s: it did not give up" % path)
    if path == "selftest":
        check(not os.path.exists(run.scratch), "selftest: its scratch folder is removed")


def hang(run, path):
    started = time.monotonic()
    check(run.wait_for(run.arrive, 60), "%s hang: the loader is inside the load" % path)
    status = run.finish(90)
    seconds = time.monotonic() - started
    check(status == 0, "%s hang: ends by itself with status 0 (status %s after %.1f s)" % (path, status, seconds))
    check(seconds >= 7, "%s hang: not before the limit (%.1f s)" % (path, seconds))
    check(run.marker in run.text(), "%s hang: the output is whole (flushed before _exit)" % path)
    check("still running at exit" in run.text(), "%s hang: the engine says why" % path)
    if path == "selftest":
        check(not os.path.exists(run.scratch), "selftest hang: its scratch folder is removed")


def main(arguments):
    only = ["selftest", "selftest-home", "headless", "terminate"]
    hangs = True
    if "--no-hang" in arguments:
        arguments.remove("--no-hang")
        hangs = False
    if "--only" in arguments:
        index = arguments.index("--only")
        only = arguments[index + 1].split(",")
        del arguments[index:index + 2]
    if len(arguments) != 2 or os.path.exists(arguments[1]):
        print(__doc__)
        return 2
    app, work = os.path.abspath(arguments[0]), os.path.abspath(arguments[1])
    if not os.path.isfile(os.path.join(app, "Contents", "Resources", "laya", "laya.feather.onnx")):
        print("app_exit_check: %s has no model" % app)
        return 2
    failures = 0
    for path in only:
        for kind in ["released"] + (["hang"] if hangs else []):
            folder = os.path.join(work, "%s-%s" % (path, kind))
            run = Run(app, folder, path, terminal=kind == "released")
            try:
                (released if kind == "released" else hang)(run, path)
            except Failed as failure:
                failures += 1
                print("  FAIL " + str(failure))
                print("    " + "\n    ".join(run.text().splitlines()[-8:]))
            finally:
                run.close()
    os.makedirs(work, exist_ok=True)
    if failures == 0:
        shutil.rmtree(work)
    print("app_exit_check: %s" % ("PASSED" if failures == 0 else "FAILED (%d)" % failures))
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
