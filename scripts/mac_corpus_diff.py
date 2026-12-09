#!/usr/bin/env python3
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
"""Compares two runs of the zhiyi-cli corpus (mac/core/tests/corpus/run_corpus.sh).

    scripts/mac_corpus_diff.py BASELINE.jsonl CANDIDATE.jsonl [options]
    scripts/mac_corpus_diff.py --mutate IN.jsonl OUT.jsonl      a deliberately broken copy (for tests)
    scripts/mac_corpus_diff.py --self-test                      no input needed

The two files are what run_corpus.sh prints: one JSON object per case, the zhiyi-cli fields plus
"file" (the corpus file the case is from). Typical use: BASELINE from the Windows build of
zhiyi-cli (or the engine of that build, same fields), CANDIDATE from the macOS build. A case is
identified by (file, keys); a key sequence that appears twice in a file is matched in order.

What is compared, by default: committed, composing, preedit, highlighted, page, page_offset, more,
chinese, error, and the candidates in order (text, comment, learned). `passed` is compared too:
the engine mode of zhiyi-cli on both sides lists the same keys; when one side is the session mode
(--session), use --ignore passed (platform/README.md lists why they differ). Not compared: line,
schema, keys (identity). The built-in rq / sj / xq phrases read the clock and are not in the corpus.

Options:
  --ignore F[,F...]     leave these fields out (see above)
  --only F[,F...]       compare only these fields
  --top N               compare only the first N candidates of each case (and `more` is left out)
  --known FILE          cases that are expected to differ: lines "file<TAB>keys" (# comments). A
                        known case that differs is listed apart and does not fail the run; a known
                        case that no longer differs is reported as stale and fails the run (so the
                        list cannot rot)
  --max-report N        print at most N differing cases (default 40; 0 = all)
  --json FILE           also write the whole result as JSON
  --quiet               only the summary line

Exit status: 0 no difference (known ones apart), 1 differences (or stale known cases, or cases
present on one side only), 2 unreadable input or wrong usage.
"""

import argparse
import json
import os
import sys

DEFAULT_FIELDS = ["committed", "composing", "preedit", "highlighted", "page", "page_offset", "more",
                  "chinese", "error", "passed", "candidates"]
IDENTITY = ("file", "keys")


class InputError(Exception):
    pass


def load(path):
    """-> ordered list of (identity, record). Identity is (file, keys, occurrence)."""
    try:
        handle = open(path, encoding="utf-8")
    except OSError as error:
        raise InputError(f"{path}: {error.strerror}")
    seen = {}
    cases = []
    with handle:
        for number, text in enumerate(handle, 1):
            text = text.strip()
            if not text:
                continue
            try:
                record = json.loads(text)
            except ValueError as error:
                raise InputError(f"{path}:{number}: not JSON ({error})")
            if not isinstance(record, dict) or "keys" not in record:
                raise InputError(f"{path}:{number}: not a zhiyi-cli result (no \"keys\")")
            base = (record.get("file", ""), record["keys"])
            occurrence = seen.get(base, 0)
            seen[base] = occurrence + 1
            cases.append((base + (occurrence,), record))
    return cases


def load_known(path):
    known = set()
    try:
        handle = open(path, encoding="utf-8")
    except OSError as error:
        raise InputError(f"{path}: {error.strerror}")
    with handle:
        for number, text in enumerate(handle, 1):
            text = text.rstrip("\n")
            if not text or text.startswith("#"):
                continue
            parts = text.split("\t")
            if len(parts) != 2:
                raise InputError(f"{path}:{number}: expected \"file<TAB>keys\"")
            known.add((parts[0], parts[1]))
    return known


def candidate_view(record, top):
    items = record.get("candidates", [])
    if top:
        items = items[:top]
    return [(c.get("text", ""), c.get("comment", ""), bool(c.get("learned", False))) for c in items]


def compare_case(a, b, fields, top):
    """-> list of (field, a_value, b_value) that differ."""
    out = []
    for field in fields:
        if field == "candidates":
            va, vb = candidate_view(a, top), candidate_view(b, top)
        else:
            va, vb = a.get(field), b.get(field)
        if va != vb:
            out.append((field, va, vb))
    return out


def describe_candidates(va, vb):
    """A short statement of how two candidate lists differ."""
    texts_a = [t for t, _, _ in va]
    texts_b = [t for t, _, _ in vb]
    if texts_a == texts_b:
        return "same texts, different comments / learned flags"
    if sorted(texts_a) == sorted(texts_b):
        first = next(i for i, (x, y) in enumerate(zip(texts_a, texts_b)) if x != y)
        return f"same candidates, different order (first difference at position {first + 1}: {texts_a[first]!r} vs {texts_b[first]!r})"
    only_a = [t for t in texts_a if t not in texts_b]
    only_b = [t for t in texts_b if t not in texts_a]
    parts = []
    if only_a:
        parts.append("only in baseline: " + " ".join(map(repr, only_a[:8])) + (" ..." if len(only_a) > 8 else ""))
    if only_b:
        parts.append("only in candidate: " + " ".join(map(repr, only_b[:8])) + (" ..." if len(only_b) > 8 else ""))
    return "; ".join(parts) or "different candidates"


def diff(baseline, candidate, fields, top=0, known=frozenset()):
    """Pure function: the result as a dict (also what --json writes)."""
    ca = dict(baseline)
    cb = dict(candidate)
    result = {"baseline_cases": len(baseline), "candidate_cases": len(candidate), "identical": 0,
              "different": [], "known_different": [], "stale_known": [], "only_baseline": [],
              "only_candidate": [], "by_file": {}, "by_field": {}}

    def bump(file, key):
        entry = result["by_file"].setdefault(file, {"cases": 0, "different": 0})
        entry[key] += 1

    matched_known = set()
    for identity, a in baseline:
        file, keys, _ = identity
        b = cb.get(identity)
        if b is None:
            result["only_baseline"].append({"file": file, "keys": keys})
            continue
        bump(file, "cases")
        changes = compare_case(a, b, fields, top)
        if not changes:
            result["identical"] += 1
            continue
        entry = {"file": file, "keys": keys,
                 "changes": [{"field": f, "baseline": va, "candidate": vb} for f, va, vb in changes]}
        if (file, keys) in known:
            matched_known.add((file, keys))
            result["known_different"].append(entry)
            continue
        bump(file, "different")
        for f, _, _ in changes:
            result["by_field"][f] = result["by_field"].get(f, 0) + 1
        result["different"].append(entry)
    for identity, _ in candidate:
        if identity not in ca:
            result["only_candidate"].append({"file": identity[0], "keys": identity[1]})
    present = {(i[0], i[1]) for i, _ in baseline} | {(i[0], i[1]) for i, _ in candidate}
    for file, keys in sorted(known - matched_known):
        # a known case that is identical, or that is in neither file (a typo)
        result["stale_known"].append({"file": file, "keys": keys,
                                      "reason": "identical now" if (file, keys) in present else "in neither file"})
    return result


def failed(result):
    return bool(result["different"] or result["only_baseline"] or result["only_candidate"] or result["stale_known"])


def show(value):
    text = json.dumps(value, ensure_ascii=False)
    return text if len(text) <= 160 else text[:157] + "..."


def render(result, max_report, quiet, out):
    n_diff = len(result["different"])
    summary = (f"baseline {result['baseline_cases']} cases, candidate {result['candidate_cases']} cases: "
               f"{result['identical']} identical, {n_diff} different, {len(result['known_different'])} known, "
               f"{len(result['stale_known'])} stale known, {len(result['only_baseline'])} only in baseline, "
               f"{len(result['only_candidate'])} only in candidate")
    if quiet:
        print(summary, file=out)
        return
    print("== corpus comparison ==", file=out)
    print(summary, file=out)
    if result["by_file"]:
        print("\nby file (compared cases / different):", file=out)
        for file, entry in sorted(result["by_file"].items()):
            print(f"  {file or '(no file)'}: {entry['cases']} / {entry['different']}", file=out)
    if result["by_field"]:
        print("\ndifferences by field (a case counts once per field):", file=out)
        for field, count in sorted(result["by_field"].items(), key=lambda kv: (-kv[1], kv[0])):
            print(f"  {field}: {count}", file=out)
    shown = result["different"] if max_report == 0 else result["different"][:max_report]
    if shown:
        print(f"\ndifferent cases ({len(shown)} of {n_diff} shown):", file=out)
    for entry in shown:
        print(f"- {entry['file']}: {entry['keys']}", file=out)
        for change in entry["changes"]:
            if change["field"] == "candidates":
                print("    candidates: " + describe_candidates(
                    [tuple(x) for x in change["baseline"]], [tuple(x) for x in change["candidate"]]), file=out)
                print(f"      baseline : {show([t for t, _, _ in change['baseline']])}", file=out)
                print(f"      candidate: {show([t for t, _, _ in change['candidate']])}", file=out)
            else:
                print(f"    {change['field']}: baseline {show(change['baseline'])}  candidate {show(change['candidate'])}", file=out)
    if len(shown) < n_diff:
        print(f"  ... {n_diff - len(shown)} more (--max-report 0 shows all)", file=out)
    if result["known_different"]:
        print(f"\nknown differences (not failing): {len(result['known_different'])}", file=out)
        for entry in result["known_different"]:
            print(f"- {entry['file']}: {entry['keys']}  [{', '.join(c['field'] for c in entry['changes'])}]", file=out)
    for title, key in (("stale entries of the known list", "stale_known"),
                       ("only in the baseline", "only_baseline"), ("only in the candidate", "only_candidate")):
        if result[key]:
            print(f"\n{title}: {len(result[key])}", file=out)
            for entry in result[key][:max_report or None]:
                print(f"- {entry['file']}: {entry['keys']}" + (f"  ({entry['reason']})" if "reason" in entry else ""), file=out)
    print("\nresult: " + ("DIFFERENT" if failed(result) else "same"), file=out)


# ---------------------------------------------------------------------------------------------
def mutate(records):
    """A deliberately broken copy: returns (records, [what was changed]).

    Changes, each in a different case so that a report can be checked case by case:
      1. the first two candidates of the first case that has two swapped (order),
      2. the committed text of the next case that committed something (a letter appended),
      3. the next case with candidates loses its last candidate,
      4. the next case with a comment gets a different comment,
      5. the case after that is dropped (present on one side only).
    """
    out = [json.loads(json.dumps(r)) for r in records]
    notes = []
    index = 0

    def find(predicate):
        nonlocal index
        while index < len(out):
            if predicate(out[index]):
                index += 1
                return index - 1
            index += 1
        return None

    i = find(lambda r: len(r.get("candidates", [])) >= 2 and r["candidates"][0]["text"] != r["candidates"][1]["text"])
    if i is not None:
        c = out[i]["candidates"]
        c[0], c[1] = c[1], c[0]
        notes.append({"kind": "order", "file": out[i].get("file", ""), "keys": out[i]["keys"]})
    i = find(lambda r: r.get("committed"))
    if i is not None:
        out[i]["committed"] += "x"
        notes.append({"kind": "committed", "file": out[i].get("file", ""), "keys": out[i]["keys"]})
    i = find(lambda r: len(r.get("candidates", [])) >= 3)
    if i is not None:
        out[i]["candidates"].pop()
        notes.append({"kind": "dropped candidate", "file": out[i].get("file", ""), "keys": out[i]["keys"]})
    i = find(lambda r: any("comment" in c for c in r.get("candidates", [])))
    if i is not None:
        for c in out[i]["candidates"]:
            if "comment" in c:
                c["comment"] = c["comment"] + "!"
                break
        notes.append({"kind": "comment", "file": out[i].get("file", ""), "keys": out[i]["keys"]})
    i = find(lambda r: True)
    if i is not None:
        notes.append({"kind": "dropped case", "file": out[i].get("file", ""), "keys": out[i]["keys"]})
        del out[i]
    return out, notes


def write_jsonl(path, records):
    with open(path, "w", encoding="utf-8") as handle:
        for r in records:
            handle.write(json.dumps(r, ensure_ascii=False, sort_keys=True) + "\n")


# ---------------------------------------------------------------------------------------------
def make_case(file, keys, committed="", candidates=(), **extra):
    record = {"file": file, "keys": keys, "line": 1, "schema": "full", "committed": committed, "passed": "",
              "composing": bool(candidates), "preedit": keys if candidates else "", "page": 0, "page_offset": 0,
              "highlighted": 0 if candidates else -1, "more": False, "chinese": True,
              "candidates": [{"text": t} if isinstance(t, str) else t for t in candidates]}
    record.update(extra)
    return record


def self_test():
    import io
    import tempfile
    failures = []

    def expect(name, condition):
        print(("ok:   " if condition else "FAIL: ") + name)
        if not condition:
            failures.append(name)

    base = [make_case("a.txt", "nihao", candidates=["你好", "拟好", "你"]),
            make_case("a.txt", "nihao{space}", committed="你好"),
            make_case("b.txt", "xian", candidates=[{"text": "先"}, {"text": "现", "comment": "xiàn"}, "显"]),
            make_case("b.txt", "wo", candidates=["我", "窝"])]
    fields = DEFAULT_FIELDS

    def run(a, b, **kw):
        return diff([(((r["file"], r["keys"], 0)), r) for r in a], [((r["file"], r["keys"], 0), r) for r in b], fields, **kw)

    same = run(base, json.loads(json.dumps(base)))
    expect("identical input: no difference", not failed(same) and same["identical"] == 4)

    swapped = json.loads(json.dumps(base))
    swapped[0]["candidates"][0], swapped[0]["candidates"][1] = swapped[0]["candidates"][1], swapped[0]["candidates"][0]
    r = run(base, swapped)
    expect("a swapped order is found, in that case only", failed(r) and [d["keys"] for d in r["different"]] == ["nihao"]
           and r["different"][0]["changes"][0]["field"] == "candidates")
    buf = io.StringIO(); render(r, 40, False, buf)
    expect("the report names the case, the field and the order", "nihao" in buf.getvalue() and "different order" in buf.getvalue()
           and "result: DIFFERENT" in buf.getvalue())

    changed = json.loads(json.dumps(base)); changed[1]["committed"] = "拟好"
    r = run(base, changed)
    expect("a committed text is found", [d["keys"] for d in r["different"]] == ["nihao{space}"]
           and r["by_field"] == {"committed": 1})

    changed = json.loads(json.dumps(base)); changed[2]["candidates"][1]["comment"] = "xian"
    r = run(base, changed)
    expect("a comment is found", len(r["different"]) == 1 and "comments" in
           describe_candidates(candidate_view(base[2], 0), candidate_view(changed[2], 0)))

    changed = json.loads(json.dumps(base)); changed[3]["candidates"].append({"text": "握"})
    r = run(base, changed)
    expect("an extra candidate is found, and --top hides it when it is past the top", failed(r) and
           not failed(run(base, changed, top=2)))

    changed = json.loads(json.dumps(base)); changed[0]["passed"] = "{ctrl+a}"
    expect("passed is compared by default and left out by --ignore passed",
           failed(run(base, changed)) and
           not failed(diff([((r["file"], r["keys"], 0), r) for r in base], [((r["file"], r["keys"], 0), r) for r in changed],
                           [f for f in DEFAULT_FIELDS if f != "passed"])))

    r = run(base, base[:3])
    expect("a case missing from the candidate is reported", failed(r) and r["only_baseline"] == [{"file": "b.txt", "keys": "wo"}])
    r = run(base[:3], base)
    expect("an extra case in the candidate is reported", failed(r) and r["only_candidate"] == [{"file": "b.txt", "keys": "wo"}])

    r = run(base, swapped, known={("a.txt", "nihao")})
    expect("a known difference does not fail", not failed(r) and len(r["known_different"]) == 1)
    r = run(base, base, known={("a.txt", "nihao")})
    expect("a known case that no longer differs is stale and fails", failed(r) and r["stale_known"][0]["reason"] == "identical now")
    r = run(base, base, known={("a.txt", "nonsense")})
    expect("a known case in neither file is stale", failed(r) and r["stale_known"][0]["reason"] == "in neither file")

    # the same keys twice in one file are matched in order
    dup_a = [make_case("a.txt", "x", committed="1"), make_case("a.txt", "x", committed="2")]
    dup_b = [make_case("a.txt", "x", committed="1"), make_case("a.txt", "x", committed="3")]
    with tempfile.TemporaryDirectory() as folder:
        pa, pb = os.path.join(folder, "a.jsonl"), os.path.join(folder, "b.jsonl")
        write_jsonl(pa, dup_a); write_jsonl(pb, dup_b)
        r = diff(load(pa), load(pb), fields)
        expect("a repeated key sequence is matched in order", len(r["different"]) == 1 and r["identical"] == 1)

        # mutate(): every kind of change is found, case by case
        records = base + [make_case("c.txt", f"k{i}", candidates=["甲", {"text": "乙", "comment": "yi"}, "丙"]) for i in range(6)]
        broken, notes = mutate(records)
        write_jsonl(pa, records); write_jsonl(pb, broken)
        r = diff(load(pa), load(pb), fields)
        found = {(d["file"], d["keys"]) for d in r["different"]}
        expect("mutate() makes 4 changed cases and 1 dropped case, all reported",
               len(notes) == 5 and {(n["file"], n["keys"]) for n in notes if n["kind"] != "dropped case"} == found
               and [(n["file"], n["keys"]) for n in notes if n["kind"] == "dropped case"]
               == [(d["file"], d["keys"]) for d in r["only_baseline"]])

        # the command line: exit status and messages
        for argv, want in (([pa, pa], 0), ([pa, pb], 1), ([pa, os.path.join(folder, "missing")], 2)):
            out, err = io.StringIO(), io.StringIO()
            real = (sys.stdout, sys.stderr)
            sys.stdout, sys.stderr = out, err
            try:
                code = main(argv)
            finally:
                sys.stdout, sys.stderr = real
            expect(f"exit status {want} for {os.path.basename(argv[1])}", code == want)
        # --ignore, --only and --known on the command line
        only_passed = json.loads(json.dumps(base)); only_passed[0]["passed"] = "{ctrl+a}"
        write_jsonl(pa, base); write_jsonl(pb, only_passed)
        known_file = os.path.join(folder, "known.txt")
        with open(known_file, "w", encoding="utf-8") as handle:
            handle.write("# a comment\na.txt\tnihao\n")

        def cli(*argv):
            real = (sys.stdout, sys.stderr)
            sys.stdout, sys.stderr = io.StringIO(), io.StringIO()
            try:
                return main(list(argv))
            finally:
                sys.stdout, sys.stderr = real
        expect("a difference in passed alone fails", cli(pa, pb) == 1)
        expect("--ignore passed lets it pass", cli(pa, pb, "--ignore", "passed") == 0)
        expect("--only committed lets it pass", cli(pa, pb, "--only", "committed") == 0)
        expect("--only passed still fails", cli(pa, pb, "--only", "passed") == 1)
        expect("an unknown field is exit status 2", cli(pa, pb, "--ignore", "nonsense") == 2)
        expect("--known on the command line: a known difference passes", cli(pa, pb, "--known", known_file) == 0)
        write_jsonl(pb, base)
        expect("--known on the command line: a stale entry fails", cli(pa, pb, "--known", known_file) == 1)
        expect("one file only is exit status 2", cli(pa) == 2)
        with open(pb, "w") as handle:
            handle.write("not json\n")
        real = sys.stderr; sys.stderr = io.StringIO()
        try:
            code = main([pa, pb])
        finally:
            sys.stderr = real
        expect("a file that is not JSON is exit status 2", code == 2)
    # The documented way to run it is the script itself (`scripts/mac_corpus_diff.py ...`): it must
    # be executable (git keeps the mode) and start through its #! line.
    import subprocess
    me = os.path.abspath(__file__)
    try:
        started = subprocess.run([me, "--help"], capture_output=True, text=True, timeout=60)
        runs = started.returncode == 0 and "--self-test" in started.stdout
    except OSError as error:  # PermissionError when the file is not executable
        print(f"      {me}: {error}")
        runs = False
    expect("the script runs by its own path (executable, #! line)", runs)
    print(f"mac_corpus_diff --self-test: {'FAILED ' + str(len(failures)) if failures else 'all passed'}")
    return 1 if failures else 0


def main(argv=None):
    parser = argparse.ArgumentParser(prog="mac_corpus_diff.py", description=__doc__.split("\n\n")[0],
                                     add_help=True)
    parser.add_argument("baseline", nargs="?")
    parser.add_argument("candidate", nargs="?")
    parser.add_argument("--ignore", default="")
    parser.add_argument("--only", default="")
    parser.add_argument("--top", type=int, default=0)
    parser.add_argument("--known")
    parser.add_argument("--max-report", type=int, default=40)
    parser.add_argument("--json")
    parser.add_argument("--quiet", action="store_true")
    parser.add_argument("--mutate", action="store_true", help="BASELINE is the input, CANDIDATE the output")
    parser.add_argument("--self-test", action="store_true")
    try:
        args = parser.parse_args(argv)
    except SystemExit as stop:
        return 2 if stop.code else 0
    if args.self_test:
        return self_test()
    if not args.baseline or not args.candidate:
        print("mac_corpus_diff: two files are needed (see --help)", file=sys.stderr)
        return 2
    try:
        if args.mutate:
            broken, notes = mutate([r for _, r in load(args.baseline)])
            write_jsonl(args.candidate, broken)
            for note in notes:
                print(f"mutated: {note['kind']}: {note['file']}: {note['keys']}", file=sys.stderr)
            return 0
        fields = DEFAULT_FIELDS
        valid = set(DEFAULT_FIELDS)
        for name in (args.only, args.ignore):
            for field in filter(None, name.split(",")):
                if field not in valid:
                    print(f"mac_corpus_diff: unknown field {field!r} (one of {', '.join(DEFAULT_FIELDS)})", file=sys.stderr)
                    return 2
        if args.only:
            fields = [f for f in DEFAULT_FIELDS if f in args.only.split(",")]
        fields = [f for f in fields if f not in args.ignore.split(",")]
        if args.top and "more" in fields:
            fields = [f for f in fields if f != "more"]
        known = load_known(args.known) if args.known else frozenset()
        result = diff(load(args.baseline), load(args.candidate), fields, args.top, known)
    except InputError as error:
        print(f"mac_corpus_diff: {error}", file=sys.stderr)
        return 2
    render(result, args.max_report, args.quiet, sys.stdout)
    if args.json:
        with open(args.json, "w", encoding="utf-8") as handle:
            json.dump(result, handle, ensure_ascii=False, indent=1, sort_keys=True)
    return 1 if failed(result) else 0


if __name__ == "__main__":
    sys.exit(main())
