// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-table on macOS: the shape-code tables of the Languages & input page (issue #76) for the
// settings program (mac/settings, Core/TableHelper.swift). The Windows settings program does this
// work in its own process (settings/tables_service.cc of v1.9.0, web_api_tables.cc); the Mac
// settings program links no C++, so the file work is here, over the same engine code
// (table_source, table_compiler, table_files, table_word_code). The settings themselves
// (shape_tables, methods.<l>.table:<id>, the lists) are written by the settings program.
//
// Every command prints one JSON object on standard output. Exit status 0: done; 1: refused, the
// object is {"ok": false, "error": <code>, "detail": <text>} and the code has the text
// "tables.err_<code>" in ui.*.json; 2: usage (nothing on standard output).
//
// Where the files are (engine/include/cxxime/table_files.h):
//   <user data>/tables/<id>/source/            the imported file as it was (and its schema, its
//                                              import_tables)
//   <user data>/tables/<id>.{user,learning,order,disabled,words}.tsv
//   <user data>/words_wubi.tsv, words_wubi_hant.tsv   Wubi 86's own words
//   <cache>/<id>.dict.bin / .dict.idx / .json   the compiled table (<local data>/tables by default)
#ifndef CXXIME_TOOLS_TABLE_TOOL_H_
#define CXXIME_TOOLS_TABLE_TOOL_H_

#include <functional>
#include <string>
#include <vector>

namespace cxxime {
namespace table_tool {

inline constexpr int kExitDone = 0;
inline constexpr int kExitRefused = 1;  // the JSON says why
inline constexpr int kExitUsage = 2;    // nothing on standard output

struct Environment {
    std::function<void(const std::string&)> out, err;
    // A file or folder (UTF-8) to the user's Trash; empty: zhiyi::platform::move_to_trash. Tests
    // inject their own.
    std::function<bool(const std::string&)> trash;
    // The compiled tables' folder; empty: local_data_dir() + "tables".
    std::string cache_dir;
};

// `args`: the command and its words and options (no --data-dir / --user-data: the data folders
// are the caller's to set, cxxime::set_data_dir / set_user_data_dir).
int run(const std::vector<std::string>& args, const Environment& environment);

extern const char kUsage[];

}  // namespace table_tool
}  // namespace cxxime

#endif  // CXXIME_TOOLS_TABLE_TOOL_H_
