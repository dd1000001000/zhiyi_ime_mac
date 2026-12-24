// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// My words to a file and back (Windows 1.8.2, settings/lists_view_model.cc my_words_export_text,
// my_words_file_text, my_words_boxes; web_api_lists.cc my.export, my.import, my.importConfirm).
// The file is in the Add words box's format: a word a line, a Chinese word followed by its pinyin,
// an English word or phrase; lines starting with # are left out. Export writes UTF-8 without a BOM
// and CRLF line ends; import reads every encoding ImportText does (UTF-16, GB18030, Big5), as Notepad
// and older Chinese programs save it.

import Foundation

enum MyWordsFile {
    /// word_list.h kMaxWordListBytes: a larger file is refused before it is read.
    static let maxFileBytes = 64 * 1024 * 1024

    /// The file Export writes: each line of `header` as a comment ("#" for an empty one), then the
    /// Chinese words and then the English ones, each oldest first (`words` is as query_words gives
    /// them, newest first). A Chinese word without pinyin (typed with Wubi only) is the word alone.
    static func exportText(_ words: [MyWord], header: String) -> String {
        var out = ""
        if !header.isEmpty {
            for line in header.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = line.hasSuffix("\r") ? line.dropLast() : line
                out += line.isEmpty ? "#\r\n" : "# " + line + "\r\n"
            }
        }
        for language in ["zh", "en"] {
            for word in words.reversed() where word.language == language && !word.text.isEmpty {
                out += word.text
                if language == "zh" && !word.syllables.isEmpty { out += " " + word.syllables }
                out += "\r\n"
            }
        }
        return out
    }

    /// The file's text as the box takes it (`MyWordOps.boxText`), in any encoding of ImportText.
    static func text(of bytes: Data) -> String {
        MyWordOps.boxText(String(decoding: ImportText.decode([UInt8](bytes)).bytes, as: UTF8.self))
    }

    /// The word lines of `text` in boxes Add takes (at most `MyWordOps.maxLines` lines and
    /// `MyWordOps.maxTextBytes` bytes each, LF ends); empty and # lines are left out, and a line
    /// longer than a box is counted in `tooLong` and left out.
    static func boxes(_ text: String) -> (boxes: [String], tooLong: Int) {
        var boxes: [String] = []
        var box = ""
        var bytes = 0, lines = 0, tooLong = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(line)
            if MyWordOps.wordLineCount(line) == 0 { continue }
            let size = line.utf8.count + 1
            if size > MyWordOps.maxTextBytes {
                tooLong += 1
                continue
            }
            if lines == MyWordOps.maxLines || bytes + size > MyWordOps.maxTextBytes {
                boxes.append(box)
                box = ""
                bytes = 0
                lines = 0
            }
            box += line + "\n"
            bytes += size
            lines += 1
        }
        if lines > 0 { boxes.append(box) }
        return (boxes, tooLong)
    }
}
