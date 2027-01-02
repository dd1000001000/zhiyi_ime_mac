// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the settings window needs from the input method. The real implementation (SocketBackend)
// talks over the control socket; `FakeBackend` is what the tests, --selftest and --fake-backend
// use. Everything is async and Sendable: the socket is never touched on the main thread.

import Foundation

struct BackendInfo: Equatable, Sendable {
    var version: String
    var build: String
}

/// Things the user asks for that are not a configuration value.
enum SettingsAction: Equatable, Sendable {
    /// "Clear learning data" of the Dictionaries page.
    case clearLearningData
    /// "Delete all records" of the Privacy page.
    case deleteExperienceRecords
    /// "Clear statistics" of the Privacy page (issue #78): the input method forgets the Profile
    /// page's counts and deletes profile_stats.json (lexicon operation clear_profile_stats).
    case clearProfileStats
    /// "Clear app input records" of the Languages & input page: the input state kept for each application.
    case clearAppLanguages
}

protocol SettingsBackend: Sendable {
    /// The effective configuration (the user's default.json merged over the defaults).
    func loadConfig() async throws -> JSONValue
    /// Merges a JSON merge patch into the user's configuration and applies it. Returns the
    /// effective configuration after the patch: the engine may have normalised a value (a page
    /// size out of range), and the window shows what the engine really uses.
    func applyPatch(_ patch: JSONValue) async throws -> JSONValue
    func info() async throws -> BackendInfo
    func perform(_ action: SettingsAction) async throws
    /// New effective configurations that did not come from this window (the menu changed the
    /// input style, a second settings window, the file was edited).
    /// Async so that the stream is registered when the call returns: nothing pushed after it is lost.
    func changes() async -> AsyncStream<JSONValue>
}
