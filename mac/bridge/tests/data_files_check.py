#!/usr/bin/env python3
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
"""Every name the sources put directly in the user data folder, or in its local/, must be on the list
of shared/include/cxxime/data_files.h: a data folder move and uninstall.sh --purge know Zhiyi's files
by it, and leave anything else behind as the user's.

    data_files_check.py REPOSITORY

Reads the C++, Objective-C++ and Swift sources (not the tests) and looks at
  * user_data_path(...), local_data_path(...) and the small helpers that only pass a name on to them;
  * a path joined to user_data_dir(), local_data_dir() or a user_dir;
  * every other line with user_data_dir() or local_data_dir() (DIRECT: how many a file has, and the
    names it makes with them);
  * in Swift, appendingPathComponent on the data folder, and a path joined to it.
A name that is a string or a k... constant is found by itself. Code that makes a name is listed in
MADE with the names it can make, or as OTHER. An entry of these tables that matches nothing any more
is an error.
"""
import pathlib
import re
import sys

HEADER = "shared/include/cxxime/data_files.h"
SOURCES = ("engine", "server", "shared", "platform", "tools", "settings", "mac")
SUFFIXES = (".cc", ".cpp", ".c", ".h", ".mm", ".m", ".swift")
# Where the folders themselves are made; no name is put in them there. (settings/editor_*, the Windows
# program's own windows, are left out too: not built here.)
SKIPPED = ("shared/src/data_path.cc", "shared/src/data_path_internal.h", "shared/include/cxxime/data_path.h", HEADER)

METHODS = ("pinyin", "pinyin_hant", "wubi", "wubi_hant")


def of_methods(*stems):
    return [f"{stem}_{method}.tsv" for stem in stems for method in METHODS]


USER_FILES = [f"{stem}_{method}.tsv" for stem in ("user", "learning", "candidate_order", "disabled")
              for method in METHODS + ("jyutping",)]
WORDS = ["words_wubi.tsv", "words_wubi_hant.tsv"]
CARDS = ["voice-gpu.json", "translator-gpu.json"]
STATES = ["default.json", "input_state.json", "learning_english.json", "learning_fuzzy.txt", "learning_typo.txt"]

OTHER = ()      # another folder than the data folder (the app's data, one inside a folder of the list)

# file -> the argument as written (spaces folded) -> the names it can be.
MADE = {
    "engine/src/dict_user_data.cc": {"(kind == UserDictKind::WUBI": ["user_wubi.tsv", "user_pinyin.tsv"]},
    "engine/src/own_voice.cc": {"const char* filename": OTHER},  # macOS: its own local_data_path
    "engine/src/table_files.cc": {
        "files.user.c_str()": of_methods("user") + ["tables/x.user.tsv"],
        "files.learning.c_str()": of_methods("learning") + ["tables/x.learning.tsv"],
        "files.order.c_str()": of_methods("candidate_order") + ["tables/x.order.tsv"],
        "files.disabled.c_str()": of_methods("disabled") + ["tables/x.disabled.tsv"],
        "table_user_files(chinese, method).words.c_str()": WORDS + ["tables/x.words.tsv"],
        "path": ["tables/x/source/x.txt"],  # ShapeTable::file and ::schema
    },
    "server/src/session_manager.cc": {
        '(std::string(stem) + "_jyutping.tsv").c_str()': [name for name in USER_FILES if "jyutping" in name],
        'user_file_name("user", kind, script).c_str()': of_methods("user"),
        'user_file_name("learning", kind, script).c_str()': of_methods("learning"),
        'user_file_name("candidate_order", kind, script).c_str()': of_methods("candidate_order"),
        'user_file_name("disabled", kind, script).c_str()': of_methods("disabled"),
        "name.c_str()": USER_FILES + STATES,
        'cxxime::table_user_files(cxxime::Language::kHans, "wubi").words.c_str()': ["words_wubi.tsv"],
    },
    "server/src/user_backup_service.cc": {
        "name.c_str()": USER_FILES + WORDS,
        # user_folder, read_user_file, write_user_file: the folders and files of a backup.
        "name": USER_FILES + WORDS + STATES + ["tables/x", "schemes/x", "auxcode/x", "skins/x", "plugins/x",
                                               ".backup-staging/x"],
        "mapping.file_name": USER_FILES + STATES,
    },
    "settings/installed_models.cc": {"file.c_str()": CARDS},
    "tools/zhiyi_table/table_tool.cc": {
        "(language == Language::kHant": WORDS,
        "relative": ["tables/x/source/x.txt"],
    },
    "mac/settings/Sources/Core/DataFolder.swift": {"incompleteMarker": [".zhiyi-incomplete"]},
    "mac/settings/Sources/Core/ExperienceRecords.swift": {"logFolderName": ["logs/x"]},
    "mac/settings/Sources/Core/InputLogic.swift": {
        'entry.path.replacingOccurrences(of: "\\\\", with: "/")': OTHER, '"dictionary_manifest.json"': OTHER,
    },
    "mac/settings/Sources/Core/PackStore.swift": {
        '"local/" + kind.folderName': ["voice/x", "voice-qwen3-asr/x"],
        '"local/" + SpeakerModel.folderName': ["voice-own/x"], '"uv_chars.tsv"': OTHER, "$0": OTHER,
        "model": OTHER, "file.file": OTHER,
    },
    "mac/settings/Sources/Core/PhraseFile.swift": {"relativePath": ["phrases/phrases.ini"]},
    "mac/settings/Sources/Core/ProfileController.swift": {"name": ["profile_stats.json"]},
    "mac/settings/Sources/Core/PunctuationLogic.swift": {"PunctUserFile.name": ["default.json"]},
    "mac/settings/Sources/Core/SchemeChoices.swift": {
        "AuxUserTables.folderName": ["auxcode/x"], "id": OTHER, '"scheme.json"': OTHER, '"chars.tsv"': OTHER,
        "name": OTHER,
    },
    "mac/settings/Sources/Core/UniStore.swift": {
        "kind.folderName": ["uni/x", "uni-1.7b/x"], "found.baseFile": OTHER, "$0.file": OTHER, "$1": OTHER, "name": OTHER,
        "$0.baseFile": OTHER, "item.file.file": OTHER,
    },
    "mac/settings/Sources/Core/UserFilesLogic.swift": {"id": OTHER, "$0": OTHER},
    "mac/settings/Sources/Core/VoiceLogic.swift": {'"model.int8.onnx"': OTHER, '"tokens.txt"': OTHER},
    "mac/ime/App/SelfTest.swift": {'"data"': OTHER},
}
# file -> (lines that use the folder itself, the names made from it)
DIRECT = {
    "engine/src/dict_user_data.cc": (1, []),  # its names are in MADE
    "engine/src/machine_translation.cc": (2, ["translator/x"]),
    "engine/src/uni_model.cc": (2, ["uni/x"]),
    "engine/src/voice_files.cc": (1, ["voice/x", "voice-qwen3-asr/x", "voice-own/x"]),
    "mac/bridge/ZYBSkin.mm": (1, ["skin_loading"]),
    "server/src/skin_loader.cc": (1, ["skin_loading", "skin_status.json"]),
    "shared/src/diagnostic_log_path.cc": (1, ["logs/x"]),
    "shared/src/skin_package.cc": (1, ["skins/x"]),
    "tools/zhiyi_table/table_tool.cc": (2, ["tables/x"]),
}


def strip_comments(text):
    """Comments blanked, strings kept, lines kept."""
    pattern = re.compile(r'"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*.*?\*/', re.S)
    return pattern.sub(lambda m: m.group(0) if m.group(0)[0] == '"' else re.sub(r"[^\n]", " ", m.group(0)), text)


def argument(text, start):
    """The text from `start` (after an open parenthesis) to the one that closes it, or to a comma."""
    depth, at, quoted = 0, start, False
    while at < len(text):
        c = text[at]
        if quoted:
            if c == "\\":
                at += 1
            elif c == '"':
                quoted = False
        elif c == '"':
            quoted = True
        elif c in "([{":
            depth += 1
        elif c in ")]}":
            if depth == 0:
                break
            depth -= 1
        elif c == "," and depth == 0:
            break
        at += 1
    return " ".join(text[start:at].split())


def lists_of(header):
    lists = {}
    for match in re.finditer(r"constexpr const wchar_t\* (k\w+)\[\] = \{(.*?)\};", strip_comments(header), re.S):
        lists[match.group(1)] = re.findall(r'L"([^"]*)"', match.group(2))
    return lists


class Check:
    def __init__(self, header, made, direct):
        lists = lists_of(header)
        self.folders = set(lists.get("kDataFolders", []))
        self.files = set(lists.get("kDataFiles", [])) | set(lists.get("kMacDataFiles", []))
        self.made, self.direct = made, direct
        self.constants, self.problems, self.used = {}, [], set()
        self.found = 0

    def problem(self, where, text):
        self.problems.append(f"{where}: {text}")

    def name(self, where, path):
        parts = [part for part in re.split(r"[/\\]+", path) if part]
        if parts and parts[0] == "local":
            parts = parts[1:]
        if not parts:
            return
        first, deeper = parts[0], len(parts) > 1
        if deeper and first not in self.folders:
            self.problem(where, f'"{first}" is not in kDataFolders of {HEADER}')
        elif first not in self.folders and first not in self.files:
            self.problem(where, f'"{first}" is not on the list of {HEADER}')

    def expression(self, where, text):
        self.found += 1
        file = where.rsplit(":", 1)[0]
        if text in self.made.get(file, {}):
            self.used.add((file, text))
            for name in self.made[file][text]:
                self.name(where, name)
            return
        literal = re.match(r'"((?:\\.|[^"\\])*)"', text)
        constant = re.match(r"(?:\w+::)*(k[A-Z]\w*)\b", text)
        if literal:
            path = literal.group(1).replace("\\\\", "\\")
            rest = text[literal.end():].strip()
            # A name that goes on after the string is only known up to the last separator.
            if rest and not re.search(r"[/\\]", path.replace("local/", "", 1)) or path == "local/" and rest:
                self.problem(where, f"cannot tell the name: {text}")
            else:
                self.name(where, path.split("\\(")[0])
        elif constant and self.constants.get(constant.group(1)):
            for value in self.constants[constant.group(1)]:
                self.name(where, value)
        else:
            self.problem(where, f"cannot tell the name: {text} (add it to MADE)")

    def cpp(self, name, text):
        for match in re.finditer(r"\b(?:user_data_path|local_data_path)\s*\(", text):
            where = f"{name}:{text.count(chr(10), 0, match.start()) + 1}"
            self.expression(where, argument(text, match.end()))
        joined = r"(?:\b(?:user|local)_data_dir\(\)|\buser_dir_?)\s*\+\s*"
        for match in re.finditer(joined, text):
            where = f"{name}:{text.count(chr(10), 0, match.start()) + 1}"
            self.expression(where, re.split(r";|\s\?\s", argument(text, match.end()))[0].strip())
        others = [line for line in text.split("\n") if re.search(r"\b(?:user|local)_data_dir\(\)", line)
                  and not re.search(joined, line)]
        self.direct_uses(name, len(others))

    def direct_uses(self, name, count):
        expected, names = self.direct.get(name, (0, []))
        if count != expected:
            self.problem(name, f"{count} lines use the data folder itself, DIRECT says {expected}: see what they put there")
        for made in names:
            self.name(name, made)

    def swift(self, name, text):
        if not re.search(r"[dD]ataFolder|userData", text):
            return
        for match in re.finditer(r"\b(?:dataFolder(?:\(\))?|data|folder|userData)\s*\.appendingPathComponent\(", text):
            self.expression(f"{name}:{text.count(chr(10), 0, match.start()) + 1}", argument(text, match.end()))
        for match in re.finditer(r'\b(?:dataFolder|current)\s*\+\s*"/"\s*\+\s*', text):
            self.expression(f"{name}:{text.count(chr(10), 0, match.start()) + 1}", argument(text, match.end()).split()[0])

    def run(self, sources):
        for text in sources.values():
            for match in re.finditer(r'\b(k[A-Z]\w*)(?:\[\])?\s*=\s*L?"([^"]*)"', text):
                self.constants.setdefault(match.group(1), set()).add(match.group(2))
        for name, text in sorted(sources.items()):
            (self.swift if name.endswith(".swift") else self.cpp)(name, text)
        for file, arguments in self.made.items():
            for text in arguments:
                if (file, text) not in self.used:
                    self.problem("data_files_check.py", f"nothing in {file} matches {text} of MADE any more")
        for name in self.direct:
            if name not in sources:
                self.problem("data_files_check.py", f"{name} of DIRECT is not there")
        return self.problems


def read_sources(root):
    sources = {}
    for top in SOURCES:
        for path in sorted((root / top).rglob("*")):
            name = path.relative_to(root).as_posix()
            if path.suffix not in SUFFIXES or name in SKIPPED or name.startswith("settings/editor_") or re.search(r"(^|/)[tT]ests?/", name):
                continue
            sources[name] = strip_comments(path.read_text(encoding="utf-8", errors="replace"))
    return sources


def self_test(header):
    """The check must be able to fail."""
    def problems(name, text):
        return Check(header, {}, {}).run({name: strip_comments(text)})

    good = ('a.cc', 'f(user_data_path("default.json")); g(local_data_path("voice/x")); // user_data_path("no")\n')
    bad = (("a.cc", 'user_data_path("new-file.json");'), ("a.cc", 'user_data_path("default.json/x");'),
           ("a.cc", "user_data_path(name.c_str());"), ("a.cc", "x = local_data_dir();"),
           ("a.mm", 'y = user_data_dir() + "cache/";'), ("a.cc", 'user_data_path("local/new/");'),
           ("a.swift", 'dataFolder.appendingPathComponent("new")'), ("a.swift", 'dataFolder.appendingPathComponent(name)'),
           ("a.swift", 'let x = dataFolder + "/" + other'))
    wrong = [f"accepts {text}" for name, text in bad if not problems(name, text)]
    if problems(*good):
        wrong.append(f"refuses {good[1]}: {problems(*good)}")
    return wrong


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    root = pathlib.Path(sys.argv[1])
    header = (root / HEADER).read_text(encoding="utf-8")
    check = Check(header, MADE, DIRECT)
    problems = [f"self test: {text}" for text in self_test(header)] + check.run(read_sources(root))
    if len(check.folders) < 10 or len(check.files) < 30:
        problems.append(f"{HEADER}: its lists were not read")
    if check.found < 60:
        problems.append(f"only {check.found} names were found: the patterns no longer fit the sources")
    for text in problems:
        print(text)
    if problems:
        sys.exit(1)
    print(f"data_files_check: ok ({check.found} names in the sources)")


if __name__ == "__main__":
    main()
