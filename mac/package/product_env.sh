#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Reads mac/package/product.env as data (it is never sourced).
#   product_env.sh get KEY    prints the value of KEY for the channel (CHANNEL line), falling back
#                             to COMMON.KEY; exit status 1 when there is none
#   product_env.sh export     prints `KEY='value'` for every key of the channel, one per line
#   product_env.sh channel    prints the channel
#   product_env.sh check KEY VALUE
#                             whether VALUE may be built in as KEY (UPDATE_BASE_URL or
#                             UPDATE_PUBLIC_KEY); "" may (it means: none). Exit status 1 with the
#                             rule when it may not. build_app.sh and mac/settings/build_settings.sh
#                             both ask here, so the rule is written once.
# The file can be another one: ZHIYI_PRODUCT_ENV=<path>. ZHIYI_CHANNEL in the environment
# overrides the CHANNEL line (used to look at the release identity without editing the file); the
# environment variable is prefixed because a bare CHANNEL is a name other tools set.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
file=${ZHIYI_PRODUCT_ENV:-$here/product.env}
[ -f "$file" ] || { echo "product_env: no such file: $file" >&2; exit 2; }

channel=${ZHIYI_CHANNEL:-$(sed -n 's/^CHANNEL=//p' "$file" | head -n 1)}
[ -n "$channel" ] || { echo "product_env: no CHANNEL in $file" >&2; exit 2; }
case $channel in
    *[!A-Za-z0-9_-]*) echo "product_env: bad channel '$channel'" >&2; exit 2 ;;
esac

# The last matching line wins; a key is looked up literally (no regular expression from the caller).
lookup() {  # prefix key
    awk -v want="$1.$2" '
        /^[[:space:]]*#/ { next }
        { i = index($0, "="); if (i == 0) next
          if (substr($0, 1, i - 1) == want) { v = substr($0, i + 1); found = 1 } }
        END { if (found) { print v; exit 0 } exit 1 }' "$file"
}

# UPDATE_BASE_URL. The settings program reads it with releases(at:publicKey:) of
# mac/settings/Sources/Core/PackTrust.swift, and an address it refuses there silently turns updates
# off, so the rule here is a list of what is allowed, stricter than the program's: https://, a host
# of letters, digits, "." and "-" with no "xn--" label, an optional port, and a path of letters,
# digits, "._~+-" and %XX that ends in "/".
url_rule="UPDATE_BASE_URL in product.env must be https://<host>/.../ ending in /: a plain host name (no xn-- label), an optional port, and a path of letters, digits, ._~+- and %XX (mac/package README)"
check_url() {
    [ -n "$1" ] || return 0
    if printf '%s' "$1" | LC_ALL=C grep '[^!-~]' >/dev/null || [ "$(printf '%s\n' "$1" | wc -l)" -ne 1 ] ||
        ! printf '%s\n' "$1" |
            LC_ALL=C grep -E -x 'https://[A-Za-z0-9.-]+(:[0-9]{1,5})?/(([A-Za-z0-9._~+-]|%[0-9A-Fa-f]{2})*/)*' >/dev/null ||
        printf '%s\n' "$1" | LC_ALL=C grep -E -i '^https://([^/]*\.)?xn--' >/dev/null; then
        return 1
    fi
}

# UPDATE_PUBLIC_KEY: the public key of the macOS updates (mac/release/make_update_key.sh writes it):
# an ECDSA P-256 point as base64 of X || Y. It is not the key of the language packs and models:
# the settings program refuses that one for its own updates, and so does this.
key_rule="UPDATE_PUBLIC_KEY in product.env must be the base64 of an ECDSA P-256 public key (X || Y, 64 bytes, as mac/release/make_update_key.sh prints it), and not the key of the language packs and models"
check_key() {
    [ -n "$1" ] || return 0
    [ "$(printf '%s\n' "$1" | wc -l)" -eq 1 ] || return 1
    printf '%s\n' "$1" | LC_ALL=C grep -E -x '[A-Za-z0-9+/]{85}[AQgw]==' >/dev/null || return 1
    # A point of the curve: openssl reads the key. The fixed bytes are the DER header of a P-256
    # public key with an uncompressed point.
    {
        printf '\060\131\060\023\006\007\052\206\110\316\075\002\001\006\010\052\206\110\316\075\003\001\007\003\102\000\004'
        printf '%s\n' "$1" | /usr/bin/base64 --decode
    } | /usr/bin/openssl ec -pubin -inform DER -noout >/dev/null 2>&1 || return 1
    # The packs' key, read where the settings program has it: without that file nothing is accepted.
    packs=$(sed -n 's/.*static let builtinPublicKey = "\([^"]*\)".*/\1/p' "$here/../settings/Sources/Core/PackTrust.swift" 2>/dev/null)
    [ -n "$packs" ] && [ "$1" != "$packs" ]
}

case ${1:-} in
    check)
        [ $# -eq 3 ] || { echo "usage: product_env.sh check UPDATE_BASE_URL|UPDATE_PUBLIC_KEY VALUE" >&2; exit 2; }
        case $2 in
            UPDATE_BASE_URL) check_url "$3" || { echo "$url_rule" >&2; exit 1; } ;;
            UPDATE_PUBLIC_KEY) check_key "$3" || { echo "$key_rule" >&2; exit 1; } ;;
            *) echo "product_env: no rule for '$2'" >&2; exit 2 ;;
        esac
        ;;
    get)
        [ $# -eq 2 ] || { echo "usage: product_env.sh get KEY" >&2; exit 2; }
        case $2 in *[!A-Za-z0-9_]*) echo "product_env: bad key '$2'" >&2; exit 2 ;; esac
        lookup "$channel" "$2" || lookup COMMON "$2" || { echo "product_env: no value for $2" >&2; exit 1; }
        ;;
    export)
        # The same lookup as `get` for every key either prefix has (the channel's value wins over
        # COMMON, the last line of a key wins).
        keys=$(awk -F= -v c="$channel" '
            /^[[:space:]]*#/ { next }
            { n = index($0, "."); e = index($0, "="); if (n == 0 || e == 0 || n > e) next
              p = substr($0, 1, n - 1); k = substr($0, n + 1, e - n - 1)
              if ((p == c || p == "COMMON") && !(k in seen)) { seen[k] = 1; print k } }' "$file")
        for key in $keys; do
            value=$(lookup "$channel" "$key" || lookup COMMON "$key")
            printf "%s='%s'\n" "$key" "$(printf '%s' "$value" | sed "s/'/'\\\\''/g")"
        done
        ;;
    channel) echo "$channel" ;;
    *) echo "usage: product_env.sh get KEY | export | channel | check KEY VALUE" >&2; exit 2 ;;
esac
