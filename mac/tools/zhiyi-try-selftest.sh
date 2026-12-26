#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Checks mac/tools/zhiyi-try without a built app (a few seconds):
#
#   mac/tools/zhiyi-try-selftest.sh
#
# zhiyi-try runs a stand-in app: a folder with an Info.plist and an executable that answers each
# case with a canned JSON line, and adds what it was given (the settings file of its HOME, its
# environment, the case line). Checked: the cases from arguments and from standard input (empty and
# # lines skipped), --method and a wrong method name, --set (made objects, JSON and string values,
# order, a path through a value that is not an object, no "="), --settings mine/default/FILE and
# the choice when none is given, --model off, the environment of the app, that the temporary
# folder is gone after a run, an app failure and SIGTERM, --fresh, a missing app, unknown options,
# the exit status of a case with an error, cases that hold U+2028, U+2029 or U+0085, an argument
# that starts with # or is empty, a --timeout that is not a finite number, a TMPDIR that does not
# exist, a reader that goes away, and the human output of a few canned answers.
#
# Everything runs in a temporary folder (HOME and TMPDIR of zhiyi-try are set there); nothing else
# is written. Exit status 0 when every check passed, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
try=$here/zhiyi-try
scratch=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-tryself.XXXXXX") || exit 1
scratch=$(cd "$scratch" && pwd -P)
trap '/bin/rm -rf "$scratch"' EXIT
failures=0
ok() { echo "ok:   $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

home=$scratch/home
tmp=$scratch/tmp
/bin/mkdir -p "$home" "$tmp"
stdin=/dev/null

# The stand-in app. Canned answers by case (the line without a {menu:...} prefix); every line
# also says what the app saw: settings (the default.json of its data folder, or null), env.
app=$scratch/StandIn.app
/bin/mkdir -p "$app/Contents/MacOS"
/bin/cat >"$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>standin</string>
<key>ZhiyiAppSupportDir</key><string>ZhiyiStandIn</string>
</dict></plist>
EOF
/bin/cat >"$scratch/standin.py" <<'EOF'
import json, os, re, sys, time
args = sys.argv[1:]
assert args[:2] == ["--headless-typing", "--cases"], args
cases = [l.rstrip("\n") for l in open(args[2], encoding="utf-8")]
home = os.environ["HOME"]
path = os.path.join(home, "Library/Application Support/ZhiyiStandIn/default.json")
settings = json.load(open(path, encoding="utf-8")) if os.path.exists(path) else None
hidden = {"window": False, "candidates": [], "comments": [], "labels": "", "page": "",
          "page_buttons": "none", "marked": "", "text": "", "passed": [], "indicator": []}
canned = {
    "vhgc/": {"window": True, "candidates": ["张", "鞝", "长"], "comments": ["gc", "", ""],
              "labels": "1. 2. 3.", "page": "1/19", "marked": "vhgc/", "text": "vhgc/",
              "highlighted": 0, "preedit_window": "", "passed": [], "indicator": []},
    "vhgc{kp/}": {"window": True, "candidates": [], "comments": [], "labels": "", "page": "1/1",
                  "marked": "vhgc/", "text": "vhgc/", "highlighted": -1,
                  "preedit_window": "vhgc/", "passed": [], "indicator": []},
    "nihao{space}": dict(hidden, text="你好"),
    "ab{left}c": dict(hidden, window=True, candidates=["啊"], comments=[], labels="a.",
                      page="2/3", highlighted=0, marked="ac", text="xacy", passed=["{left}"],
                      indicator=["中"]),
    "oops": dict(hidden, error="bad key"),
    "mix": dict(hidden, window=True, page="1/1", marked="我们", text="我们",
                mixed={"text": "我们", "keys": "wo men", "unsure": ["们"], "fixed": [], "changed": [],
                       "groups": [0], "hint": "converted", "notice": "none"}),
    "fix": dict(hidden, text="以经", correction={"text": "¹以经已经", "notice": "", "current": 0,
                "changes": ["1: 以经 → 已经"], "row": ["Enter Replace", "1 Skip", "Esc Close"]}),
}
seen = []
for case in cases:
    key = re.sub(r"^\{menu:[a-z0-9]+\}", "", case)
    if key == "crash":
        sys.stderr.write("stand-in: crashed\n")
        sys.exit(134)
    if key == "sleep":
        # Next to this script: zhiyi-try gives the app no environment of its own.
        open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "mark"), "w").write(home)
        time.sleep(30)
    row = dict(canned.get(key, hidden))
    row["line"] = case
    row["settings"] = settings
    row["env"] = dict(os.environ)
    row["uni"] = os.path.isfile(os.path.join(home, "Library/Application Support/ZhiyiStandIn/uni/uni.json"))
    row["before"] = list(seen)
    seen.append(case)
    print(json.dumps(row, ensure_ascii=False, sort_keys=True))
sys.exit(2 if any(canned.get(re.sub(r"^\{menu:[a-z0-9]+\}", "", c), {}).get("error") for c in cases) else 0)
EOF
printf '#!/bin/sh\nexec /usr/bin/python3 -I "%s" "$@"\n' "$scratch/standin.py" >"$app/Contents/MacOS/standin"
/bin/chmod +x "$app/Contents/MacOS/standin"

# run NAME ARGS...: zhiyi-try with the stand-in and the scratch HOME; sets rc, out=$scratch/NAME.out.
run() {
    name=$1
    shift
    out=$scratch/$name.out
    err=$scratch/$name.err
    CANARY=1 HOME=$home TMPDIR=$tmp "$try" --app "$app" "$@" <"$stdin" >"$out" 2>"$err"
    rc=$?
}
# field FILE N EXPR: a Python expression over the Nth JSON line (r) of FILE.
field() {
    /usr/bin/python3 -I -c '
import json, sys
r = json.loads(open(sys.argv[1], encoding="utf-8").read().split("\n")[int(sys.argv[2])])
print(json.dumps(eval(sys.argv[3]), ensure_ascii=False, sort_keys=True))
' "$1" "$2" "$3"
}
check() { # check DESCRIPTION ACTUAL EXPECTED
    if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: got $2, want $3"; fi
}
empty_tmp() { [ -z "$(/bin/ls -A "$tmp")" ]; }

# Cases from arguments, --json, no settings file (no mine), the environment.
run args --json --settings default 'vhgc/' 'nihao{space}'
check "two cases as arguments: exit 0" "$rc" 0
check "the lines are the cases" "$(field "$out" 0 'r["line"]'),$(field "$out" 1 'r["line"]')" '"vhgc/","nihao{space}"'
check "--settings default: no settings file" "$(field "$out" 0 'r["settings"]')" null
# (the shell and the python3 of /usr/bin add variables of their own: CANARY says that nothing of
# the caller's environment gets through)
check "the environment: HOME=TMPDIR=ZHIYI_HOME, PATH, nothing of the caller's" \
    "$(field "$out" 0 '"CANARY" not in r["env"] and r["env"]["PATH"] == "/usr/bin:/bin" and r["env"]["HOME"] == r["env"]["TMPDIR"] == r["env"]["ZHIYI_HOME"]')" true
check "the folder of the app is under TMPDIR" \
    "$(field "$out" 0 'r["env"]["HOME"].startswith("'"$tmp"'/zhiyi-try.")')" true
check "one process: the second case comes after the first" "$(field "$out" 1 'r["before"]')" '["vhgc/"]'
empty_tmp && ok "the temporary folder is removed" || fail "the temporary folder is left: $(/bin/ls -A "$tmp")"

# Standard input; empty and # lines skipped; no settings given and no mine: no file.
printf 'vhgc/\n\n# a comment\nnihao{space}\r\n' >"$scratch/stdin.txt"
stdin=$scratch/stdin.txt
run stdin --json
stdin=/dev/null
check "cases on standard input: two lines" "$rc,$(/usr/bin/wc -l <"$out" | /usr/bin/tr -d ' ')" "0,2"
check "the CR of a CRLF line is dropped" "$(field "$out" 1 'r["line"]')" '"nihao{space}"'
check "no --settings and no mine: no settings file" "$(field "$out" 0 'r["settings"]')" null

# --method
run method --json --method shuangpin 'vhgc/'
check "--method shuangpin puts {menu:shuangpin} first" "$(field "$out" 0 'r["line"]')" '"{menu:shuangpin}vhgc/"'
run badmethod --method shuang 'vhgc/'
check "--method with an unknown name: exit 2" "$rc" 2
/usr/bin/grep -q 'unknown --method shuang' "$err" && ok "it says which name" || fail "no message for a wrong method: $(/bin/cat "$err")"

# --set over --settings FILE, and --model off.
printf '{"a": {"b": 1, "keep": "k"}, "x": "y", "laya": {"rank": true, "model_dir": "laya"}}' >"$scratch/base.json"
run set --json --settings "$scratch/base.json" --set a.b=3 --set a.c=true --set n.m.k='"s"' \
    --set s=hello --set o='{"p": [1, 2]}' --set=num=2.5 --set a.b=4 --model off 'vhgc/'
check "--set merges into the file, in order, JSON or string values" "$(field "$out" 0 'r["settings"]')" \
    '{"a": {"b": 4, "c": true, "keep": "k"}, "laya": {"compose": false, "model_dir": "laya", "next_words": false, "rank": false}, "n": {"m": {"k": "s"}}, "num": 2.5, "o": {"p": [1, 2]}, "s": "hello", "x": "y"}'
check "--settings FILE is not changed" "$(/bin/cat "$scratch/base.json")" \
    '{"a": {"b": 1, "keep": "k"}, "x": "y", "laya": {"rank": true, "model_dir": "laya"}}'
run setdefault --json --settings default --set engine.input_style=shuangpin 'vhgc/'
check "--set with --settings default writes only the set" "$(field "$out" 0 'r["settings"]')" '{"engine": {"input_style": "shuangpin"}}'
run setlaya --json --settings default --model off --set laya.rank=true 'vhgc/'
check "--set after --model off wins" "$(field "$out" 0 'r["settings"]["laya"]')" '{"compose": false, "next_words": false, "rank": true}'
run noeq --settings default --set a.b 'vhgc/'
check "--set without =: exit 2" "$rc" 2
run through --settings "$scratch/base.json" --set x.y=1 'vhgc/'
check "--set through a string: exit 2" "$rc" 2
/usr/bin/grep -q 'x is not an object' "$err" && ok "it names the path" || fail "no message: $(/bin/cat "$err")"
run emptykey --settings default --set a..b=1 'vhgc/'
check "--set with an empty name: exit 2" "$rc" 2
run badmodel --model on 'vhgc/'
check "--model on: exit 2" "$rc" 2

# mine: a copy of HOME's ZhiyiIME default.json; chosen by default when it exists; never written.
mine_dir="$home/Library/Application Support/ZhiyiIME"
/bin/mkdir -p "$mine_dir"
printf '{"engine": {"input_style": "wubi"}}' >"$mine_dir/default.json"
/bin/ls -lT "$mine_dir" >"$scratch/mine.before"
run mine --json --set engine.page_size=7 'vhgc/'
check "no --settings with mine there: a copy of mine" "$(field "$out" 0 'r["settings"]')" '{"engine": {"input_style": "wubi", "page_size": 7}}'
run mine2 --json --settings mine 'vhgc/'
check "--settings mine" "$(field "$out" 0 'r["settings"]')" '{"engine": {"input_style": "wubi"}}'
/bin/ls -lT "$mine_dir" >"$scratch/mine.after"
check "mine is not changed and nothing is added next to it" \
    "$(/usr/bin/cmp -s "$scratch/mine.before" "$scratch/mine.after" && /bin/cat "$mine_dir/default.json")" \
    '{"engine": {"input_style": "wubi"}}'
printf 'not json' >"$mine_dir/default.json"
run badmine 'vhgc/'
check "mine that is not JSON: exit 1" "$rc" 1
/bin/rm -rf "$home/Library"

# Keys with a modifier held reach the app as they are written.
run option --json --settings default 'nihao{option+left}{alt+right}{shift+tab},'
check "{option+left}, {alt+right}, {shift+tab} and , are passed on" "$rc,$(field "$out" 0 'r["line"]')" \
    '0,"nihao{option+left}{alt+right}{shift+tab},"'

# The human output.
run human --settings default 'vhgc/' 'vhgc{kp/}' 'nihao{space}' 'ab{left}c' 'oops'
check "a case with an error: exit 1" "$rc" 1
/bin/cat >"$scratch/human.want" <<'EOF'
vhgc/   preedit: vhgc/   page 1/19
  1. 张(gc)  2. 鞝  3. 长
vhgc{kp/}   preedit: vhgc/   page 1/1
  (no candidates)
nihao{space}   window hidden
  committed: 你好
ab{left}c   preedit: ac   page 2/3
  a. 啊
  committed: xy
  passed: {left}
  indicator: 中
oops   window hidden
  error: bad key
EOF
if /usr/bin/diff -u "$scratch/human.want" "$out" >"$scratch/human.diff"; then
    ok "the human output of five canned answers"
else
    fail "the human output differs:"; /bin/cat "$scratch/human.diff" >&2
fi
run humanmethod --settings default --method shuangpin 'vhgc/'
check "the human output shows the case as given, without the --method prefix" \
    "$(/usr/bin/head -n 1 "$out")" 'vhgc/   preedit: vhgc/   page 1/19'

# --fresh: one process and one folder for each case.
run fresh --json --fresh --settings default 'vhgc/' 'nihao{space}'
check "--fresh: the second case runs alone" "$(field "$out" 1 'r["before"]')" '[]'
check "--fresh: each case has its own folder" \
    "$(field "$out" 0 'r["env"]["HOME"].endswith("/c0")'),$(field "$out" 1 'r["env"]["HOME"].endswith("/c1")')" "true,true"
empty_tmp && ok "--fresh: the temporary folder is removed" || fail "--fresh left: $(/bin/ls -A "$tmp")"

# Failures.
run crash --settings default 'vhgc/' 'crash'
check "the app fails: exit 1" "$rc" 1
/usr/bin/grep -q 'exited with status 134 after 1 of 2 cases' "$err" && /usr/bin/grep -q 'stand-in: crashed' "$err" &&
    ok "it says so, with the app's stderr" || fail "no message for the failure: $(/bin/cat "$err")"
empty_tmp && ok "the temporary folder is removed after a failure" || fail "a failure left: $(/bin/ls -A "$tmp")"
HOME=$home TMPDIR=$tmp "$try" --app "$scratch/Missing.app" 'vhgc/' >/dev/null 2>"$scratch/missing.err"
rc=$?
check "a missing app: exit 1" "$rc" 1
/usr/bin/grep -q "no app at $scratch/Missing.app" "$scratch/missing.err" && ok "it names the app" || fail "no message: $(/bin/cat "$scratch/missing.err")"
(cd "$scratch" && CANARY=1 HOME=$home TMPDIR=$tmp "$try" --app StandIn.app/ --json --settings default 'vhgc/' \
    </dev/null >"$scratch/relative.out" 2>"$scratch/relative.err")
check "--app as a relative path" "$?,$(field "$scratch/relative.out" 0 'r["line"]')" '0,"vhgc/"'
run unknown --frobnicate 'vhgc/'
check "an unknown option: exit 2" "$rc" 2
run dash --json --settings default -- '-x'
check "a case after -- may start with -" "$rc,$(field "$out" 0 'r["line"]')" '0,"-x"'
run none --settings default
check "no case at all: exit 2" "$rc" 2
# U+2028, U+2029 and U+0085 stay raw in the app's JSON line: only "\n" may end it.
run seps --json --settings default "$(printf 'a\342\200\250b')" "$(printf 'c\342\200\251d')" "$(printf 'e\302\205f')" 'vhgc/'
check "cases with U+2028, U+2029, U+0085: one line each" \
    "$rc,$(field "$out" 0 'r["line"] == "a\u2028b"'),$(field "$out" 1 'r["line"] == "c\u2029d"'),$(field "$out" 2 'r["line"] == "e\x85f"'),$(field "$out" 3 'r["line"]')" \
    '0,true,true,true,"vhgc/"'
run hash --settings default 'vhgc/' '#x'
check "an argument that starts with #: exit 2" "$rc" 2
/usr/bin/grep -q 'cannot start with #' "$err" && ok "it says why" || fail "no message for #: $(/bin/cat "$err")"
run emptyarg --settings default 'vhgc/' ''
check "an empty argument: exit 2" "$rc" 2
for t in nan inf -1 0; do
    run "timeout$t" --settings default --timeout "$t" 'vhgc/'
    check "--timeout $t: exit 2, no traceback" "$rc,$(/usr/bin/grep -c Traceback "$err")" "2,0"
done
CANARY=1 HOME=$home TMPDIR=$scratch/nonexistent "$try" --app "$app" --settings default 'vhgc/' \
    </dev/null >/dev/null 2>"$scratch/notmp.err"
check "a TMPDIR that does not exist: exit 1, no traceback" \
    "$?,$(/usr/bin/grep -c Traceback "$scratch/notmp.err")" "1,0"
/usr/bin/grep -q 'cannot make a temporary folder' "$scratch/notmp.err" && ok "it says so" ||
    fail "no message for TMPDIR: $(/bin/cat "$scratch/notmp.err")"
# The line of 混输 and the window of 改错.
run mix --settings default --method mixed 'mix'
check "the line of mixed typing" "$rc,$(/usr/bin/sed -n 3p "$out")" "0,  line: 我们   keys: wo men   unsure: 们   hint: converted"
run fix --settings default 'fix'
check "the correction window" "$(/usr/bin/sed -n '3,4p' "$out")" "  correction: 1: 以经 → 已经
    keys: Enter Replace   1 Skip   Esc Close"

# --uni: a copy of the folder, and the switches.
/bin/mkdir -p "$scratch/uni"
echo '{}' >"$scratch/uni/uni.json"
run uni --json --settings default --uni "$scratch/uni" --set playground.uni.device=cpu 'vhgc/'
check "--uni switches it on" "$rc,$(field "$out" 0 'r["settings"]')" \
    '0,{"languages": {"cycle": ["zh_hans", "en", "mixed"]}, "playground": {"uni": {"correct": {"enable": true}, "device": "cpu", "enable": true}}}'
run unidev --json --settings default --uni "$scratch/uni" 'vhgc/'
check "--uni names a device when the settings have none" "$(field "$out" 0 'r["settings"]["playground"]["uni"]["device"]')" '"metal"'
check "--uni gives the run a copy" "$(field "$out" 0 'r["uni"]')" true
run nouni --settings default --uni mine 'vhgc/'
check "--uni mine without a model: exit 1" "$rc" 1

# Enough output to fill the pipe after head has gone.
/usr/bin/python3 -I -c 'print("\n".join("vhgc/" for _ in range(20000)))' >"$scratch/many.txt"
HOME=$home TMPDIR=$tmp "$try" --app "$app" --settings default <"$scratch/many.txt" 2>"$scratch/pipe.err" |
    /usr/bin/head -n 1 >/dev/null
check "a reader that goes away: no traceback" "$(/usr/bin/grep -c Traceback "$scratch/pipe.err")" 0
empty_tmp && ok "the temporary folder is removed after the reader went away" || fail "left: $(/bin/ls -A "$tmp")"

# SIGTERM while the app runs: the app ends and the folder goes.
# An app with the context model (Contents/Resources/laya): warm-up lines run first and are not
# printed; --model off runs none.
/bin/mkdir -p "$app/Contents/Resources/laya"
run warm --json --settings default 'vhgc/'
check "model in the app: one line printed" "$rc,$(/usr/bin/wc -l <"$out" | /usr/bin/tr -d ' ')" "0,1"
check "model in the app: the case is vhgc/" "$(field "$out" 0 'r["line"]')" '"vhgc/"'
check "model in the app: warm-up lines before the case" \
    "$(field "$out" 0 'len(r["before"]) > 0 and r["before"][0] == "shishi{esc}"')" true
run warmoff --json --settings default --model off 'vhgc/'
check "--model off: no warm-up" "$(field "$out" 0 'r["before"]')" '[]'
/bin/rm -rf "$app/Contents/Resources/laya"

/bin/rm -f "$scratch/mark"
HOME=$home TMPDIR=$tmp "$try" --app "$app" --settings default 'sleep' >/dev/null 2>&1 &
pid=$!
n=0
while [ ! -s "$scratch/mark" ] && [ $n -lt 100 ]; do /bin/sleep 0.1; n=$((n + 1)); done
folder=$(/bin/cat "$scratch/mark" 2>/dev/null)
/bin/kill -TERM $pid
wait $pid
rc=$?
check "SIGTERM: exit 143" "$rc" 143
[ -n "$folder" ] && [ ! -e "$folder" ] && empty_tmp && ok "SIGTERM: the temporary folder is removed" ||
    fail "SIGTERM left the folder ($folder): $(/bin/ls -A "$tmp")"
if /bin/ps -axo command | /usr/bin/grep -v grep | /usr/bin/grep -q "$scratch/standin.py"; then
    fail "SIGTERM: the stand-in app still runs"
    /usr/bin/pkill -f "$scratch/standin.py"
else
    ok "SIGTERM: the app ended too"
fi

if [ "$failures" -eq 0 ]; then
    echo "zhiyi-try-selftest: every check passed"
    exit 0
fi
echo "zhiyi-try-selftest: $failures check(s) failed" >&2
exit 1
