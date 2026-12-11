#!/usr/bin/env python3
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
"""Writes and signs latest-mac.json, the manifest the macOS application's updates read.

The release workflow runs it (mac/release/ci_sign_manifest.sh, with the key of the protected
environment "update-signing"); the person who releases can run it by hand too (docs/macos/release.md).

    /usr/bin/python3 -I mac/release/make_update_manifest.py \\
        --pkg <product>-v<version>.pkg --key zhiyi-mac-update.key.pem --out FOLDER \\
        [--notes-zh FILE] [--notes-en FILE] [--published YYYY-MM-DD]

--pkg is the very file attached to the release tagged mac-v<version> (download it from there: a
build of your own has other bytes). The product name, the address of the releases and the public key
are those of the release channel of mac/package/product.env; the private key must be the pair of that
public key. The key's password is asked for (or read from standard input). FOLDER gets
latest-mac.json and latest-mac.json.sig, which go to the release tagged "mac".

    /usr/bin/python3 -I mac/release/make_update_manifest.py --verify FOLDER --public-key KEY

only checks that FOLDER's signature is one of FOLDER's manifest by KEY, a public key as the
application has it built in (ZhiyiUpdatePublicKey). It needs no private key and writes nothing.

The format is what mac/settings reads (Sources/Core/UpdateManifest.swift, PackTrust.verify): UTF-8
JSON {"version", "file", "url", "size", "sha256", "published", "notes"}, url =
<UPDATE_BASE_URL>mac-v<version>/<file>, and in the .sig file the base64 of r || s (64 bytes) of an
ECDSA P-256 / SHA-256 signature of exactly the manifest's bytes. Nothing is sent anywhere.
"""

import argparse
import base64
import datetime
import getpass
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile

OPENSSL = "/usr/bin/openssl"
TAG_PREFIX = "mac-v"  # UpdateRelease.tagPrefix, and the tags of .github/workflows/macos-release.yml
MANIFEST_LIMIT = 256 * 1024  # PackDownloader.manifestLimit
SPKI_HEADER = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d030107034200")


class Failure(Exception):
    pass


def product_value(repository, key):
    """The value of KEY in the release channel of product.env."""
    environment = dict(os.environ, ZHIYI_CHANNEL="release")
    script = os.path.join(repository, "mac", "package", "product_env.sh")
    done = subprocess.run(["/bin/sh", script, "get", key], env=environment, capture_output=True, text=True)
    value = done.stdout.rstrip("\n")
    if done.returncode != 0 or not value:
        raise Failure("the release channel of mac/package/product.env has no %s" % key)
    return value


def openssl(arguments, password=None, what="openssl"):
    done = subprocess.run([OPENSSL] + arguments, input=None if password is None else (password + "\n").encode(),
                          capture_output=True)
    if done.returncode != 0:
        raise Failure(what + " failed")
    return done.stdout


def ask_password():
    if sys.stdin.isatty():
        return getpass.getpass("Password of the private update key: ")
    return sys.stdin.readline().rstrip("\n")


def raw_signature(der):
    """SEQUENCE { INTEGER r, INTEGER s } -> r || s, 32 bytes each."""

    def element(data, tag):
        if len(data) < 2 or data[0] != tag or data[1] >= 0x80 or len(data) < 2 + data[1]:
            raise Failure("openssl wrote a signature in an unexpected form")
        return data[2 : 2 + data[1]], data[2 + data[1] :]

    body, rest = element(der, 0x30)
    out = b""
    for _ in range(2):
        number, body = element(body, 0x02)
        number = number.lstrip(b"\x00")
        if len(number) > 32:
            raise Failure("openssl wrote a signature in an unexpected form")
        out += number.rjust(32, b"\x00")
    if rest or body:
        raise Failure("openssl wrote a signature in an unexpected form")
    return out


def der_signature(raw):
    """The other way, to check with openssl what is about to be published."""
    body = b""
    for number in (raw[:32], raw[32:]):
        number = number.lstrip(b"\x00") or b"\x00"
        if number[0] & 0x80:
            number = b"\x00" + number
        body += bytes([0x02, len(number)]) + number
    return bytes([0x30, len(body)]) + body


def check_signature(data, raw, point):
    """Fails unless raw (r || s) is a signature of data by the public key point (X || Y)."""
    with tempfile.TemporaryDirectory() as work:
        manifest_file = os.path.join(work, "latest-mac.json")
        signature_file = os.path.join(work, "signature.der")
        public_file = os.path.join(work, "public.der")
        public_pem = os.path.join(work, "public.pem")
        write(manifest_file, data)
        write(signature_file, der_signature(raw))
        write(public_file, SPKI_HEADER + b"\x04" + point)
        openssl(["ec", "-pubin", "-inform", "DER", "-in", public_file, "-out", public_pem], what="reading the public key")
        openssl(["dgst", "-sha256", "-verify", public_pem, "-signature", signature_file, manifest_file],
                what="checking the signature")


def verify(folder, public_key):
    """The two files of FOLDER against PUBLIC_KEY, the base64 of X || Y."""
    point = base64.b64decode(public_key, validate=True)
    if len(point) != 64:
        raise Failure("the public key is not the base64 of 64 bytes (X || Y)")
    with open(os.path.join(folder, "latest-mac.json"), "rb") as stream:
        data = stream.read(MANIFEST_LIMIT + 1)
    with open(os.path.join(folder, "latest-mac.json.sig"), "rb") as stream:
        raw = base64.b64decode(stream.read(1024).strip(), validate=True)
    if len(data) > MANIFEST_LIMIT or len(raw) != 64:
        raise Failure("the manifest or its signature has the wrong length")
    check_signature(data, raw, point)
    print("latest-mac.json.sig is a signature of latest-mac.json by that public key")


def notes_text(path):
    with open(path, "rb") as stream:
        data = stream.read(MANIFEST_LIMIT + 1)
    if len(data) > MANIFEST_LIMIT:
        raise Failure("the notes are too long: " + path)
    return data.decode("utf-8-sig").replace("\r\n", "\n").strip()


def write(path, data):
    temporary = path + ".new"
    with open(temporary, "wb") as stream:
        stream.write(data)
    os.replace(temporary, path)


def make(options):
    repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    product = product_value(repository, "PRODUCT_NAME")
    base = product_value(repository, "UPDATE_BASE_URL")
    expected_key = product_value(repository, "UPDATE_PUBLIC_KEY")

    name = os.path.basename(options.pkg)
    # Three numbers: the application offers no pre-release, and a pre-release tag has a suffix.
    found = re.fullmatch(re.escape(product) + r"-v((?:[0-9]+\.){2}[0-9]+)\.pkg", name)
    if not found:
        raise Failure("the package must be named %s-v<major>.<minor>.<patch>.pkg, not %s" % (product, name))
    version = found.group(1)

    published = options.published or datetime.date.today().isoformat()
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", published):
        raise Failure("--published is YYYY-MM-DD")
    notes = {}
    for language, path in (("zh-CN", options.notes_zh), ("en-US", options.notes_en)):
        if path:
            notes[language] = notes_text(path)

    digest = hashlib.sha256()
    size = 0
    with open(options.pkg, "rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
            size += len(block)
    if size == 0:
        raise Failure("the package is empty")

    manifest = {
        "version": version,
        "file": name,
        "url": "%s%s%s/%s" % (base, TAG_PREFIX, version, name),
        "size": size,
        "sha256": digest.hexdigest(),
        "published": published,
        "notes": notes,
    }
    data = (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    if len(data) > MANIFEST_LIMIT:
        raise Failure("the manifest is longer than the application reads")

    password = ask_password()
    public = openssl(["ec", "-in", options.key, "-passin", "stdin", "-pubout", "-outform", "DER"], password,
                     "reading the private key (wrong password, or not an EC key)")
    if len(public) != 91 or not public.startswith(SPKI_HEADER):
        raise Failure("the private key is not an ECDSA P-256 key")
    if base64.b64encode(public[-64:]).decode("ascii") != expected_key:
        raise Failure("this is not the key of release.UPDATE_PUBLIC_KEY in product.env: applications built "
                      "from it would refuse the signature")

    with tempfile.TemporaryDirectory() as work:
        manifest_file = os.path.join(work, "latest-mac.json")
        signature_file = os.path.join(work, "signature.der")
        write(manifest_file, data)
        openssl(["dgst", "-sha256", "-sign", options.key, "-passin", "stdin", "-out", signature_file,
                 manifest_file], password, "signing")
        with open(signature_file, "rb") as stream:
            raw = raw_signature(stream.read())
    # What is published is checked again, against the public key of product.env.
    check_signature(data, raw, base64.b64decode(expected_key))

    os.makedirs(options.out, exist_ok=True)
    write(os.path.join(options.out, "latest-mac.json"), data)
    write(os.path.join(options.out, "latest-mac.json.sig"), base64.b64encode(raw) + b"\n")
    print("signed %s %s (%d bytes, SHA-256 %s)" % (product, version, size, manifest["sha256"]))
    print("  url %s" % manifest["url"])
    print("written: %s and latest-mac.json.sig in %s" % ("latest-mac.json", options.out))
    print("both files go to the release tagged \"mac\", only once the release %s%s is published" % (TAG_PREFIX, version))


def main():
    parser = argparse.ArgumentParser(description="Writes and signs latest-mac.json (see the top of this file).")
    parser.add_argument("--pkg", help="the package attached to the release")
    parser.add_argument("--key", help="the private update key (make_update_key.sh)")
    parser.add_argument("--out", help="the folder for the two files")
    parser.add_argument("--verify", metavar="FOLDER", help="only check the two files of FOLDER against --public-key")
    parser.add_argument("--public-key", help="with --verify: the base64 of X || Y")
    parser.add_argument("--notes-zh", help="release notes in Chinese (UTF-8 text)")
    parser.add_argument("--notes-en", help="release notes in English (UTF-8 text)")
    parser.add_argument("--published", help="YYYY-MM-DD; default today")
    options = parser.parse_args()
    if options.verify is not None:
        if not options.public_key or options.pkg or options.key or options.out:
            parser.error("--verify takes --public-key and nothing else")
    elif not (options.pkg and options.key and options.out) or options.public_key:
        parser.error("--pkg, --key and --out are required (or --verify FOLDER --public-key KEY)")
    try:
        if options.verify is not None:
            verify(options.verify, options.public_key)
        else:
            make(options)
    except (Failure, OSError, ValueError) as error:
        sys.exit("make_update_manifest: %s" % error)


if __name__ == "__main__":
    main()
