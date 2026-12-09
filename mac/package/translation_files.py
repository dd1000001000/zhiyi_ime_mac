#!/usr/bin/env python3
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# What build_app.sh reads for offline translation, run as `python3 -I translation_files.py ...`.
# Standard library only. What it reads (downloaded files) is data: nothing of it is executed.
#
#   translation_files.py packs MANIFEST FOLDER ID...
#       Checks the released language packs against the release's glossary.json: for every ID
#       (<source>-<target>) the manifest names one file; FOLDER holds it with that size and SHA-256,
#       and its header is that of a pack of that pair, version and number of entries, in the format
#       the engine reads (engine/include/cxxime/glossary.h), with the index and the texts inside the
#       file. Prints one line "ID<TAB>FILE" per ID. The manifest's signature is not checked here.
#
#   translation_files.py notices LLAMA_DIR OUT
#       Writes OUT: the licences of the third-party code that llama.cpp (the source folder LLAMA_DIR)
#       compiles into llama-server besides llama.cpp and ggml themselves, taken from that source.
#       It fails when a file or a licence text is not where it is expected, when vendor/, vendor/hash/
#       or licenses/ holds something this list does not know, and when the source folders hold a
#       licence file at any depth that is not quoted (a newer llama.cpp: look at what it added).
#       Code that a source file only says it adapted, with no licence file or text, is not found.
#
#   translation_files.py unreserve FILE
#       Changes FILE, a Mach-O copy whose signature was taken off, in place: sets the size in memory
#       of its __LINKEDIT segment to what the file holds, rounded up to a page, so that two copies of
#       one program can be compared byte for byte. It fails when FILE is not a 64-bit Mach-O file
#       with that segment.
#
# Exit status: 0, or 1 with one line on standard error.
import hashlib
import json
import os
import re
import struct
import sys

PACK_FORMAT = 1  # kGlossaryFormatVersion
PACK_HEADER = 96


class Refused(Exception):
    pass


def regular_file(path):
    if not os.path.isfile(path):
        raise Refused("no such file: " + path)
    return path


def check_pack(entry, pack_id, folder):
    name = entry.get("file")
    if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", name):
        raise Refused("the manifest's file name of %s is not a plain name" % pack_id)
    for key in ("size", "version", "format", "entries"):
        if type(entry.get(key)) is not int or entry[key] <= 0:
            raise Refused("the manifest's %s of %s is not a positive number" % (key, pack_id))
    digest = entry.get("sha256")
    if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise Refused("the manifest's sha256 of %s is not a SHA-256" % pack_id)
    source, target = entry.get("source"), entry.get("target")
    if "%s-%s" % (source, target) != pack_id:
        raise Refused("the manifest's source and target of %s are %s and %s" % (pack_id, source, target))
    if entry["format"] != PACK_FORMAT:
        raise Refused("pack %s has format %d, the engine reads %d" % (pack_id, entry["format"], PACK_FORMAT))
    path = os.path.join(folder, name)
    if not os.path.isfile(path):
        raise Refused("the language pack %s is missing: no %s in ZHIYI_GLOSSARY_DIR" % (pack_id, name))
    size = os.path.getsize(path)
    if size != entry["size"]:
        raise Refused("%s has %d bytes, the manifest says %d" % (name, size, entry["size"]))
    with open(path, "rb") as file:
        data = file.read()
    if hashlib.sha256(data).hexdigest() != digest:
        raise Refused("the SHA-256 of %s is not the manifest's" % name)
    if len(data) < PACK_HEADER or data[:8] != b"ZYGLOSS\0":
        raise Refused("%s is not a language pack" % name)
    file_format, _, version, file_source, file_target, entries = struct.unpack_from("<HHI8s8sI", data, 8)
    index_at, text_at, text_size = struct.unpack_from("<III", data, 72)
    said = (file_format, version, file_source.rstrip(b"\0"), file_target.rstrip(b"\0"), entries)
    wanted = (PACK_FORMAT, entry["version"], source.encode(), target.encode(), entry["entries"])
    if said != wanted:
        raise Refused("the header of %s is not %s's: it says %r" % (name, pack_id, said))
    if index_at < PACK_HEADER or index_at + entries * 8 > size or text_at + text_size > size:
        raise Refused("the index or the texts of %s do not lie inside the file" % name)
    return name


def packs(manifest_path, folder, ids):
    try:
        with open(regular_file(manifest_path), encoding="utf-8") as file:
            listed = json.load(file)["packs"]
        entries = {pack_id: [e for e in listed if e.get("id") == pack_id] for pack_id in ids}
    except (ValueError, KeyError, TypeError, AttributeError):
        raise Refused("ZHIYI_GLOSSARY_MANIFEST is not a glossary.json: " + manifest_path)
    lines = []
    for pack_id in ids:
        if len(entries[pack_id]) != 1:
            raise Refused("the manifest lists %s %d times" % (pack_id, len(entries[pack_id])))
        lines.append("%s\t%s" % (pack_id, check_pack(entries[pack_id][0], pack_id, folder)))
    print("\n".join(lines))


# ---- the licences of what is compiled into llama-server ---------------------------------------

VENDORED = {"CMakeLists.txt", "cpp-httplib", "hash", "miniaudio", "nlohmann", "sheredom", "stb"}
VENDORED_HASH = {"CMakeLists.txt", "hash.cpp", "hash.h", "rotate-bits", "sha1", "sha256", "xxhash"}
LICENSE_FILES = {"LICENSE-jsonhpp"}
# Where llama-server's sources are, searched for licence files at any depth. tools/ui is left out:
# it is the web UI, which build_macos.sh does not build (LLAMA_BUILD_UI=OFF).
SOURCE_FOLDERS = ("common", "ggml", "include", "licenses", "src", "tools", "vendor")
NOT_BUILT = {"tools/ui"}
LICENSE_NAME = re.compile(r"(un)?(licen[cs]es?|copying|copyright|notices?)([-._].*)?", re.I)
# Licence files that COMPONENTS does not quote itself: the same terms are quoted from the code beside
# them.
QUOTED_FROM_THE_CODE = {"vendor/hash/sha256/LICENSE", "vendor/hash/xxhash/LICENSE"}


def whole(text, marker):
    return text if marker in text else None


def comment(text, marker):
    """The first /* ... */ comment that holds `marker`."""
    for match in re.finditer(r"/\*(.*?)\*/", text, re.S):
        if marker in match.group(1):
            return match.group(1)
    return None


def leading_lines(text, marker):
    """The // lines the file starts with, up to the first empty line."""
    block = []
    for line in text.split("\n"):
        if not line.startswith("//"):
            break
        block.append(line[3:] if line.startswith("// ") else line[2:])
    joined = "\n".join(block)
    return joined if marker in joined else None


def spdx_holders(text, marker):
    """The copyright holders the file's SPDX lines name; None unless every SPDX licence there is MIT."""
    if set(re.findall(r"SPDX-License-Identifier:[ \t]*(.*?)[ \t]*$", text, re.M)) != {"MIT"}:
        return None
    holders = dict.fromkeys(re.findall(r"SPDX-FileCopyrightText:[ \t]*(.*?)[ \t]*$", text, re.M))
    joined = "\n".join("Copyright (c) " + holder for holder in holders)
    if marker not in joined:
        return None
    return ("The header's SPDX lines name these copyright holders and give the MIT License, whose text is\n"
            "quoted above for JSON for Modern C++:\n\n" + joined)


def one_line(text, marker):
    for line in text.split("\n"):
        if marker in line:
            return line.strip().lstrip("/").strip()
    return None


# (title, file in the llama.cpp folder, how the text is taken, what it must say)
COMPONENTS = (
    ("cpp-httplib", "vendor/cpp-httplib/LICENSE", whole, "Copyright"),
    ("JSON for Modern C++ (nlohmann/json)", "licenses/LICENSE-jsonhpp", whole, "Niels Lohmann"),
    ("Code inside JSON for Modern C++", "vendor/nlohmann/json.hpp", spdx_holders, "Hoehrmann"),
    ("miniaudio", "vendor/miniaudio/miniaudio.h", comment,
     "This software is available as a choice of the following licenses"),
    ("stb_image", "vendor/stb/stb_image.h", comment, "This software is available under 2 licenses"),
    ("subprocess.h", "vendor/sheredom/subprocess.h", comment, "This is free and unencumbered software"),
    ("xxHash", "vendor/hash/xxhash/xxhash.h", comment, "BSD 2-Clause License"),
    ("SHA-1", "vendor/hash/sha1/sha1.c", comment, "100% Public Domain"),
    ("SHA-256", "vendor/hash/sha256/sha256.c", comment, "Public domain"),
    ("rotate-bits (in the SHA-256 code)", "vendor/hash/rotate-bits/LICENSE.md", whole, "William Casarin"),
    ("base64", "common/base64.hpp", comment, "released into the public domain"),
    ("llamafile sgemm", "ggml/src/ggml-cpu/llamafile/sgemm.cpp", leading_lines, "Mozilla Foundation"),
    ("YaRN rope scaling (in ggml)", "ggml/src/ggml-cpu/ops.cpp", one_line, "MIT licensed. Copyright"),
    ("ggllm.cpp tokenizer code (in llama.cpp)", "src/llama-vocab.cpp", one_line, "[MIT License]"),
)

HEADING = """Third-party code in Contents/Helpers/llama-server

llama-server is built by Zhiyi IME from llama.cpp b11480 (https://github.com/ggml-org/llama.cpp,
MIT License, llama.cpp-LICENSE.txt beside this file, which covers ggml) with a small patch (the same
licence), published in https://github.com/dd1000001000/zhiyi_ime_mac under scripts/llama_server_pos.
The sources it compiles also include the code below, each under its own terms, quoted from them.
"""


def listing(path):
    if not os.path.isdir(path):
        raise Refused("ZHIYI_LLAMA_DIR has no folder " + os.path.basename(path) + "/")
    return {name for name in os.listdir(path) if not name.startswith(".")}


def licence_files(root):
    """The licence files (and folders of them) anywhere in the source folders, as paths with /."""
    found = set()
    for top in SOURCE_FOLDERS:
        for folder, folders, files in os.walk(os.path.join(root, top)):
            here = os.path.relpath(folder, root).replace(os.sep, "/")
            folders[:] = [n for n in folders if not n.startswith(".") and here + "/" + n not in NOT_BUILT]
            found.update(here + "/" + n for n in folders + files if LICENSE_NAME.fullmatch(n))
    return found


def notices(root, out):
    unknown = (listing(os.path.join(root, "vendor")) - VENDORED) | \
        {"vendor/hash/" + n for n in listing(os.path.join(root, "vendor", "hash")) - VENDORED_HASH} | \
        (listing(os.path.join(root, "licenses")) - LICENSE_FILES)
    if unknown:
        raise Refused("llama.cpp holds third-party code this script has no licence for: " + ", ".join(sorted(unknown)))
    unquoted = licence_files(root) - QUOTED_FROM_THE_CODE - {relative for _, relative, _, _ in COMPONENTS}
    if unquoted:
        raise Refused("llama.cpp has licence files that are not quoted: " + ", ".join(sorted(unquoted)))
    parts = [HEADING]
    for title, relative, take, marker in COMPONENTS:
        path = os.path.join(root, *relative.split("/"))
        if not os.path.isfile(path):
            raise Refused("ZHIYI_LLAMA_DIR has no " + relative)
        with open(path, encoding="utf-8", errors="replace") as file:
            text = take(file.read().replace("\r\n", "\n"), marker)
        if text is None:
            raise Refused("%s of ZHIYI_LLAMA_DIR has no licence text saying '%s'" % (relative, marker))
        name = "%s (%s)" % (title, relative)
        parts.append("%s\n%s\n\n%s\n" % (name, "-" * len(name), text.strip("\n")))
    with open(out, "w", encoding="utf-8", newline="\n") as file:
        file.write("\n\n".join(parts))


def unreserve(path):
    """Sets the size in memory of FILE's __LINKEDIT segment to what the file holds, rounded up to a
    page. Used on a copy whose signature was taken off, before two programs are compared."""
    with open(path, "r+b") as handle:
        header = handle.read(32)
        if len(header) != 32 or struct.unpack_from("<I", header)[0] != 0xFEEDFACF:
            raise Refused("not a 64-bit Mach-O file")
        count, size = struct.unpack_from("<II", header, 16)
        commands = handle.read(size)
        at = 0
        for _ in range(count):
            if at + 8 > len(commands):
                break
            command, length = struct.unpack_from("<II", commands, at)
            # segment_command_64: name at 8, vmsize at 32, filesize at 48.
            if command == 0x19 and commands[at + 8 : at + 24].rstrip(b"\0") == b"__LINKEDIT":
                filesize = struct.unpack_from("<Q", commands, at + 48)[0]
                handle.seek(32 + at + 32)
                handle.write(struct.pack("<Q", (filesize + 0x3FFF) & ~0x3FFF))
                return
            if length < 8:
                break
            at += length
        raise Refused("no __LINKEDIT segment")


def main(arguments):
    try:
        if len(arguments) >= 4 and arguments[0] == "packs":
            packs(arguments[1], arguments[2], arguments[3:])
        elif len(arguments) == 3 and arguments[0] == "notices":
            notices(arguments[1], arguments[2])
        elif len(arguments) == 2 and arguments[0] == "unreserve":
            unreserve(arguments[1])
        else:
            raise Refused("usage: translation_files.py packs MANIFEST FOLDER ID... | notices LLAMA_DIR OUT | unreserve FILE")
    except (Refused, OSError, struct.error) as error:
        print("translation_files: %s" % error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
