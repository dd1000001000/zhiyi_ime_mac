#!/usr/bin/env python3
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Learning mode with the offline translation model, end to end through the headless typing mode of a
# BUILT app (the real adapter, engine, bridge and translator; a fake text field and window):
#
#   /usr/bin/python3 -I translator_check.py APP.app --server SERVER [--model MODEL.gguf]
#
#   APP      an app whose engine was configured with -DZHIYI_TRANSLATION=ON. It is not changed: a
#            copy of it in a temporary folder gets SERVER as Contents/Helpers/llama-server.
#   SERVER   without --model: the stand-in of the translator's tests
#            (<build>/mac/core/tests/translation/mac_translation_fake_llama_server, a build with
#            -DCXXIME_BUILD_TESTS=ON), whose "translation" of X is "tr:X". With --model: the real
#            llama-server (scripts/llama_server_pos/build_macos.sh).
#   MODEL    a released translation model; the translations that arrive are printed.
#
# Checked: translations arrive after the page is shown and fill it without moving the page or the
# highlight; Ctrl+1 (and, swapped, 1) types the translation with the automatic space; nothing is
# typed before it has arrived; a language pack's word keeps the pack's translation; the horizontal
# layout starts one as the vertical does (Windows 1.8.3), learning.translator off starts no server; no server is left when the input method
# quits, gets SIGTERM or is killed with SIGKILL (the headless process has no SIGTERM handler: that
# run shows the server's own watch of its parent, not the input method's exit sequence, which is
# mac/bridge/tests/zhiyi_bridge_translation_test, as is the data folder move).
#
# Everything is under a temporary folder (HOME, TMPDIR and ZHIYI_HOME of the app too), which is
# removed. Only processes started from the copy of the app are ever signalled. Exit status: 0 all
# passed, 1 a check failed, 2 wrong usage.
import argparse
import json
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SENSE, LABEL = "\x1e", "\x1f"
failures = []


def check(condition, what):
    if not condition:
        failures.append(what)
        print("FAIL: " + what)
    return condition


def has_letter(text):
    return any(c.isalpha() for c in text)


def first_sense(gloss):
    return gloss.split(SENSE)[0].split(LABEL)[-1]


def readable(gloss):
    return gloss.replace(LABEL, " ").replace(SENSE, "; ").strip()


class App:
    def __init__(self, scratch, app, server, model):
        self.scratch = scratch
        self.model = model
        copy = os.path.join(scratch, os.path.basename(os.path.normpath(app)))
        subprocess.run(["/bin/cp", "-Rc", app, copy], check=True)
        helpers = os.path.join(copy, "Contents", "Helpers")
        os.makedirs(helpers, exist_ok=True)
        self.server = os.path.join(helpers, "llama-server")
        if os.path.lexists(self.server):
            os.remove(self.server)
        shutil.copyfile(server, self.server)
        os.chmod(self.server, 0o755)
        with open(os.path.join(copy, "Contents", "Info.plist"), "rb") as file:
            info = plistlib.load(file)
        self.support = info["ZhiyiAppSupportDir"]
        self.exe = os.path.join(copy, "Contents", "MacOS", info["CFBundleExecutable"])
        self.runs = 0

    def home(self, config, behaviour=None, pack=False):
        """A fresh user folder with the settings, the model and, if asked, the test pack."""
        self.runs += 1
        home = os.path.join(self.scratch, "h%d" % self.runs)
        user = os.path.join(home, "Library", "Application Support", self.support)
        version = os.path.join(user, "translator", "v1")
        os.makedirs(version)
        config = dict(config)
        config["laya"] = {"rank": False, "compose": False, "next_words": False}
        with open(os.path.join(user, "default.json"), "w", encoding="utf-8") as file:
            json.dump(config, file)
        name = os.path.basename(self.model) if self.model else "model.gguf"
        path = os.path.join(version, name)
        if self.model:
            subprocess.run(["/bin/cp", "-c", self.model, path], check=True)
        else:
            with open(path, "wb") as file:
                file.write(b"not a model: the stand-in server reads none")
            with open(path + ".behaviour", "w", encoding="utf-8") as file:
                file.write("".join("%s=%s\n" % item for item in (behaviour or {}).items()))
        with open(os.path.join(user, "translator", "translator.json"), "w", encoding="utf-8") as file:
            json.dump({"version": 1, "dir": "v1", "model": name, "prompt": "zhiyi-mt-1", "name": "test"}, file)
        if pack:
            os.makedirs(os.path.join(user, "glossary"))
            subprocess.run([sys.executable, "-I", os.path.join(HERE, "fixtures", "make_gloss.py"),
                            os.path.join(HERE, "fixtures", "m6_zh-en.gloss.tsv"),
                            os.path.join(user, "glossary", "zh-en.gloss")], check=True)
        return home, path + ".log"

    def start(self, home, cases):
        path = os.path.join(home, "cases.txt")
        with open(path, "w", encoding="utf-8") as file:
            file.write("".join(case + "\n" for case in cases))
        environment = {"PATH": "/usr/bin:/bin", "HOME": home, "TMPDIR": home, "ZHIYI_HOME": home}
        return subprocess.Popen([self.exe, "--headless-typing", "--cases", path], env=environment,
                                stdout=open(os.path.join(home, "out.jsonl"), "wb"),
                                stderr=open(os.path.join(home, "err"), "wb"))

    def run(self, home, cases):
        process = self.start(home, cases)
        try:
            status = process.wait(timeout=300)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
            status = "timeout"
        with open(os.path.join(home, "out.jsonl"), encoding="utf-8") as file:
            rows = [json.loads(line) for line in file]
        check(status == 0 and len(rows) == len(cases),
              "%r: exit %s, %d of %d cases answered, errors %s" %
              (cases, status, len(rows), len(cases), [r.get("error") for r in rows if r.get("error")]))
        check(self.gone(), "%r: no translation server is left after the app quit" % cases)
        if len(rows) != len(cases):
            raise SystemExit(self.give_up(home))
        return rows

    def give_up(self, home):
        with open(os.path.join(home, "err"), "rb") as file:
            sys.stdout.write(file.read().decode("utf-8", "replace")[-3000:])
        print("translator_check: the app did not answer (was it built with ZHIYI_TRANSLATION=ON?)")
        return 1

    def servers(self):
        """The processes started from this copy's server program."""
        out = subprocess.run(["/bin/ps", "-axww", "-o", "pid=,command="], capture_output=True, text=True,
                             check=True, errors="replace").stdout
        found = []
        for line in out.splitlines():
            pid, _, command = line.strip().partition(" ")
            if command.lstrip().startswith(self.server + " "):
                found.append(int(pid))
        return found

    def gone(self, limit=8.0):
        deadline = time.monotonic() + limit
        while self.servers():
            if time.monotonic() > deadline:
                return False
            time.sleep(0.05)
        return True

    def end_leftovers(self):
        for pid in self.servers():
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass


def starts(log):
    if not os.path.exists(log):
        return 0
    with open(log, encoding="utf-8") as file:
        return sum(1 for line in file if json.loads(line).get("event") == "start")


def show(row):
    print("  %-34s highlight %s -> %s, page %s -> %s, waited %s ms" %
          (row["line"], row["before_wait"]["highlighted"], row.get("highlighted", "-"),
           row["before_wait"]["page"], row.get("page") or "-", row["wait_ms"]))
    for text, before, after in zip(row.get("candidates", []), row["before_wait"]["glosses"], row.get("glosses", [])):
        print("      %s\t%s" % (text, readable(after)))


def filled_in_place(row, highlighted, page, real):
    """The late translations: none when the wait began, all there at its end, nothing else moved."""
    before = row["before_wait"]
    line = row["line"]
    check(row["candidates"] == before["candidates"] and row["candidates"], line + ": the same candidates")
    check(before["highlighted"] == highlighted and row["highlighted"] == highlighted,
          line + ": the highlight stays on row %d (%s, %s)" % (highlighted + 1, before["highlighted"], row["highlighted"]))
    check(before["page"] == row["page"] and row["page"].startswith("%d/" % page),
          line + ": page %d stays (%s, %s)" % (page, before["page"], row["page"]))
    check(not any(before["glosses"]), line + ": no translation yet when the page was shown")
    typed = row["marked"].replace("'", "")
    for text, gloss, drawn in zip(row["candidates"], row["glosses"], row["drawn_glosses"]):
        if text == typed:  # the letters as typed, a candidate since 1.9.6 (issue #145)
            check(not gloss and not drawn, line + ": no translation of the typed letters: %r" % gloss)
        elif has_letter(text):
            check(gloss and drawn, line + ": a translation of %s, drawn" % text)
            if not real:
                check(gloss == "n." + LABEL + "tr:" + text, line + ": the stand-in's translation of %s: %r" % (text, gloss))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("app")
    parser.add_argument("--server", required=True)
    parser.add_argument("--model")
    options = parser.parse_args()
    for path in (options.server, options.model):
        if path and not os.path.isfile(path):
            parser.error("no such file: " + path)
    real = options.model is not None
    scratch = os.path.realpath(tempfile.mkdtemp(prefix="zhiyi-translator."))
    app = None
    try:
        app = App(scratch, os.path.abspath(options.app), os.path.abspath(options.server),
                  os.path.abspath(options.model) if real else None)
        learning = {"chinese_target": "en", "translator": True, "translator_device": "metal"}
        vertical = {"learning": learning, "style": {"layout": "vertical"}}
        slow = {} if real else {"load_ms": 600}

        print("late translations fill the open page")
        for case, highlighted, page in (("shi{wait:gloss}", 0, 1), ("shi{down}{down}{wait:gloss}", 2, 1),
                                        ("shi{pgdn}{down}{wait:gloss}", 1, 2), ("nihao{wait:gloss}", 0, 1)):
            home, log = app.home(vertical, behaviour=slow)
            row = app.run(home, [case])[0]
            filled_in_place(row, highlighted, page, real)
            show(row)
            if not real:
                check(starts(log) == 1, case + ": one server was started")

        print("Ctrl+number types the translation, swapped: the number")
        for swapped, key in ((False, "{ctrl+1}"), (True, "1"), (False, "{ctrl+3}")):
            settings = dict(vertical, learning=dict(learning, digits_type_translation=swapped))
            home, _ = app.home(settings)
            seen, typed = app.run(home, ["shi{wait:gloss}", "shi" + key])
            index = 2 if "3" in key else 0
            expected = first_sense(seen["glosses"][index]) + " "
            check(typed["text"] == expected and not typed["composing"],
                  "%s%s types %r (typed %r)" % ("swapped " if swapped else "", key, expected, typed["text"]))
            print("  %-34s typed %r" % (("swapped " if swapped else "") + "shi" + key, typed["text"]))

        print("before the translation has arrived")
        home, _ = app.home(vertical, behaviour={"slow_on": "*", "slow_ms": 3000})
        row = app.run(home, ["shi{ctrl+1}"])[0]
        check(row["text"] == "shi" and row["composing"] and not any(row["glosses"]),
              "Ctrl+1 types nothing and the composition stays: %r" % row["text"])

        print("a language pack and the model")
        home, _ = app.home(vertical, behaviour=slow, pack=True)
        row = app.run(home, ["pingguo{wait:gloss}"])[0]
        pack = "n." + LABEL + "apple" + SENSE + "n." + LABEL + "iPhone"
        check(row["before_wait"]["glosses"][0] == pack and row["glosses"][0] == pack,
              "the pack's word has the pack's translation at once and keeps it: %r" % row["glosses"][0])
        check(not any(row["before_wait"]["glosses"][1:]) and
              all(g for t, g in zip(row["candidates"], row["glosses"]) if has_letter(t)),
              "the words the pack lacks get theirs from the model")
        show(row)

        # Windows 1.8.3: the horizontal bar has the translations too, so the server starts there.
        print("horizontal layout: a server; the translator off: none")
        for name, settings, expected in (
                ("vertical", vertical, 1),
                ("horizontal", dict(vertical, style={"layout": "horizontal"}), 1),
                ("translator off", dict(vertical, learning=dict(learning, translator=False)), 0),
                ("no device chosen", dict(vertical, learning=dict(learning, translator_device="")), 0)):
            home, log = app.home(settings)
            process = app.start(home, ["shi{idle:4000}"])
            seen = False
            while process.poll() is None:
                seen = seen or bool(app.servers())
                time.sleep(0.05)
            check(process.returncode == 0, name + ": the app answered")
            check(app.gone(), name + ": no server is left")
            check(seen == bool(expected), "%s: a server %s" % (name, "ran" if seen else "did not run"))
            if not real:
                check(starts(log) == expected, "%s: %d starts of the stand-in" % (name, starts(log)))
            print("  %-34s server %s" % (name, "ran" if seen else "not started"))

        print("the app ends while the server runs")
        for name, number, after in (("SIGTERM", signal.SIGTERM, 4.0), ("SIGKILL", signal.SIGKILL, 4.0),
                                    ("SIGKILL while the model loads", signal.SIGKILL, 0.0)):
            home, log = app.home(vertical, behaviour={"never_ready": 1} if after == 0.0 else None)
            process = app.start(home, ["shi{idle:60000}"])
            deadline = time.monotonic() + 30
            while not app.servers() and process.poll() is None and time.monotonic() < deadline:
                time.sleep(0.02)
            time.sleep(after)
            running = app.servers()
            check(bool(running) and process.poll() is None, name + ": the server and the app run")
            process.send_signal(number)
            process.wait()
            began = time.monotonic()
            ended = app.gone()
            check(ended, name + ": the server ends too")
            print("  %-34s server %s %s" % (name, running, "gone after %d ms" % ((time.monotonic() - began) * 1000)
                                            if ended else "STILL THERE"))
    finally:
        if app:
            app.end_leftovers()
        shutil.rmtree(scratch, ignore_errors=True)
    if failures:
        print("translator_check: %d checks failed" % len(failures))
        return 1
    print("translator_check: all passed (%s)" % ("real server and model" if real else "stand-in server"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
