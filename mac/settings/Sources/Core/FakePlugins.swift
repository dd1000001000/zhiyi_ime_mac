// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// FakeBackend's model plugins (--fake-backend, the tests): a small stand-in for the operations of
// server/src/plugin_admin.cc. It runs and unpacks nothing: an import takes the plugin's id from the
// zip's file name, a confirmation is said yes to at once unless `refuses` (the real question window
// is the input method's; nothing here is a way for the settings program to answer it), and a job is
// over when it is first looked at, after `waits` looks that say "waiting".

import Foundation

struct FakePlugin: Sendable {
    var id: String
    var name: String
    var version: String
    var declares: [String]
    var summary = ""
    var recorded = false
    /// The consent also says that the text after the caret is sent; one given before 1.9.4 does not.
    var afterRecorded = true
    var voiceRecorded = false
    var voiceStream = false
    var voiceMaxSeconds = 300
    var translateSources = ["zh", "en"]
    var translateTargets = ["en", "ja", "ko", "fr", "de", "es", "ru", "zh"]
    /// "" for a plugin.json that loads.
    var error = ""
}

struct FakePluginStore: Sendable {
    var plugins: [FakePlugin] = []
    /// "" while plugins can run, else the reason of "status".
    var unavailable = ""
    /// The host's entries: {id: {"state": ...}}.
    var states: [String: JSONValue] = [:]
    /// The person answers the question windows with no.
    var refuses = false
    /// This many looks at a job find the question still on screen.
    var waits = 0
    var jobs: [Int: [JSONValue]] = [:]
    var nextJob = 0
    /// The package an "exists" answer holds: job -> the new plugin.
    var held: [Int: FakePlugin] = [:]
}

extension FakeBackend {
    func setPlugins(_ plugins: [FakePlugin]) { pluginStore.plugins = plugins }
    func changePlugins(_ change: @Sendable (inout FakePluginStore) -> Void) { change(&pluginStore) }

    func pluginAnswer(_ request: JSONValue) -> JSONValue {
        func text(_ key: String) -> String { request.value(at: [key])?.stringValue ?? "" }
        func done(_ extra: [String: JSONValue] = [:]) -> JSONValue {
            var object = extra
            object["ok"] = .bool(true)
            return .object(object)
        }
        func refused(_ error: String, _ detail: String = "") -> JSONValue {
            .object(["ok": .bool(false), "error": .string(error), "detail": .string(detail)])
        }
        func job(_ states: [JSONValue]) -> JSONValue {
            pluginStore.nextJob += 1
            pluginStore.jobs[pluginStore.nextJob] = states
            return done(["job": .int(pluginStore.nextJob)])
        }
        func finished(_ result: [String: JSONValue]) -> JSONValue {
            .object(["state": .string("done"), "result": .object(result)])
        }
        func failed(_ error: String, _ detail: String = "") -> JSONValue {
            .object(["state": .string("failed"), "error": .string(error), "detail": .string(detail), "result": .object([:])])
        }
        func asked(_ answer: JSONValue) -> JSONValue {
            job(Array(repeating: JSONValue.object(["state": .string("waiting")]), count: pluginStore.waits) + [answer])
        }
        let id = text("id")
        let index = pluginStore.plugins.firstIndex { $0.id == id }

        switch text("op") {
        case "status":
            return done(["available": .bool(pluginStore.unavailable.isEmpty), "reason": .string(pluginStore.unavailable),
                         "plugins": .object(pluginStore.states)])
        case "list":
            let rows: [JSONValue] = pluginStore.plugins.sorted { $0.id < $1.id }.map { plugin in
                guard plugin.error.isEmpty else {
                    return .object(["id": .string(plugin.id), "valid": .bool(false), "error": .string(plugin.error)])
                }
                var row: [String: JSONValue] = [
                    "id": .string(plugin.id), "valid": .bool(true), "name": .string(plugin.name),
                    "version": .string(plugin.version), "description": .string(plugin.summary),
                    "declares": .array(plugin.declares.map(JSONValue.string)),
                    "recorded": .bool(plugin.recorded),
                    "after_recorded": .bool(plugin.recorded && plugin.afterRecorded), "voice_recorded": .bool(plugin.voiceRecorded)]
                if plugin.declares.contains("voice") {
                    row["voice_stream"] = .bool(plugin.voiceStream)
                    row["voice_max_seconds"] = .int(plugin.voiceMaxSeconds)
                }
                if plugin.declares.contains("translate") {
                    row["translate_sources"] = .array(plugin.translateSources.map(JSONValue.string))
                    row["translate_targets"] = .array(plugin.translateTargets.map(JSONValue.string))
                }
                return .object(row)
            }
            return done(["plugins": .array(rows), "next": .int(rows.count), "more": .bool(false)])
        case "reload":
            return done()
        case "job":
            let number = request.value(at: ["job"])?.intValue ?? 0
            guard var states = pluginStore.jobs[number], let first = states.first else { return refused("not_found") }
            if states.count > 1 { states.removeFirst() }
            pluginStore.jobs[number] = states
            var object = first.objectValue ?? [:]
            object["ok"] = .bool(true)
            return .object(object)
        case "inspect":
            guard let index else { return refused("not_found") }
            let plugin = pluginStore.plugins[index]
            return job([finished([
                "id": .string(plugin.id), "name": .string(plugin.name), "version": .string(plugin.version),
                "command": .string("/usr/bin/python3 -I run.py"), "env": .object([:]),
                "folder": .string("/fake/plugins/" + plugin.id), "files": .int(3), "bytes": .int(48_000),
                "signature": .object(["state": .string("apple"), "signer": .string(""), "team": .string(""),
                                      "quarantined": .bool(false)]),
                "consent": .string(plugin.recorded ? "granted" : "needed"),
            ])])
        case "confirm":
            guard pluginStore.unavailable.isEmpty else { return refused("unavailable", pluginStore.unavailable) }
            guard let index else { return refused("not_found") }
            let after = request.value(at: ["after"]) == .bool(true)
            if pluginStore.plugins[index].recorded && (!after || pluginStore.plugins[index].afterRecorded) {
                let needsVoice = pluginStore.plugins[index].declares.contains("voice") && !pluginStore.plugins[index].voiceRecorded
                return job([finished(["id": .string(id), "asked": .bool(false), "voice_ack_needed": .bool(needsVoice)])])
            }
            if pluginStore.refuses { return asked(failed("declined")) }
            pluginStore.plugins[index].recorded = true
            pluginStore.plugins[index].afterRecorded = true
            return asked(finished(["id": .string(id), "asked": .bool(true),
                                   "voice_ack_needed": .bool(pluginStore.plugins[index].declares.contains("voice"))]))
        case "confirm_voice":
            guard let index else { return refused("not_found") }
            if pluginStore.refuses { return asked(failed("declined")) }
            pluginStore.plugins[index].voiceRecorded = true
            return asked(finished(["id": .string(id)]))
        case "delete":
            guard index != nil else { return refused("not_found") }
            pluginStore.plugins.removeAll { $0.id == id }
            let next = ModelRules.clearing(id, in: config).reduce(config) { $0.setting($1.0.path, to: $1.1) }
            if next != config { pushExternalChange(next) }
            return job([finished(["id": .string(id)])])
        case "import":
            guard pluginStore.unavailable.isEmpty else { return refused("unavailable", pluginStore.unavailable) }
            let name = (text("file") as NSString).deletingPathExtension.lowercased()
            guard ModelRules.isPluginID(name) else { return job([failed("no_manifest")]) }
            let plugin = FakePlugin(id: name, name: name, version: "1.0", declares: ["rank", "compose", "next"])
            if let existing = pluginStore.plugins.first(where: { $0.id == name }) {
                let answer = job([.object(["state": .string("exists"), "result": .object([
                    "id": .string(name), "version": .string(plugin.version),
                    "installed_version": .string(existing.version), "keep_both_id": .string(name + "-2")])])])
                pluginStore.held[pluginStore.nextJob] = plugin
                return answer
            }
            pluginStore.plugins.append(plugin)
            return job([finished(["id": .string(name), "version": .string(plugin.version)])])
        case "import_commit":
            let number = request.value(at: ["job"])?.intValue ?? 0
            guard var plugin = pluginStore.held.removeValue(forKey: number) else { return refused("not_found") }
            if text("mode") == "replace" {
                pluginStore.plugins.removeAll { $0.id == plugin.id }
                pluginStore.plugins.append(plugin)
                pluginStore.jobs[number] = [finished(["id": .string(plugin.id), "replaced": .bool(true)])]
            } else {
                plugin.id += "-2"
                pluginStore.plugins.append(plugin)
                pluginStore.jobs[number] = [finished(["id": .string(plugin.id)])]
            }
            return done(["job": .int(number)])
        case "import_cancel":
            pluginStore.held.removeValue(forKey: request.value(at: ["job"])?.intValue ?? 0)
            return done()
        default:
            return refused("bad_request")
        }
    }
}
