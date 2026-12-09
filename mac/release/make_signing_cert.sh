#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Run by the person who releases, by hand, ONCE (docs/macos/release.md). Makes the self-signed code
# signing certificate the releases are signed with, so that macOS sees the same application after an
# upgrade (the microphone permission stays).
#
#   mac/release/make_signing_cert.sh OUTPUT_FOLDER
#
# OUTPUT_FOLDER is outside the repository. The password is typed at a prompt. Written there, mode 600,
# never over an existing file:
#   zhiyi-mac-signing.p12          the certificate and its private key, encrypted with the password.
#                                  SECRET. Keep a copy offline: a lost or replaced certificate means
#                                  every user has to allow the microphone again.
#   zhiyi-mac-signing.p12.base64   the same, as the text of the secret MACOS_SIGNING_P12_BASE64.
#                                  SECRET; delete it once the secret is set.
#   zhiyi-mac-signing.cer          the certificate alone (public).
# Nothing is imported into a keychain and nothing is sent anywhere. The certificate is for code
# signing only, valid 20 years; Apple does not know it, so Gatekeeper treats the application as an
# unsigned one.
set -euo pipefail
umask 077
PATH=/usr/bin:/bin:/usr/sbin:/sbin

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
# shellcheck source=helper_common.sh
. "$here/helper_common.sh"

[ $# -eq 1 ] || die "usage: make_signing_cert.sh OUTPUT_FOLDER (outside the repository)"
out=$(outside_repository "$1" "$root")
base=zhiyi-mac-signing
none_of "$out" "$base.p12" "$base.p12.base64" "$base.cer"
subject="Zhiyi IME macOS release signing"
new_password "the certificate file"

work=$(mktemp -d "$out/.making.XXXXXX")
trap 'case $work in */.making.*) rm -rf -- "$work" ;; esac' EXIT
cat >"$work/openssl.cnf" <<CNF
[req]
distinguished_name = name
prompt = no
[name]
CN = $subject
[signing]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CNF
"$openssl" req -x509 -newkey rsa:3072 -sha256 -nodes -days 7300 -config "$work/openssl.cnf" -extensions signing \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>"$work/openssl.log" ||
    { cat "$work/openssl.log" >&2; die "openssl could not make the certificate"; }
# Triple DES and SHA-1: what macOS `security import` reads. The password protects the file, so it
# has to be a long one.
printf '%s\n' "$password" | "$openssl" pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$subject" \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout stdin -out "$work/$base.p12" ||
    die "openssl could not write the .p12 file"
# The file is read back with the password before it is kept.
printf '%s\n' "$password" | "$openssl" pkcs12 -in "$work/$base.p12" -clcerts -nokeys -passin stdin 2>/dev/null |
    "$openssl" x509 -outform DER -out "$work/$base.cer" || die "the .p12 file cannot be read back"
/usr/bin/base64 <"$work/$base.p12" | tr -d '\n' >"$work/$base.p12.base64"
for name in "$base.p12" "$base.p12.base64" "$base.cer"; do
    chmod 600 "$work/$name"
    mv -n "$work/$name" "$out/$name"
done

sha256=$(shasum -a 256 <"$out/$base.cer" | cut -d' ' -f1)
echo "written to $out:"
echo "  $base.p12          SECRET, keep a copy offline"
echo "  $base.p12.base64   SECRET, the value of the secret MACOS_SIGNING_P12_BASE64"
echo "  $base.cer          public"
"$openssl" x509 -inform DER -in "$out/$base.cer" -noout -enddate | sed 's/^notAfter=/valid until: /'
echo
echo "certificate SHA-256: $sha256"
echo
echo "In the GitHub environment 'release' set the secrets"
echo "  MACOS_SIGNING_P12_BASE64     the contents of $base.p12.base64"
echo "  MACOS_SIGNING_P12_PASSWORD   the password you just typed"
echo "and put this line into mac/package/product.env:"
echo "  release.SIGNING_CERT_SHA256=$sha256"
