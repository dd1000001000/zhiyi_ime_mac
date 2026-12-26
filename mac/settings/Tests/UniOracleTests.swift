// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The advanced model as UniStore installs it, found by the input method's own code: find_installed of
// engine/src/uni_model.cc, compiled into Tests/interop/uni_oracle.cc's program (ZHIYI_UNI_ORACLE).

import Foundation

@MainActor
func registerUniOracleTests(oracle: String) {
    func found(_ data: URL, _ server: URL) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: oracle)
        process.arguments = [data.path, server.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return ["could not run"] }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        TestKit.expect(process.terminationReason == .exit && process.terminationStatus == 0, "the oracle ended with \(process.terminationStatus)")
        return output.split(separator: "\n").map(String.init)
    }
    /// What this program reads, as the oracle prints it. The engine's order of the LoRAs is its own.
    func read(_ data: URL) -> [String] {
        guard let installed = UniStore(dataFolder: data).installed() else { return [] }
        return ["uni v\(installed.version) \(data.path)/uni/v\(installed.version)/\(installed.baseFile)"]
            + installed.loras.map { (["lora", $0.id, $0.file] + $0.can).joined(separator: " ") }.sorted()
    }
    func server() -> URL {
        let program = makeTemporaryDirectory("app").appendingPathComponent("llama-server")
        writeData(Data("#!/bin/sh\n".utf8), to: program)
        chmod(program.path, 0o755)
        return program
    }
    func compare(_ data: URL, _ program: URL, _ what: String) {
        let lines = found(data, program)
        TestKit.expectEqual(Array(lines.prefix(1)) + lines.dropFirst().sorted(), read(data), what)
    }

    TestKit.test("advanced oracle: the input method finds what was installed, and nothing after removal") {
        let data = makeTemporaryDirectory("oracle data 数据"), program = server()
        let store = UniStore(dataFolder: data)
        @MainActor func install(_ release: UniRelease, _ loras: [String]) async {
            let error = await packError {
                try await store.install(release.parsed, loras: loras, fetch: { file, place, _ in
                    writeData(release.file(file.file), to: place)
                }, endServers: {})
            }
            TestKit.expectEqual(error, nil)
        }
        TestKit.expectEqual(found(data, program), [])
        await install(UniRelease(), ["compose"])
        TestKit.expectEqual(found(data, program), ["uni v1 \(data.path)/uni/v1/base-Q8_0.gguf", "lora compose lora-compose-q8_0.gguf wubi"])
        await install(UniRelease(), ["correct", "memory"])
        TestKit.expectEqual(found(data, program).count, 4)
        compare(data, program, "a function was added")
        await install(UniRelease(version: 2, seed: 50, baseSeed: 51), [])
        TestKit.expectEqual(found(data, program).count, 4)
        compare(data, program, "updated")
        TestKit.expectEqual(try? await store.remove(endServers: {}, pause: .milliseconds(1)), true)
        TestKit.expectEqual(found(data, program), [])
    }

    TestKit.test("advanced oracle: both sides read a record written otherwise alike") {
        let data = makeTemporaryDirectory("records"), program = server()
        for name in ["base.gguf", "a.gguf", "b.gguf"] { writeData(testBytes(10), to: data.appendingPathComponent("uni/v1/" + name)) }
        func lora(_ id: String, _ file: String, base: String = "1") -> String { #"{"id":"\#(id)","base":"\#(base)","file":"\#(file)"}"# }
        let base = #""base":{"version":"1","file":"base.gguf"}"#
        let records = [
            #"{"version":1,"dir":"v1",\#(base)}"#,
            #"{"version":1,"dir":"v1",\#(base),"loras":[\#(lora("compose", "a.gguf")),\#(lora("choice", "b.gguf"))]}"#,
            #"{"version":1,"dir":"v1",\#(base),"loras":[\#(lora("compose", "a.gguf", base: "2"))]}"#,
            #"{"version":1,"dir":"v1",\#(base),"loras":[\#(lora("compose", "gone.gguf")),\#(lora("later", "b.gguf"))]}"#,
            #"{"version":1,"dir":"v1",\#(base),"loras":[\#(lora("compose", "a.gguf")),\#(lora("compose", "b.gguf"))]}"#,
            #"{"version":1,"dir":"v1","base":{"version":"1","file":"gone.gguf"}}"#,
            #"{"version":1,"dir":"",\#(base)}"#, #"{"version":1,\#(base)}"#, #"{"version":1,"dir":"v1"}"#, "{}", "[]", "{oops", "",
        ]
        for record in records {
            writeData(Data(record.utf8), to: data.appendingPathComponent("uni/uni.json"))
            compare(data, program, record)
        }
        TestKit.expectEqual(found(data, URL(fileURLWithPath: "/nonexistent")), [], "without the program there is no model")
    }
}
