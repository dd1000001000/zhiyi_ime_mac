#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Checks that all the code of an application is signed with ONE certificate, the given one:
#
#   mac/release/check_signature.sh PATH SHA256     PATH: an .app (or one program); SHA256: of the
#                                                  certificate, 64 lowercase hex digits
#   mac/release/check_signature.sh --of PATH       prints the SHA-256 of the certificate PATH is
#                                                  signed with
#
# For an .app: the app itself, every .app inside it and every Mach-O file (programs and libraries)
# must verify (codesign --verify --strict) and have that certificate as their signing certificate. An
# ad-hoc signature has none and fails. It reads only; the certificate need not be trusted.
set -euo pipefail
export LC_ALL=C
die() { echo "check_signature: $*" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-signature.XXXXXX")
trap 'case $work in */zhiyi-signature.*) rm -rf -- "$work" ;; esac' EXIT

certificate_of() { # path: the SHA-256 of its signing certificate
    rm -f -- "${work:?}"/certificate*
    codesign -d --extract-certificates="$work/certificate" "$1" >/dev/null 2>&1 || return 1
    [ -s "$work/certificate0" ] || return 1
    shasum -a 256 <"$work/certificate0" | cut -d' ' -f1
}

if [ "${1:-}" = --of ]; then
    [ $# -eq 2 ] || die "usage: check_signature.sh --of PATH"
    certificate_of "$2" || die "no signing certificate (unsigned or ad-hoc): $2"
    exit 0
fi
[ $# -eq 2 ] || die "usage: check_signature.sh PATH SHA256"
path=${1%/}
wanted=$2
[[ $wanted =~ ^[0-9a-f]{64}$ ]] || die "the certificate's SHA-256 is 64 lowercase hex digits"
[ -e "$path" ] || die "no such file: $path"

count=0
check() { # path
    local got
    codesign --verify --strict "$1" || die "the signature does not verify: $1"
    got=$(certificate_of "$1") || die "signed ad-hoc, not with a certificate: $1"
    [ "$got" = "$wanted" ] || die "signed with another certificate ($got): $1"
    count=$((count + 1))
}

check "$path"
if [ -d "$path" ]; then
    while IFS= read -r -d '' file; do
        if [ -d "$file" ]; then
            check "$file"
        else
            # Mach-O, thin or universal, by its first four bytes.
            case $(head -c 4 "$file" | od -An -tx1 | tr -d ' \n') in
                cffaedfe | cefaedfe | feedfacf | feedface | cafebabe | cafebabf) check "$file" ;;
            esac
        fi
    done < <(find "$path" -mindepth 1 \( -type d -name '*.app' -print0 \) -o \( -type f -print0 \))
fi
echo "check_signature: $count signed item(s) of $(basename "$path") have the certificate $wanted"
