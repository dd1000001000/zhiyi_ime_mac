// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// My words to a file and back (Windows 1.8.2, settings/lists_view_model.cc my_words_export_text,
// my_words_file_text, my_words_boxes; web_api_lists.cc my.export, my.import, my.importConfirm).
// The file is in the Add words box's format: a word a line, a Chinese word followed by its pinyin,
// an English word or phrase; lines starting with # are left out. Export writes UTF-8 without a BOM
// and CRLF line ends; import also reads UTF-16 (by its BOM) and GBK, as Notepad and older Chinese
// programs save it.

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

    /// The file's text as the box takes it (`MyWordOps.boxText`): UTF-16 little or big endian by
    /// its BOM; else UTF-8 (a BOM dropped); else, when that is not valid UTF-8, GBK (GB 18030, which
    /// contains it), as the engine reads an imported word list.
    static func text(of bytes: Data) -> String {
        let all = [UInt8](bytes)
        var text: String
        if all.count >= 2 && (all[0] == 0xFF && all[1] == 0xFE || all[0] == 0xFE && all[1] == 0xFF) {
            let little = all[0] == 0xFF
            var units: [UInt16] = []
            units.reserveCapacity(all.count / 2)
            var index = 2
            while index + 1 < all.count {
                let a = UInt16(all[index]), b = UInt16(all[index + 1])
                units.append(little ? a | b << 8 : a << 8 | b)
                index += 2
            }
            text = String(decoding: units, as: UTF16.self)
        } else {
            let body = all.starts(with: [0xEF, 0xBB, 0xBF]) ? Array(all.dropFirst(3)) : all
            if let utf8 = String(validatingUTF8Bytes: body) {
                text = utf8
            } else {
                let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
                text = String(data: Data(body), encoding: gbk) ?? String(decoding: body, as: UTF8.self)
            }
        }
        return MyWordOps.boxText(text)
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

private extension String {
    /// The text of `bytes` when they are valid UTF-8, else nil.
    init?(validatingUTF8Bytes bytes: [UInt8]) {
        var iterator = bytes.makeIterator()
        var decoder = UTF8()
        var scalars = String.UnicodeScalarView()
        while true {
            switch decoder.decode(&iterator) {
            case let .scalarValue(scalar): scalars.append(scalar)
            case .emptyInput: self = String(scalars); return
            case .error: return nil
            }
        }
    }
}
