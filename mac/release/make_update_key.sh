#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Run by the person who releases, by hand, ONCE (docs/macos/release.md). Makes the key pair of the
# macOS application's own updates. It is a key for latest-mac.json only: the language packs and models
# keep their own, and neither is accepted for the other.
#
#   mac/release/make_update_key.sh OUTPUT_FOLDER
#
# OUTPUT_FOLDER is outside the repository. The password is typed at a prompt. Written there, never
# over an existing file:
#   zhiyi-mac-update.key.pem   the private key (ECDSA P-256), encrypted with the password. SECRET:
#                              never in the repository. Besides the releaser's own machine and offline
#                              copies it is only a secret of the GitHub environment "update-signing"
#                              (docs/macos/release.md). When it is lost, installed applications cannot
#                              be offered updates any more.
#   zhiyi-mac-update.pub       the public key as the application takes it (public).
# Put the printed line into mac/package/product.env; the release workflow signs with the key.
set -euo pipefail
umask 077
PATH=/usr/bin:/bin:/usr/sbin:/sbin

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
# shellcheck source=helper_common.sh
. "$here/helper_common.sh"

[ $# -eq 1 ] || die "usage: make_update_key.sh OUTPUT_FOLDER (outside the repository)"
out=$(outside_repository "$1" "$root")
base=zhiyi-mac-update
none_of "$out" "$base.key.pem" "$base.pub"
new_password "the private update key"

work=$(mktemp -d "$out/.making.XXXXXX")
trap 'case $work in */.making.*) rm -rf -- "$work" ;; esac' EXIT
"$openssl" ecparam -name prime256v1 -genkey -noout -out "$work/plain.pem" 2>/dev/null || die "openssl could not make the key"
printf '%s\n' "$password" | "$openssl" pkcs8 -topk8 -v2 aes-256-cbc -in "$work/plain.pem" -passout stdin \
    -out "$work/$base.key.pem" || die "openssl could not encrypt the key"
# The public key as the application reads it: X || Y, the last 64 of the 91 bytes of the DER form.
"$openssl" ec -in "$work/plain.pem" -pubout -outform DER -out "$work/public.der" 2>/dev/null || die "openssl could not read the key"
[ "$(stat -f %z "$work/public.der")" = 91 ] || die "the public key is not in the expected form"
public=$(tail -c 64 "$work/public.der" | /usr/bin/base64 | tr -d '\n')
said=$("$root/mac/package/product_env.sh" check UPDATE_PUBLIC_KEY "$public" 2>&1) || die "$said"
printf '%s\n' "$public" >"$work/$base.pub"
for name in "$base.key.pem" "$base.pub"; do
    chmod 600 "$work/$name"
    mv -n "$work/$name" "$out/$name"
done

echo "written to $out:"
echo "  $base.key.pem   SECRET, keep it (and a copy) offline"
echo "  $base.pub       public"
echo
echo "Put this line into mac/package/product.env (in place of the empty one):"
echo "  release.UPDATE_PUBLIC_KEY=$public"
