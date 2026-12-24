// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Profile page's state: the snapshot it read when it opened and what the user chose on it
// (the period, the heatmap's view, each card's scene, the other models unfolded), as profile.js keeps them while the window
// is open. The numbers come from ProfileLogic.swift.
//
// Where the counts come from (web_api_profile.cc profile.get): the input method's
// profile_stats.json, read from the data folder it says it uses (kDataFolderRequest, through the
// same locator as the phrases). The input
// method writes the file at most every profile.flush_seconds, so the page can be up to a minute
// behind, as on Windows. The fake backend shows a made-up year (ProfileSample), never a file.

import Foundation

enum ProfileFile {
    static let name = "profile_stats.json"
    /// A bigger file is not read (400 days of counts are far smaller).
    static let maxBytes = 64 * 1024 * 1024

    /// The account's name as the system shows it, else its short name.
    static func accountName() -> String {
        let full = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return full.isEmpty ? NSUserName() : full
    }

    /// The file's counts: {} when it is missing, too big or not a JSON object.
    static func read(_ path: String) -> JSONValue {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.size] as? NSNumber)?.intValue ?? 0 <= maxBytes,
              let data = FileManager.default.contents(atPath: path),
              let value = try? JSONValue.parse(data), value.isObject else { return .object([:]) }
        return value
    }

    /// Reads the file of the data folder the input method uses (a move under way refuses, as for
    /// the phrases: InputMethodPhraseFolder).
    static func load(from locator: any PhraseFolderLocator) async throws -> ProfileSnapshot {
        let path = try await locator.dataFolder().appendingPathComponent(name).path
        let stats = try await detachedWork { read(path) }
        return ProfileSnapshot(name: accountName(), stats: stats)
    }
}

@MainActor
final class ProfileController: ObservableObject {
    enum State: Equatable {
        case notLoaded, loading, ready, failed(SettingsError)
    }

    @Published private(set) var state: State = .notLoaded
    @Published private(set) var snapshot = ProfileSnapshot.empty
    @Published private(set) var figures = ProfileFigures(stats: .object([:]), today: ProfileDays.today())
    @Published var range: ProfileRange = .last30
    /// The days of the custom period (in either order).
    @Published var custom: (from: Int, to: Int) = (0, 0)
    @Published var heatView: ProfileHeatView = .daily
    /// The scene chosen on each provider's card.
    @Published var scenes: [String: ProfileScene] = [:]
    /// The group of the other models (translation, voice, plugins) is unfolded.
    @Published var othersShown = false
    /// The search's name for that group.
    static let othersAnchor = "profile-plugins"

    private let source: (@Sendable () async throws -> ProfileSnapshot)?
    private let today: () -> Int

    /// `source` nil: nothing to read (the page shows no counts).
    init(source: (@Sendable () async throws -> ProfileSnapshot)?, today: @escaping () -> Int = { ProfileDays.today() }) {
        self.source = source
        self.today = today
    }

    /// The fake backend's: the made-up year.
    static func sample(today: @escaping @Sendable () -> Int = { ProfileDays.today() }) -> ProfileController {
        ProfileController(source: { ProfileSnapshot(name: ProfileSample.name, stats: ProfileSample.stats(today: today())) },
                          today: today)
    }

    /// Reads the counts again (the page calls it each time it opens, as Windows mounts it).
    func load() async {
        guard let source else {
            snapshot = .empty
            figures = ProfileFigures(stats: snapshot.stats, today: today())
            state = .ready
            return
        }
        state = .loading
        do {
            let read = try await source()
            snapshot = read
            figures = ProfileFigures(stats: read.stats, today: today())
            state = .ready
        } catch PhraseError.moving {
            state = .failed(.errno(EBUSY))
        } catch {
            state = .failed(ConfigModel.settingsErrorNonisolated(error))
        }
    }

    /// The days of the chosen period.
    var period: (from: Int, to: Int) { figures.period(range, custom: custom) }

    /// The period chosen as two days (the custom sheet's OK).
    func choose(from: Int, to: Int) {
        custom = (min(from, to), max(from, to))
        range = .custom
    }

    /// A search result for something in the folded group unfolds it.
    func reveal(_ anchor: String) {
        if anchor == Self.othersAnchor { othersShown = true }
    }

    /// The scene a provider's card shows: the one chosen on it while it still has counts, else its first.
    func scene(of provider: ProfileProvider) -> ProfileScene {
        if let chosen = scenes[provider.key], provider.scenes.contains(chosen) { return chosen }
        return provider.scenes.first ?? .word
    }

    /// The day the account started: "Day N of Zhiyi" (nil: the file does not say).
    var dayOfUse: Int? { figures.firstDay.map { figures.today - $0 + 1 } }
}
