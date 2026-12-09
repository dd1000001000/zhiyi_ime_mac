#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# For .github/workflows/macos-release.yml on a GitHub runner ONLY: puts the release signing
# certificate of the repository's secrets into a keychain of its own, and takes it away again. It
# changes the keychain search list of the account it runs under, so it refuses to run anywhere that
# is not a GitHub Actions job. Do not run it on your own Mac.
#
#   ci_keychain.sh create   reads MACOS_SIGNING_P12_BASE64 and MACOS_SIGNING_P12_PASSWORD.
#       Both empty: a tag (GITHUB_REF refs/tags/...) fails; anything else is a rehearsal that is
#       signed ad-hoc, and says so. One empty: fails.
#       Both set: a new keychain under $RUNNER_TEMP with a random password holds the identity; the
#       certificate must be the one of release.SIGNING_CERT_SHA256 when product.env names one.
#       Writes to $GITHUB_OUTPUT: mode=certificate|adhoc, identity=<SHA-1 for codesign, or empty>,
#       certificate=<SHA-256 of the certificate, or empty>. When it fails it leaves nothing behind.
#   ci_keychain.sh delete   removes the keychain and the folder, and restores the search list. Does
#       nothing when there is none: it runs after every build, a failed one too.
#
# The certificate file exists only while it is imported; it and its password are never printed, and
# nothing is written under the folders the workflow uploads.
set -euo pipefail
set +x
umask 077
PATH=/usr/bin:/bin:/usr/sbin:/sbin

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
security=/usr/bin/security
openssl=/usr/bin/openssl
die() { echo "ci_keychain: $*" >&2; exit 1; }

[ "${GITHUB_ACTIONS:-}" = true ] || die "this runs in a GitHub Actions job only (it changes the keychain search list)"
case ${RUNNER_TEMP:-} in /*) ;; *) die "RUNNER_TEMP is not set" ;; esac
[ -d "$RUNNER_TEMP" ] || die "RUNNER_TEMP is not a folder"
folder="${RUNNER_TEMP%/}/zhiyi-signing"
keychain="$folder/signing.keychain-db"
saved="$folder/search-list"

# The user's keychain search list, one path a line (security prints them quoted and indented).
search_list() { "$security" list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'; }

remove_all() {
    local status=0 entry
    local before=()
    [ -d "$folder" ] || return 0
    if [ -f "$saved" ]; then
        while IFS= read -r entry; do [ -z "$entry" ] || before+=("$entry"); done <"$saved"
        "$security" list-keychains -d user -s ${before[@]+"${before[@]}"} || status=1
    fi
    if [ -e "$keychain" ]; then
        "$security" delete-keychain "$keychain" || status=1
    fi
    rm -rf -- "${folder:?}" || status=1
    return "$status"
}

output() { # key=value lines for the later steps
    [ -n "${GITHUB_OUTPUT:-}" ] || die "GITHUB_OUTPUT is not set"
    printf '%s\n' "$@" >>"$GITHUB_OUTPUT"
}

create() {
    local blob=${MACOS_SIGNING_P12_BASE64:-} password=${MACOS_SIGNING_P12_PASSWORD:-}
    local pinned certificate identity keychain_password found
    # Not passed on to the programs started below.
    unset MACOS_SIGNING_P12_BASE64 MACOS_SIGNING_P12_PASSWORD
    if [ -z "$blob" ] && [ -z "$password" ]; then
        case ${GITHUB_REF:-} in
            refs/tags/*) die "a tag release needs the secrets MACOS_SIGNING_P12_BASE64 and MACOS_SIGNING_P12_PASSWORD (environment 'release'): nothing is released without them" ;;
        esac
        echo "::warning title=Not signed with the release certificate::the signing secrets are not set: this rehearsal is signed ad-hoc and is not a release"
        output "mode=adhoc" "identity=" "certificate="
        return 0
    fi
    [ -n "$blob" ] && [ -n "$password" ] ||
        die "one of the secrets MACOS_SIGNING_P12_BASE64 and MACOS_SIGNING_P12_PASSWORD is empty: set both, or neither"
    [ ! -e "$folder" ] || die "the folder for the keychain exists already"
    mkdir -m 700 "$folder"
    trap 'status=$?; [ "$status" = 0 ] || remove_all || true; rm -f -- "${folder:?}/certificate.p12" "${folder:?}/certificate.der"; exit "$status"' EXIT

    printf '%s' "$blob" | /usr/bin/base64 --decode >"$folder/certificate.p12" 2>/dev/null ||
        die "MACOS_SIGNING_P12_BASE64 is not base64"
    printf '%s\n' "$password" | "$openssl" pkcs12 -in "$folder/certificate.p12" -clcerts -nokeys -passin stdin 2>/dev/null |
        "$openssl" x509 -outform DER -out "$folder/certificate.der" 2>/dev/null ||
        die "the secrets do not give a certificate: is the password the one of this .p12 file?"
    certificate=$(shasum -a 256 <"$folder/certificate.der" | cut -d' ' -f1)
    identity=$(shasum -a 1 <"$folder/certificate.der" | cut -d' ' -f1 | tr 'a-f' 'A-F')
    pinned=$(ZHIYI_CHANNEL=release "$root/mac/package/product_env.sh" get SIGNING_CERT_SHA256 2>/dev/null || true)
    if [ -z "$pinned" ]; then
        echo "::notice::product.env names no release.SIGNING_CERT_SHA256: any certificate of the secrets is accepted"
    elif [ "$pinned" != "$certificate" ]; then
        die "the certificate of the secrets (SHA-256 $certificate) is not release.SIGNING_CERT_SHA256 of product.env ($pinned)"
    fi

    search_list >"$saved" || die "the keychain search list cannot be read"
    keychain_password=$("$openssl" rand -hex 32)
    "$security" create-keychain -p "$keychain_password" "$keychain" >/dev/null || die "create-keychain failed"
    "$security" set-keychain-settings -lut 21600 "$keychain" >/dev/null || die "set-keychain-settings failed"
    "$security" unlock-keychain -p "$keychain_password" "$keychain" >/dev/null || die "unlock-keychain failed"
    # (security takes the password as an argument only; the runner is this job's alone.)
    "$security" import "$folder/certificate.p12" -k "$keychain" -f pkcs12 -P "$password" -T /usr/bin/codesign >/dev/null ||
        die "security import did not take the certificate"
    rm -f -- "${folder:?}/certificate.p12"
    # Without this codesign would wait for a click that never comes.
    "$security" set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" >/dev/null 2>&1 ||
        die "set-key-partition-list failed"
    local before=() entry
    while IFS= read -r entry; do [ -z "$entry" ] || before+=("$entry"); done <"$saved"
    "$security" list-keychains -d user -s "$keychain" ${before[@]+"${before[@]}"} || die "the search list cannot be set"
    # A self-signed certificate that is not trusted is listed without -v; codesign signs with it.
    found=$("$security" find-identity -p codesigning "$keychain" | grep -c -i -F -- "$identity" || true)
    [ "$found" != 0 ] || die "the keychain has no code signing identity for this certificate (made with make_signing_cert.sh?)"

    output "mode=certificate" "identity=$identity" "certificate=$certificate"
    echo "signing with the release certificate, SHA-256 $certificate"
}

case ${1:-} in
    create) create ;;
    delete) remove_all || die "the signing keychain could not be removed completely" ;;
    *) die "usage: ci_keychain.sh create|delete" ;;
esac
