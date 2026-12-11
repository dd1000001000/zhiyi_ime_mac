#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# For the job sign-manifest of .github/workflows/macos-release.yml ONLY: signs latest-mac.json for
# the package this run built, with the update key of the environment "update-signing". By hand, on
# your own machine, run make_update_manifest.py instead (docs/macos/release.md).
#
#   ci_sign_manifest.sh DIST OUT
# DIST holds the files of the build (the .pkg, build-info.txt, SHA256SUMS). OUT must not exist; it
# gets latest-mac.json and latest-mac.json.sig, and only after the signature has been checked with
# the public key built into the app of that very package.
#
# Reads MACOS_UPDATE_KEY_PEM (the encrypted private key file, as make_update_key.sh writes it) and
# MACOS_UPDATE_KEY_PASSPHRASE (its password). It runs only for a pushed tag mac-v<x>.<y>.<z>; with a
# secret missing, or anything not matching, it fails and OUT is not made. The key is written to a
# folder of its own under $RUNNER_TEMP, removed when the script ends; neither it nor the password is
# printed or passed as an argument.
set -euo pipefail
set +x
umask 077
PATH=/usr/bin:/bin:/usr/sbin:/sbin

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
die() { echo "::error::ci_sign_manifest: $*" >&2; exit 1; }

key_pem=${MACOS_UPDATE_KEY_PEM:-}
passphrase=${MACOS_UPDATE_KEY_PASSPHRASE:-}
# Not passed on to the programs started below.
unset MACOS_UPDATE_KEY_PEM MACOS_UPDATE_KEY_PASSPHRASE
unset ZHIYI_PRODUCT_ENV

[ $# -eq 2 ] || die "usage: ci_sign_manifest.sh DIST OUT"
dist=$1
out=$2
[ "${GITHUB_ACTIONS:-}" = true ] || die "this runs in a GitHub Actions job only"
[ "${GITHUB_EVENT_NAME:-}" = push ] || die "only a pushed tag is signed for, not ${GITHUB_EVENT_NAME:-nothing}"
[[ ${GITHUB_REF:-} =~ ^refs/tags/mac-v([0-9]+\.[0-9]+\.[0-9]+)$ ]] ||
    die "only a tag mac-v<major>.<minor>.<patch> is signed for (a pre-release has no manifest): ${GITHUB_REF:-}"
version=${BASH_REMATCH[1]}
case ${RUNNER_TEMP:-} in /*) ;; *) die "RUNNER_TEMP is not set" ;; esac
[ -n "$key_pem" ] && [ -n "$passphrase" ] ||
    die "the secrets MACOS_UPDATE_KEY_PEM and MACOS_UPDATE_KEY_PASSPHRASE of the environment update-signing are not both set: nothing is signed"
[ ! -e "$out" ] || die "$out exists already"

release_value() { ZHIYI_CHANNEL=release "$root/mac/package/product_env.sh" get "$1"; }
product=$(release_value PRODUCT_NAME) || die "product.env has no release PRODUCT_NAME"
address=$(release_value UPDATE_BASE_URL) || die "product.env has no release UPDATE_BASE_URL"
public=$(release_value UPDATE_PUBLIC_KEY) || die "product.env has no release UPDATE_PUBLIC_KEY"
[ -n "$address" ] && [ -n "$public" ] || die "product.env has no update address and key: the app has no updates"

pkg="$dist/$product-v$version.pkg"
[ -f "$pkg" ] || die "the build has no $product-v$version.pkg"
grep -q -E "^[0-9a-f]{64}  $product-v${version//./\\.}\\.pkg\$" "$dist/SHA256SUMS" || die "SHA256SUMS does not name the package"
(cd "$dist" && shasum -a 256 --strict -c SHA256SUMS) || die "the files are not those of SHA256SUMS"

work=$(mktemp -d "${RUNNER_TEMP%/}/zhiyi-update.XXXXXX")
trap 'case $work in */zhiyi-update.*) rm -rf -- "$work" ;; esac' EXIT

# The key and the address the application of this package was built with: what its users check with.
pkgutil --expand-full "$pkg" "$work/pkg" || die "the package cannot be expanded"
plist="$work/pkg/component.pkg/Payload/$product.app/Contents/Helpers/ZhiyiSettings.app/Contents/Info.plist"
app_public=$(plutil -extract ZhiyiUpdatePublicKey raw -o - "$plist" 2>/dev/null) || die "the app in the package has no ZhiyiUpdatePublicKey"
app_address=$(plutil -extract ZhiyiUpdateBaseURL raw -o - "$plist" 2>/dev/null) || die "the app in the package has no ZhiyiUpdateBaseURL"
[ "$app_public" = "$public" ] || die "the app in the package was built with another ZhiyiUpdatePublicKey than product.env's"
[ "$app_address" = "$address" ] || die "the app in the package was built with another ZhiyiUpdateBaseURL than product.env's"

options=(--pkg "$pkg" --key "$work/key.pem" --out "$work/signed")
for pair in zh:zh-CN en:en-US; do
    notes="$root/docs/release-notes/$version.${pair#*:}.md"
    [ ! -f "$notes" ] || options+=("--notes-${pair%:*}" "$notes")
done

printf '%s\n' "$key_pem" >"$work/key.pem"
unset key_pem
printf '%s\n' "$passphrase" | /usr/bin/python3 -I -B "$here/make_update_manifest.py" "${options[@]}" ||
    die "latest-mac.json was not signed"
unset passphrase
rm -f -- "${work:?}/key.pem"

/usr/bin/python3 -I -B "$here/make_update_manifest.py" --verify "$work/signed" --public-key "$app_public" ||
    die "the signature does not verify with the public key built into the app: nothing is handed on"
mkdir -p "$out"
cp "$work/signed/latest-mac.json" "$work/signed/latest-mac.json.sig" "$out/"
