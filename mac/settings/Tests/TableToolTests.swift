// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-table itself (tools/zhiyi_table, built by build_settings.sh) through the settings
// program's client (Core/TableTool.swift), on table files made here: the preview, the import into
// a user data folder of the test, a table's facts and file options, its words, export, import
// again and removal. Files go to a folder of the test (--trash-dir), never to the Trash.

import Foundation

@MainActor
func registerTableToolTests(tool path: String) {
    func setUp(_ label: String) -> (TableTool, URL, URL, URL) {
        let root = makeTemporaryDirectory(label)
        let user = root.appendingPathComponent("user"), trash = root.appendingPathComponent("trash")
        let fixtures = root.appendingPathComponent("fixtures"), cache = root.appendingPathComponent("cache")
        for folder in [user, trash, fixtures, cache] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let tool = ProcessHelperTool(url: URL(fileURLWithPath: path),
                                     extraArguments: ["--data-dir", TestKit.repositoryRoot + "/data", "--user-data", user.path,
                                                      "--cache-dir", cache.path, "--trash-dir", trash.path])
        return (TableTool(tool: tool), user, trash, fixtures)
    }

    func write(_ text: String, _ name: String, in folder: URL, encoding: String.Encoding = .utf8) -> URL {
        let file = folder.appendingPathComponent(name)
        try? text.data(using: encoding)?.write(to: file)
        return file
    }

    let plain = "aa\t工\nab\t式\nabc\t工式\nb\t了\nbb\t子\n"
    let cin = """
        %gen_inp
        %ename Test
        %cname 测试码
        %selkey 1234567890
        %chardef begin
        a 日
        ab 明
        b 月
        %chardef end

        """

    TestKit.test("table tool: the preview of a plain table, a .cin and files that are no table") {
        let (client, _, _, fixtures) = setUp("table-preview")
        do {
            let p = try await client.preview(write(plain, "mine.txt", in: fixtures))
            TestKit.expectEqual(p.format, "plain")
            TestKit.expectEqual(p.encoding, "utf-8")
            TestKit.expectEqual(p.entries, 5)
            TestKit.expectEqual(p.alphabet, "abc")
            TestKit.expectEqual(p.maxCodeLen, 3)
            TestKit.expectEqual(p.headLines.first, "aa\t工")
            TestKit.expectEqual(p.sha256.count, 64)
            let c = try await client.preview(write(cin, "t.cin", in: fixtures))
            TestKit.expectEqual(c.format, "cin")
            TestKit.expectEqual(c.name, "测试码")
            TestKit.expectEqual(c.selkey, "1234567890")
            TestKit.expectEqual(c.entries, 3)
            // Other encodings are found by the helper.
            let g = try await client.preview(write(plain, "gbk.txt", in: fixtures,
                                                   encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                                                       CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))))
            TestKit.expectEqual(g.entries, 5)
            TestKit.expect(g.encoding != "utf-8", "GBK read as \(g.encoding)")
            let u = try await client.preview(write(plain, "utf16.txt", in: fixtures, encoding: .utf16))
            TestKit.expectEqual(u.entries, 5)
            // A line that is not a table's is skipped and said.
            let many = (0..<60).map { "a\(String(UnicodeScalar(97 + $0 % 26)!))\t字\($0)" }.joined(separator: "\n") + "\n"
            let bad = try await client.preview(write(many + "x\n", "bad.txt", in: fixtures))
            TestKit.expectEqual(bad.skipped.badCount, 1)
            TestKit.expectEqual(bad.skipped.badLines.first?.line, 61)
            TestKit.expectEqual(bad.entries, 60)
            TestKit.expectEqual(bad.skipped.warnings, [])
            // What was read otherwise, each with how many lines it is about (Windows 1.9.3).
            let upper = try await client.preview(write(many + "AC\t甲\nAD\t乙\n", "upper.txt", in: fixtures))
            TestKit.expectEqual(upper.skipped.warnings, [TableSkipped.Warning(code: "lowered_codes", count: 2)])
            // A name that is too long is cut at a whole character: 64 bytes hold 21 of these.
            let long = try await client.preview(write(cin.replacingOccurrences(of: "测试码", with: String(repeating: "码", count: 30)),
                                                      "long.cin", in: fixtures))
            TestKit.expectEqual(long.name, String(repeating: "码", count: 21))
        } catch {
            TestKit.fail("preview: \(error)")
        }
        // Refused for its bad lines: they are said with the reason.
        do {
            _ = try await client.preview(write(plain + (0..<20).map { "字\($0)\n" }.joined(), "worse.txt", in: fixtures))
            TestKit.fail("too many bad lines")
        } catch let error as TableToolError {
            TestKit.expectEqual(error.code, "too_many_bad_lines")
            TestKit.expectEqual(error.skipped.badCount, 20)
            TestKit.expect(!error.skipped.badLines.isEmpty)
        } catch {
            TestKit.fail("worse.txt: \(error)")
        }
        for (name, text, code) in [("missing.txt", nil, "read"), ("empty.txt", "", "not_a_table")] as [(String, String?, String)] {
            let file = text.map { write($0, name, in: fixtures) } ?? fixtures.appendingPathComponent(name)
            do {
                _ = try await client.preview(file)
                TestKit.fail("\(name) is no table")
            } catch let error as TableToolError {
                TestKit.expectEqual(error.code, code, name)
                TestKit.expectEqual(error.skipped, TableSkipped(), name)
            } catch {
                TestKit.fail("\(name): \(error)")
            }
        }
    }

    TestKit.test("table tool: import, facts, file options, words, export, import again, delete") {
        let (client, user, trash, fixtures) = setUp("table-import")
        let file = write(cin, "t.cin", in: fixtures)
        do {
            let preview = try await client.preview(file)
            let made = try await client.importTable(file, language: .hans, name: "", defaultName: "导入的码表 {0}", number: 1,
                                                    taken: [], sha256: preview.sha256)
            TestKit.expectEqual(made.id, "t")
            TestKit.expectEqual(made.name, "测试码", "the file's own name")
            TestKit.expectEqual(made.entries, 3)
            TestKit.expectEqual(made.entry.value(at: ["lang"]), .string("zh_hans"))
            TestKit.expectEqual(made.entry.value(at: ["entries"]), .int(3), "shape_tables_json has the count")
            TestKit.expectEqual(Set(made.entry.objectValue?.keys.map { $0 } ?? []),
                                ["id", "name", "lang", "file", "schema", "entries", "sha256"])
            TestKit.expectEqual(made.options.maxCodeLen, 2)
            TestKit.expectEqual(made.options.selectKeys, "custom")
            TestKit.expectEqual(made.options.selectKeysCustom, "1234567890")
            let source = made.entry.value(at: ["file"])?.stringValue ?? ""
            TestKit.expect(FileManager.default.fileExists(atPath: user.appendingPathComponent(source).path), "copied: \(source)")
            // A second import of the same file takes another id.
            let again = try await client.importTable(file, language: .hans, name: "第二", defaultName: "{0}", number: 2,
                                                     taken: ["t"], sha256: "")
            TestKit.expect(again.id != "t", "another id: \(again.id)")
            TestKit.expectEqual(again.name, "第二")

            let info = try await client.info(.hans, "table:t", file: source)
            TestKit.expect(!info.builtin && !info.missing)
            TestKit.expectEqual(info.format, "cin")
            TestKit.expectEqual(info.entries, 3)
            TestKit.expectEqual(info.options, made.options)
            TestKit.expectEqual(try await client.fileOptions(.hans, "table:t"), made.options)

            // Words: a .cin has no rule, so a word needs its code.
            do {
                _ = try await client.addWord(.hans, "table:t", text: "日月", code: "")
                TestKit.fail("no rule, no code")
            } catch let error as TableToolError {
                TestKit.expectEqual(error.code, "no_rule")
            }
            let words = try await client.addWord(.hans, "table:t", text: "日月", code: "ab")
            TestKit.expectEqual(words, [TableWord(code: "ab", text: "日月")])
            do {
                _ = try await client.addWord(.hans, "table:t", text: "日月", code: "ab")
                TestKit.fail("twice")
            } catch let error as TableToolError {
                TestKit.expectEqual(error.code, "exists")
            }
            let tsv = fixtures.appendingPathComponent("out.tsv")
            try await client.exportTSV(.hans, "table:t", to: tsv)
            let exported = (try? String(contentsOf: tsv, encoding: .utf8)) ?? ""
            TestKit.expect(exported.contains("ab\t明") && exported.contains("ab\t日月"), exported)
            let original = fixtures.appendingPathComponent("copy.cin")
            TestKit.expectEqual(try await client.exportOriginal(file: source, to: original), 0)
            TestKit.expectEqual(try? String(contentsOf: original, encoding: .utf8), cin)
            TestKit.expectEqual(try await client.deleteWord(.hans, "table:t", TableWord(code: "ab", text: "日月")), [])
            // Words that start with "--" are words, not options ("--" ends them, table_tool.cc parse).
            let dashed = try await client.addWord(.hans, "table:t", text: "--日", code: "a")
            TestKit.expectEqual(dashed, [TableWord(code: "a", text: "--日")])
            TestKit.expectEqual(try await client.deleteWord(.hans, "table:t", TableWord(code: "a", text: "--日")), [])
            if case .success = await client.call(["add-word", "zh_hans", "table:t", "--x"]) {
                TestKit.fail("without \"--\" a word starting with -- is an option (and its value is missing)")
            }

            // Import again: a new file under the same id and name; the old one goes away.
            let newer = write(cin.replacingOccurrences(of: "b 月\n", with: "b 月\nbb 朋\nabc 朋\nAC 日\n"), "t.cin", in: fixtures)
            let re = try await client.reimport(id: "t", file: newer, language: .hans, name: "测试码", shortCodeFirst: true, sha256: "")
            TestKit.expectEqual(re.id, "t")
            TestKit.expectEqual(re.entries, 6)
            TestKit.expectEqual(re.oldMaxCodeLen, 2, "what the old file gave")
            TestKit.expectEqual(re.options.maxCodeLen, 3)
            TestKit.expectEqual(re.skipped, TableSkipped(), "capitals are a .cin's usual way")
            // A refused file changes nothing; its bad lines are the answer.
            do {
                _ = try await client.reimport(id: "t", file: write(plain + String(repeating: "x\n", count: 20), "worse.txt", in: fixtures),
                                              language: .hans, name: "测试码", shortCodeFirst: true, sha256: "")
                TestKit.fail("too many bad lines")
            } catch let error as TableToolError {
                TestKit.expectEqual(error.code, "too_many_bad_lines")
                TestKit.expectEqual(error.skipped.badCount, 20)
            }
            TestKit.expectEqual(try await client.info(.hans, "table:t", file: source).entries, 6)
            // A typed name over 64 bytes is cut, not refused.
            let named = try await client.importTable(file, language: .hans, name: "a" + String(repeating: "名", count: 40), defaultName: "{0}",
                                                     number: 3, taken: ["t", again.id], sha256: "")
            TestKit.expectEqual(named.name, "a" + String(repeating: "名", count: 21))
            TestKit.expect(try await client.remove(id: named.id, forGood: true))

            // Removal: the files go to the trash folder of the test; a made copy is removed for good.
            TestKit.expect(try await client.remove(id: "t"), "removed")
            TestKit.expect(!FileManager.default.fileExists(atPath: user.appendingPathComponent("tables/t").path))
            let trashed = (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []
            TestKit.expect(!trashed.isEmpty, "in the trash folder")
            TestKit.expect(try await client.remove(id: again.id, forGood: true))
            let after = (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []
            TestKit.expectEqual(after.count, trashed.count, "discard does not use the trash")
        } catch {
            TestKit.fail("import: \(error)")
        }
    }

    TestKit.test("table tool: a Rime dictionary staged with the tables it names reads as the original") {
        // The same header rules in C++ (read_rime_dict_header) and here (Core/RimeTables.swift).
        let (client, _, _, fixtures) = setUp("table-rime")
        try? FileManager.default.createDirectory(at: fixtures.appendingPathComponent("子"), withIntermediateDirectories: true)
        _ = write("---\nname: base\nimport_tables: [ 'more' ]\n...\n工\ta\n式\tab\n", "子/base.dict.yaml", in: fixtures)
        _ = write("---\nname: more\n...\n了\tb\n子\tbb\n", "子/more.dict.yaml", in: fixtures)
        let main = write("# a\nname: main\nimport_tables:\n  - \"子/base\"  # the words\n...\n日\tc\n", "main.dict.yaml", in: fixtures)
        let staging = StagingArea(root: makeTemporaryDirectory("rime-staging").appendingPathComponent("staging", isDirectory: true))
        do {
            let item = try staging.stage(copyOf: main)
            defer { staging.discard(item) }
            try RimeTables.stage(namedBy: main, beside: item)
            let original = try await client.preview(main), copy = try await client.preview(item.file)
            TestKit.expectEqual(original.entries, 5)
            TestKit.expectEqual(copy, original)
        } catch {
            TestKit.fail("\(error)")
        }
    }

    TestKit.test("table tool: a file changed after its preview, and requests it refuses") {
        let (client, _, _, fixtures) = setUp("table-refuse")
        let file = write(plain, "mine.txt", in: fixtures)
        do {
            let preview = try await client.preview(file)
            _ = write(plain + "c\t又\n", "mine.txt", in: fixtures)
            _ = try await client.importTable(file, language: .hans, name: "", defaultName: "{0}", number: 1, taken: [],
                                             sha256: preview.sha256)
            TestKit.fail("the file changed")
        } catch let error as TableToolError {
            TestKit.expectEqual(error.code, "changed")
        } catch {
            TestKit.fail("\(error)")
        }
        // Paths outside the tables' folder, ids that are not a table's, an unknown command.
        for arguments in [["export-original", "../default.json", "/tmp/x"], ["delete", "../x"], ["delete", "cangjie5"],
                          ["info", "en", "table:x"], ["frobnicate"]] {
            if case .success = await client.call(arguments) { TestKit.fail("accepted \(arguments)") }
        }
        do {
            _ = try await client.info(.hant, "table:gone", file: "tables/gone/source/gone.txt")
            let missing = try await client.info(.hant, "table:gone", file: "tables/gone/source/gone.txt")
            TestKit.expect(missing.missing, "a table whose file is gone")
        } catch {
            TestKit.fail("info: \(error)")
        }
    }
}
