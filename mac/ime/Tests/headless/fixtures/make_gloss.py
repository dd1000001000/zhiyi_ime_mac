#!/usr/bin/env python3
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# make_gloss.py SOURCE.gloss.tsv OUT.gloss: a small language pack for the tests, in the format the
# engine reads (engine/src/glossary.cc). Not the tool that makes the released packs.
#
# SOURCE (UTF-8, tab separated, '#' lines and empty lines skipped):
#   the first line   pack <TAB> source language <TAB> target language
#   every other      word <TAB> syllables ("ping:guo"; empty for an English source) <TAB> sense...
#   a sense          "part:translation", part one of n v adj num pron adv, or ":translation"
# Every entry counts as the main reading of its word. English words are looked up in lower case.
import struct
import sys

PARTS = {"": 0, "n": 1, "v": 2, "adj": 3, "num": 4, "pron": 6, "adv": 7}


def main(source_path, out_path):
    with open(source_path, encoding="utf-8") as source:
        rows = [line.rstrip("\n").split("\t") for line in source if line.strip() and not line.startswith("#")]
    kind, source_language, target_language = rows[0]
    if kind != "pack":
        sys.exit("make_gloss: the first line must be pack<TAB>source<TAB>target")
    entries = {}
    for word, syllables, *senses in rows[1:]:
        key = word + "\t" + syllables if source_language == "zh" else word.lower()
        value = bytearray([1])  # the main reading
        for sense in senses:
            part, text = sense.split(":", 1)
            value += bytes([PARTS[part]]) + text.encode("utf-8") + b"\0"
        value.append(0xFF)
        entries[key.encode("utf-8")] = bytes(value)
    index = bytearray()
    blob = bytearray()
    for key in sorted(entries):  # the engine searches by the bytes of the key
        index += struct.pack("<I", len(blob))
        blob += key + b"\0"
        index += struct.pack("<I", len(blob))
        blob += entries[key]
    header_size = 96
    header = bytearray(header_size)
    struct.pack_into("<8sHHI8s8sII", header, 0, b"ZYGLOSS\0", 1, 0, 1, source_language.encode(),
                     target_language.encode(), len(entries), 20260101)
    struct.pack_into("<III", header, 72, header_size, header_size + len(index), len(blob))
    with open(out_path, "wb") as out:
        out.write(header + index + blob)


if __name__ == "__main__":
    main(*sys.argv[1:3])
