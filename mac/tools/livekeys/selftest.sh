#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds zhiyi-livekeys into a temporary folder and checks the events it would post (--dry-run:
# nothing is posted, no permission is needed, a few seconds):
#
#   mac/tools/livekeys/selftest.sh
#
# The main keyboard's / is key 44 without the numericPad flag and the keypad's is key 75 with it
# (the mix-up this tool exists for); a capital holds the left Shift around the key; {ctrl+space}
# holds Control; {esc}, {idle:50} and {{ are what they say; a step of the headless runner that is
# no key ({menu:...}), a character of no US key and an empty input are refused with status 2.
# Arrows carry numericPad and function, F keys function; a hold must be released by the end, and
# a live run without --app or --front, or into a terminal, is refused before anything is posted.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-livekeys.XXXXXX")
trap '/bin/rm -rf "$scratch"' EXIT
"$here/build.sh" "$scratch" >/dev/null
tool=$scratch/zhiyi-livekeys
failed=0

# expect KEYS EXPECTED: the --dry-run output of KEYS must be EXPECTED (lines).
expect() {
    got=$("$tool" --dry-run "$1" </dev/null) || { echo "FAIL $1: exit status $?"; failed=1; return; }
    if [ "$got" = "$2" ]; then
        echo "ok   $1"
    else
        echo "FAIL $1"
        echo "  expected:"; echo "$2" | /usr/bin/sed 's/^/    /'
        echo "  got:"; echo "$got" | /usr/bin/sed 's/^/    /'
        failed=1
    fi
}

# refuse DESCRIPTION COMMAND...: the command must exit 2 (or REFUSE_STATUS) without output on
# standard output.
refuse() {
    what=$1; shift
    want=${REFUSE_STATUS:-2}
    set +e
    out=$("$@" 2>/dev/null </dev/null)
    status=$?
    set -e
    if [ "$status" = "$want" ] && [ -z "$out" ]; then echo "ok   refused: $what"; else
        echo "FAIL refused: $what (status $status, output: $out)"; failed=1; fi
}

expect 'vhgc/' 'keyDown key=9 flags=0x00000100 []
keyUp key=9 flags=0x00000100 []
keyDown key=4 flags=0x00000100 []
keyUp key=4 flags=0x00000100 []
keyDown key=5 flags=0x00000100 []
keyUp key=5 flags=0x00000100 []
keyDown key=8 flags=0x00000100 []
keyUp key=8 flags=0x00000100 []
keyDown key=44 flags=0x00000100 []
keyUp key=44 flags=0x00000100 []'
expect '{kp/}' 'keyDown key=75 flags=0x00200100 [numericPad]
keyUp key=75 flags=0x00200100 [numericPad]'
expect 'A' 'flagsChanged key=56 flags=0x00020102 [shift lshift]
keyDown key=0 flags=0x00020102 [shift lshift]
keyUp key=0 flags=0x00020102 [shift lshift]
flagsChanged key=56 flags=0x00000100 []'
expect '{ctrl+space}' 'flagsChanged key=59 flags=0x00040101 [control lctrl]
keyDown key=49 flags=0x00040101 [control lctrl]
keyUp key=49 flags=0x00040101 [control lctrl]
flagsChanged key=59 flags=0x00000100 []'
expect '{esc}' 'keyDown key=53 flags=0x00000100 []
keyUp key=53 flags=0x00000100 []'
expect '{idle:50}' 'idle 50ms'
expect '{{' 'flagsChanged key=56 flags=0x00020102 [shift lshift]
keyDown key=33 flags=0x00020102 [shift lshift]
keyUp key=33 flags=0x00020102 [shift lshift]
flagsChanged key=56 flags=0x00000100 []'
expect '{shift}' 'flagsChanged key=56 flags=0x00020102 [shift lshift]
flagsChanged key=56 flags=0x00000100 []'
expect '{bs*2}' 'keyDown key=51 flags=0x00000100 []
keyDown key=51 flags=0x00000100 [] repeat
keyUp key=51 flags=0x00000100 []'
expect '{left}' 'keyDown key=123 flags=0x00a00100 [numericPad function]
keyUp key=123 flags=0x00a00100 [numericPad function]'
option_left='flagsChanged key=58 flags=0x00080120 [option lalt]
keyDown key=123 flags=0x00a80120 [option numericPad function lalt]
keyUp key=123 flags=0x00a80120 [option numericPad function lalt]
flagsChanged key=58 flags=0x00000100 []'
expect '{option+left}' "$option_left"
expect '{alt+left}' "$option_left"
expect '{roption+right}' 'flagsChanged key=61 flags=0x00080140 [option ralt]
keyDown key=124 flags=0x00a80140 [option numericPad function ralt]
keyUp key=124 flags=0x00a80140 [option numericPad function ralt]
flagsChanged key=61 flags=0x00000100 []'
expect '{tab}`,' 'keyDown key=48 flags=0x00000100 []
keyUp key=48 flags=0x00000100 []
keyDown key=50 flags=0x00000100 []
keyUp key=50 flags=0x00000100 []
keyDown key=43 flags=0x00000100 []
keyUp key=43 flags=0x00000100 []'
expect '{shift+tab}' 'flagsChanged key=56 flags=0x00020102 [shift lshift]
keyDown key=48 flags=0x00020102 [shift lshift]
keyUp key=48 flags=0x00020102 [shift lshift]
flagsChanged key=56 flags=0x00000100 []'
expect '{f1}' 'keyDown key=122 flags=0x00800100 [function]
keyUp key=122 flags=0x00800100 [function]'
expect '{cmd+rshift+x}' 'flagsChanged key=55 flags=0x00100108 [command lcmd]
flagsChanged key=60 flags=0x0012010c [shift command rshift lcmd]
keyDown key=7 flags=0x0012010c [shift command rshift lcmd]
keyUp key=7 flags=0x0012010c [shift command rshift lcmd]
flagsChanged key=60 flags=0x00100108 [command lcmd]
flagsChanged key=55 flags=0x00000100 []'
expect '{hold:shift}{hold:rshift}{release:shift}a{release:rshift}' 'flagsChanged key=56 flags=0x00020102 [shift lshift]
flagsChanged key=60 flags=0x00020106 [shift lshift rshift]
flagsChanged key=56 flags=0x00020104 [shift rshift]
keyDown key=0 flags=0x00020104 [shift rshift]
keyUp key=0 flags=0x00020104 [shift rshift]
flagsChanged key=60 flags=0x00000100 []'

# Standard input: one script per line, comments and empty lines skipped.
got=$(printf '# comment\n/\n\n{kp/}\n' | "$tool" --dry-run | /usr/bin/grep keyDown)
if [ "$got" = 'keyDown key=44 flags=0x00000100 []
keyDown key=75 flags=0x00200100 [numericPad]' ]; then echo "ok   standard input"; else
    echo "FAIL standard input: $got"; failed=1; fi

refuse "{menu:shuangpin}" "$tool" --dry-run '{menu:shuangpin}vhgc/'
refuse "{select:1}" "$tool" --dry-run 'a{select:1}'
refuse "a Chinese character" "$tool" --dry-run '中'
refuse "an unclosed brace" "$tool" --dry-run '{esc'
refuse "no keys" "$tool" --dry-run
refuse "an unknown option" "$tool" --dry-runn a
refuse "a hold never released" "$tool" --dry-run '{hold:shift}a'
refuse "a release without a hold" "$tool" --dry-run '{release:ctrl}'
refuse "a held modifier in a combination" "$tool" --dry-run '{hold:shift}{shift+a}{release:shift}'
refuse "a modifier twice in a combination" "$tool" --dry-run '{shift+shift+a}'
refuse "Option twice by two names" "$tool" --dry-run '{alt+option+left}'
refuse "*N on a modifier" "$tool" --dry-run '{shift*3}'
refuse "*N on idle" "$tool" --dry-run '{idle:5*2}'
refuse "--delay abc" "$tool" --dry-run --delay abc a
refuse "--wait without a value" "$tool" --dry-run a --wait
refuse "a live run without --app or --front" "$tool" a
refuse "--app with --front" "$tool" --app com.apple.TextEdit --front a
REFUSE_STATUS=4
refuse "--app of a terminal (status 4)" "$tool" --app com.apple.Terminal a
REFUSE_STATUS=2

[ "$failed" = 0 ] || { echo "livekeys self-test: FAILED"; exit 1; }
echo "livekeys self-test: passed"
