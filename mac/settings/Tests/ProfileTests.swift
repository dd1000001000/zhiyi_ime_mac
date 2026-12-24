// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Profile page (Windows 1.9.0, issue #78): the day numbers, the periods, the year's heatmap,
// the totals and streaks, the model cards' counts and speed, the insights, the words they are shown
// in, reading profile_stats.json, the made-up year of the fake backend, and the Privacy page's
// switch and "Clear statistics" (profile.js, web_api_profile.cc).

import Foundation

@MainActor
func registerProfileTests() {
    let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
    func strings(_ language: String) -> UIStrings { UIStrings.load(language: language, from: directory) }
    let d = ProfileDays.number

    // A file of a few days: typing and the models' counts.
    func stats(_ days: [String: JSONValue], bounds: [Int] = [10, 100], extra: [String: JSONValue] = [:]) -> JSONValue {
        var object: [String: JSONValue] = ["version": .int(1), "first_day": .string("2026-01-01"),
                                           "latency_bounds_ms": .array(bounds.map(JSONValue.int)), "days": .object(days)]
        for (key, value) in extra { object[key] = value }
        return .object(object)
    }
    func typing(_ han: Int, method: String = "full", language: String = "hans") -> JSONValue {
        .object(["typing": .object([language: .object([method: .object(["han": .int(han), "commits": .int(1)])])])])
    }

    TestKit.test("profile: day numbers, dates and weekdays (Monday first)") {
        TestKit.expectEqual(d(1970, 1, 1), 0)
        TestKit.expectEqual(ProfileDays.text(d(2026, 12, 19)), "2026-12-19")
        TestKit.expectEqual(ProfileDays.parse("2024-02-29"), d(2024, 2, 29))
        TestKit.expectEqual(ProfileDays.parse("2026-02-30"), nil, "not a day")
        TestKit.expectEqual(ProfileDays.parse("2026-1-01"), nil)
        TestKit.expectEqual(ProfileDays.parse("x"), nil)
        TestKit.expect(ProfileDays.date(d(2000, 3, 1)) == (2000, 3, 1))
        TestKit.expectEqual(ProfileDays.weekday(d(1970, 1, 1)), 3, "a Thursday")
        TestKit.expectEqual(ProfileDays.weekday(d(2026, 12, 21)), 0, "a Monday")
        TestKit.expectEqual(ProfileDays.weekday(d(2026, 12, 20)), 6, "a Sunday")
        TestKit.expectEqual(ProfileDays.weekday(-1), 2, "before 1970 too")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
        TestKit.expectEqual(ProfileDays.today(Date(timeIntervalSince1970: 1_766_160_000), current: calendar), d(2025, 12, 20),
                            "the local day, not UTC's")
    }

    TestKit.test("profile: the day keys are Gregorian days whatever the user's calendar is") {
        let instant = Date(timeIntervalSince1970: 1_766_160_000)  // 2025-12-19 16:00 UTC
        for identifier in [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura, .hebrew, .republicOfChina] {
            var current = Calendar(identifier: identifier)
            current.timeZone = TimeZone(identifier: "Asia/Tokyo")!
            TestKit.expectEqual(ProfileDays.today(instant, current: current), d(2025, 12, 20), "\(identifier): Tokyo's day")
            let midnight = ProfileDays.localMidnight(d(2026, 2, 28), current: current)
            TestKit.expectEqual(midnight, Date(timeIntervalSince1970: TimeInterval(d(2026, 2, 28)) * 86400 - 9 * 3600),
                                "\(identifier): Tokyo's midnight of 2026-02-28")
            TestKit.expectEqual(ProfileDays.today(midnight, current: current), d(2026, 2, 28), "\(identifier): back to the day")
            TestKit.expectEqual(ProfileDays.calendar(current: current).identifier, .gregorian)
            TestKit.expectEqual(ProfileDays.calendar(current: current).timeZone, current.timeZone)
        }
        // No other calendar is read by the profile's code.
        for file in ["Sources/Core/ProfileLogic.swift", "Sources/Core/ProfileController.swift", "Sources/App/ProfileViews.swift",
                     "Sources/App/ProfilePage.swift"] {
            let source = readText(TestKit.repositoryRoot + "/mac/settings/" + file)
            TestKit.expect(!source.contains("Calendar.current") && !source.contains("calendar: .current"), file)
        }
    }

    TestKit.test("profile: the periods, January's last month and a custom pair in any order") {
        let f = ProfileFigures(stats: .object([:]), today: d(2026, 1, 15))
        TestKit.expect(f.period(.today) == (d(2026, 1, 15), d(2026, 1, 15)))
        TestKit.expect(f.period(.yesterday) == (d(2026, 1, 14), d(2026, 1, 14)))
        TestKit.expect(f.period(.last7) == (d(2026, 1, 9), d(2026, 1, 15)))
        TestKit.expect(f.period(.last30) == (d(2025, 12, 17), d(2026, 1, 15)))
        TestKit.expect(f.period(.month) == (d(2026, 1, 1), d(2026, 1, 15)))
        TestKit.expect(f.period(.lastMonth) == (d(2025, 12, 1), d(2025, 12, 31)))
        TestKit.expect(f.period(.custom, custom: (d(2026, 1, 10), d(2026, 1, 3))) == (d(2026, 1, 3), d(2026, 1, 10)))
        let march = ProfileFigures(stats: .object([:]), today: d(2024, 3, 31))
        TestKit.expect(march.period(.lastMonth) == (d(2024, 2, 1), d(2024, 2, 29)), "a leap February")
        TestKit.expectEqual(ProfileRange.allCases.map(\.rawValue), ["today", "yesterday", "7", "30", "month", "last_month", "custom"])
    }

    TestKit.test("profile: a long period is shown in groups of days") {
        TestKit.expectEqual(ProfileFigures.groups(1, 7, bars: 30).count, 7, "a bar a day")
        let year = ProfileFigures.groups(1, 365, bars: 30)
        TestKit.expect(year.count <= 30 && year.first?.from == 1 && year.last?.to == 365, "\(year.count)")
        TestKit.expect(zip(year, year.dropFirst()).allSatisfy { $0.to + 1 == $1.from }, "no gap, no overlap")
        TestKit.expectEqual(ProfileFigures.groups(5, 4, bars: 30), [])
        TestKit.expectEqual(ProfileFigures.groups(1, 3, bars: 0), [])
    }

    TestKit.test("profile: speed is read from the buckets (profile.js quantile)") {
        TestKit.expectEqual(ProfileFigures.quantile([0, 10, 0], bounds: [10, 100], 0.5), "55")
        TestKit.expectEqual(ProfileFigures.quantile([0, 10, 0], bounds: [10, 100], 0.95), "96", "95.5 rounds up")
        TestKit.expectEqual(ProfileFigures.quantile([10, 0, 0], bounds: [10, 100], 0.5), "5", "the first from 0")
        TestKit.expectEqual(ProfileFigures.quantile([5, 4, 1], bounds: [10, 100], 0.95), "100+", "past the last bound")
        TestKit.expectEqual(ProfileFigures.quantile([0, 0, 0], bounds: [10, 100], 0.5), nil, "no calls")
        TestKit.expectEqual(ProfileFigures.quantile([1, 1], bounds: [10, 100], 0.5), nil, "buckets that do not fit the bounds")
        TestKit.expectEqual(ProfileFigures.jsRound(2.5), 3)
        TestKit.expectEqual(ProfileFigures.jsRound(-2.5), -2, "Math.round")
    }

    TestKit.test("profile: totals and streaks (today without typing does not break the current one)") {
        let today = d(2026, 12, 19)
        var days: [String: JSONValue] = [:]
        for n in [today - 10, today - 9, today - 8, today - 3, today - 2, today - 1] { days[ProfileDays.text(n)] = typing(100) }
        days[ProfileDays.text(today - 9)] = typing(400)
        let f = ProfileFigures(stats: stats(days), today: today)
        let t = f.totals(today - 9, today)
        TestKit.expectEqual(t.typed, 400 + 100 + 300)
        TestKit.expectEqual(t.peak, 400)
        TestKit.expectEqual(t.longest, 3)
        TestKit.expectEqual(t.current, 3, "today is not over yet")
        days[ProfileDays.text(today)] = typing(5)
        TestKit.expectEqual(ProfileFigures(stats: stats(days), today: today).totals(today, today).current, 4)
        days[ProfileDays.text(today - 1)] = nil
        days[ProfileDays.text(today)] = nil
        TestKit.expectEqual(ProfileFigures(stats: stats(days), today: today).totals(today, today).current, 0)
        // Helped: the word and sentence scenes of every model.
        let helped = ProfileFigures(stats: stats([ProfileDays.text(today): .object(["models": .object([
            "builtin:a": .object(["word": .object(["use": .int(9), "helped": .int(2)]), "sentence": .object(["use": .int(3), "helped": .int(1)]),
                                  "next": .object(["shown": .int(5), "taken": .int(4)])]),
            "plugin:x": .object(["word": .object(["use": .int(1), "helped": .double(1.5)])]),
        ])])]), today: today)
        TestKit.expectEqual(helped.totals(today, today).helped, 4.5)
    }

    TestKit.test("profile: a damaged file reads as no counts, never as a crash") {
        let today = d(2026, 12, 19)
        for text in [#"{"days":[]}"#, #"{"days":{"2026-12-19":"x"}}"#, #"{"days":{"2026-12-19":{"typing":{"hans":{"full":{"han":"many"}}}}}}"#,
                     #"{"days":{"2026-12-19":{"models":{"a":{"word":{"use":null,"lat":["a",3]}},"b":[]}}}}"#, #"{"days":{"nope":{}}}"#,
                     #"{"latency_bounds_ms":"x","names":[1],"first_day":7}"#] {
            guard let json = try? JSONValue.parse(text) else { TestKit.fail(text); continue }
            let f = ProfileFigures(stats: json, today: today)
            TestKit.expectEqual(f.totals(today - 30, today).typed, 0, text)
            _ = f.heatmap(.daily)
            _ = f.providers()
            _ = f.insights(today - 30, today)
            TestKit.expectEqual(f.firstDay, nil, text)
        }
        let file = makeTemporaryDirectory("profile").appendingPathComponent(ProfileFile.name)
        writeFile("[1,2]", to: file)
        TestKit.expectEqual(ProfileFile.read(file.path), .object([:]), "not an object")
        writeFile("{", to: file)
        TestKit.expectEqual(ProfileFile.read(file.path), .object([:]))
        TestKit.expectEqual(ProfileFile.read(file.path + ".none"), .object([:]), "missing")
        writeFile(#"{"version":1,"days":{}}"#, to: file)
        TestKit.expectEqual(ProfileFile.read(file.path).value(at: ["version"]), .int(1))
    }

    TestKit.test("profile: the year: 53 weeks to today, Monday first, five levels, month labels") {
        let today = d(2026, 12, 19)  // a Saturday
        var days: [String: JSONValue] = [:]
        for (i, n) in [today, today - 1, today - 2, today - 3, today - 7].enumerated() { days[ProfileDays.text(n)] = typing((i + 1) * 10) }
        days[ProfileDays.text(today - 400)] = typing(9999)
        let f = ProfileFigures(stats: stats(days), today: today)
        let map = f.heatmap(.daily)
        TestKit.expectEqual(ProfileDays.weekday(map.start), 0, "starts on a Monday")
        TestKit.expectEqual(map.cells.last?.day, today)
        TestKit.expectEqual(map.cells.last?.row, 5, "Saturday's row")
        TestKit.expectEqual(map.cells.last?.column, ProfileHeatmap.columns - 1)
        TestKit.expectEqual(map.cells.count, 52 * 7 + 6)
        TestKit.expect(map.cells.allSatisfy { $0.day >= today - 400 + 1 }, "a year, not the day 400 days ago")
        let levels = Dictionary(uniqueKeysWithValues: map.cells.map { ($0.day, $0.level) })
        // Values 10..50: quartiles 20, 30, 40 (the values at 1/4, 1/2 and 3/4 of the sorted list).
        TestKit.expectEqual([today, today - 1, today - 2, today - 3, today - 7].map { levels[$0] ?? -1 }, [1, 1, 2, 3, 4])
        TestKit.expectEqual(levels[today - 4], 0, "no typing")
        let total = f.heatmap(.total)
        TestKit.expectEqual(total.cells.last?.value, 150, "a running total")
        let weekly = f.heatmap(.weekly)
        TestKit.expectEqual(weekly.cells.last?.value, 10 + 20 + 30 + 40, "the week of today: Monday to today")
        TestKit.expect(!map.months.isEmpty && map.months.allSatisfy { $0.column < 51 }, "no label at the right edge")
        TestKit.expectEqual(ProfileFigures(stats: .object([:]), today: today).heatmap(.daily).cells.map(\.level).max(), 0)
    }

    TestKit.test("profile: the models: which have counts, in which order, and their cards") {
        let today = d(2026, 12, 19)
        let day = JSONValue.object(["models": .object([
            "plugin:zz": .object(["word": .object(["use": .int(4), "top": .int(3), "helped": .int(1), "lat": .array([.int(0), .int(4), .int(0)])])]),
            "builtin:translator": .object(["translate": .object(["use": .int(2)])]),
            "builtin:sensevoice": .object(["voice": .object(["use": .int(1), "han": .int(30)])]),
            "builtin:zhiyi_feather": .object(["sentence": .object(["use": .int(5), "top": .int(4)]),
                                              "next": .object(["shown": .int(10), "taken": .int(3), "first": .int(2), "timeout": .int(1)])]),
            "plugin:quiet": .object(["word": .object(["use": .int(0), "lat": .array([])])]),
        ])])
        let f = ProfileFigures(stats: stats([ProfileDays.text(today): day],
                                            extra: ["names": .object(["plugin:zz": .string("My Ranker")])]), today: today)
        let providers = f.providers()
        TestKit.expectEqual(providers.map(\.key), ["plugin:zz", "builtin:zhiyi_feather", "builtin:translator", "builtin:sensevoice"],
                            "by their first scene (word, sentence, next, translate, voice), then by key; one without counts is left out")
        TestKit.expectEqual(providers[1].scenes, [.sentence, .next])
        TestKit.expectEqual(providers[0].plugin, true)
        TestKit.expectEqual(providers.map(\.main), [false, true, false, false], "the card above the group")
        let text = ProfileText(strings: strings("en-US"))
        TestKit.expectEqual(text.providerName("plugin:zz", names: f.names), "My Ranker")
        TestKit.expectEqual(text.providerName("plugin:other", names: f.names), "other")
        TestKit.expectEqual(text.providerName("builtin:zhiyi_feather", names: f.names), "zhiyi-feather")
        TestKit.expectEqual(text.providerName("builtin:sensevoice", names: [:]), "SenseVoice-Small")
        TestKit.expectEqual(text.providerName("builtin:qwen", names: [:]), "Qwen3-ASR-0.6B")
        TestKit.expectEqual(text.providerName("builtin:qwen3_asr_0.6b_int8", names: [:]), "Qwen3-ASR-0.6B", "every qwen voice id")
        TestKit.expectEqual(text.providerName("plugin:qwen_ranker", names: [:]), "qwen_ranker", "a plugin keeps its own name")
        TestKit.expectEqual(text.providerName("builtin:translator", names: [:]), strings("en-US")("profile.model_translator"))
        let line = text.cardLine(f, provider: "plugin:zz", scene: .word, from: today, to: today)
        TestKit.expect(line.contains("4") && line.contains("55") && !line.contains("{"), line)
        let next = text.cardLine(f, provider: "builtin:zhiyi_feather", scene: .next, from: today, to: today)
        TestKit.expect(next.contains("10") && next.contains(strings("en-US").format("profile.line_timeout", ["1"])), next)
        // A controller keeps a card's scene while that scene still has counts.
        let controller = ProfileController(source: nil, today: { today })
        controller.scenes["builtin:zhiyi_feather"] = .next
        TestKit.expectEqual(controller.scene(of: providers[1]), .next)
        controller.scenes["builtin:zhiyi_feather"] = .voice
        TestKit.expectEqual(controller.scene(of: providers[1]), .sentence, "gone: the first scene")
    }

    // The built-in word model under several names (profile.js mergeBuiltinVersions).
    func use(_ n: Int, lat: [Int]? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["use": .int(n), "top": .int(n - 1)]
        if let lat { o["lat"] = .array(lat.map(JSONValue.int)) }
        return .object(o)
    }
    func models(_ m: [String: [String: JSONValue]]) -> JSONValue { .object(["models": .object(m.mapValues(JSONValue.object))]) }
    let old = "builtin:zhiyi_feather_1212", new = "builtin:zhiyi_feather_1222"

    TestKit.test("profile: the versions of the built-in word model are added up day by day under the newest name") {
        let today = d(2026, 12, 19)
        let file = stats([
            ProfileDays.text(today - 2): models([old: ["word": use(10, lat: [1, 2, 3]), "next": .object(["shown": .int(8), "taken": .int(2)])]]),
            // The day of the update has both names.
            ProfileDays.text(today - 1): models([old: ["word": use(4, lat: [1, 1, 2]), "sentence": use(3)],
                                                 new: ["word": use(6, lat: [5, 0, 1]), "next": .object(["shown": .int(5), "taken": .int(1)])]]),
            ProfileDays.text(today): models([new: ["word": use(7, lat: [0, 7, 0])]]),
        ])
        let f = ProfileFigures(stats: file, today: today)
        TestKit.expectEqual(f.providers(), [ProfileProvider(key: new, plugin: false, main: true, scenes: [.word, .sentence, .next])], "one card")
        for n in (today - 2)...today { TestKit.expectEqual(f.days[n].map { Array($0.models.keys) }, [new], ProfileDays.text(n)) }
        func word(_ n: Int, _ field: String = "use") -> Double { f.modelSum(n, n, provider: new, scene: .word, field: field) }
        TestKit.expectEqual([word(today - 2), word(today - 1), word(today)], [10, 10, 7], "each day keeps its own counts")
        TestKit.expectEqual(word(today - 1, "top"), 3 + 5)
        TestKit.expectEqual(f.modelSum(today - 1, today - 1, provider: new, scene: .sentence, field: "use"), 3, "a scene only the older one has")
        TestKit.expectEqual(f.latencies(today - 1, today - 1, provider: new, scene: .word), [6, 1, 3])
        TestKit.expectEqual(f.latencies(today - 2, today, provider: new, scene: .word), [7, 10, 6])
        // The insights and the totals count all versions.
        let i = f.insights(today - 2, today)
        TestKit.expect((i.nextTaken, i.nextShown, i.sentenceTop, i.sentenceUse) == (3, 13, 2, 3), "\(i)")
    }

    TestKit.test("profile: latency lists of different lengths are added as profile.js adds them") {
        let today = d(2026, 12, 19)
        @MainActor func merged(_ a: [Int]?, _ b: [Int]?) -> [Double] {
            ProfileFigures(stats: stats([ProfileDays.text(today): models([old: ["word": use(1, lat: a)], new: ["word": use(1, lat: b)]])]), today: today)
                .latencies(today, today, provider: new, scene: .word)
        }
        TestKit.expectEqual(merged([1, 2], [10, 20, 30]), [11, 22, 30])
        TestKit.expectEqual(merged([1, 2, 3], [10, 20]), [11, 22], "the added list's length")
        TestKit.expectEqual(merged(nil, [10, 20]), [10, 20])
        TestKit.expectEqual(merged([1, 2, 3], nil), [1, 2, 3])
        TestKit.expectEqual(merged([1, 2, 3], []), [], "an empty list is a list")
    }

    TestKit.test("profile: the newest version is the one that came last, not the last by name") {
        let today = d(2026, 12, 19)
        @MainActor func key(_ days: [[String]]) -> [String] {
            var file: [String: JSONValue] = [:]
            for (n, names) in days.enumerated() {
                file[ProfileDays.text(today - days.count + 1 + n)] = models(Dictionary(uniqueKeysWithValues: names.map { ($0, ["word": use(5)]) }))
            }
            let f = ProfileFigures(stats: stats(file), today: today)
            TestKit.expectEqual(f.modelSum(today - 9, today, provider: nil, scene: .word, field: "use"), Double(5 * days.joined().count), "nothing lost")
            return f.providers().map(\.key)
        }
        TestKit.expectEqual(key([[old], [new]]), [new])
        TestKit.expectEqual(key([[new], [old]]), [old], "back to an older version")
        TestKit.expectEqual(key([[new], [new, old]]), [old], "both on the day of going back")
        TestKit.expectEqual(key([[old, new]]), [new], "both on the first day")
        TestKit.expectEqual(key([["builtin:zhiyi_z"], ["builtin:zhiyi_a"], ["builtin:zhiyi_a"]]), ["builtin:zhiyi_a"])
    }

    TestKit.test("profile: translation, voice and plugins are not added to the word model") {
        let today = d(2026, 12, 19)
        let voiceCounts = JSONValue.object(["use": .int(1), "han": .int(9)])
        let file = stats([
            ProfileDays.text(today - 1): models([old: ["word": use(5)], "plugin:b": ["word": use(3)], "builtin:translator": ["translate": use(2)]]),
            ProfileDays.text(today): models([new: ["sentence": use(6)], "plugin:a": ["next": .object(["shown": .int(2)])], "plugin:b": ["word": use(4)],
                                             "builtin:sensevoice": ["voice": voiceCounts], "builtin:qwen3_asr": ["voice": voiceCounts]]),
        ])
        let f = ProfileFigures(stats: file, today: today)
        // By their first scene, then by key.
        TestKit.expectEqual(f.providers().map(\.key), [new, "plugin:b", "plugin:a", "builtin:translator", "builtin:qwen3_asr", "builtin:sensevoice"])
        TestKit.expectEqual(f.providers().filter(\.main).map(\.key), [new])
        TestKit.expectEqual(f.modelSum(today - 1, today, provider: new, scene: .word, field: "use"), 5)
        TestKit.expectEqual(f.modelSum(today - 1, today, provider: "plugin:b", scene: .word, field: "use"), 7)
        TestKit.expectEqual(f.modelSum(today - 1, today, provider: "builtin:translator", scene: .translate, field: "use"), 2)
        // Without a word model there is no card above the group.
        let others = ProfileFigures(stats: stats([ProfileDays.text(today): models(["builtin:translator": ["translate": use(2)], "plugin:b": ["word": use(3)]])]), today: today)
        TestKit.expectEqual(others.providers().map(\.main), [false, false])
    }

    TestKit.test("profile: the versions are added in memory only: the file is as it was") {
        let folder = makeTemporaryDirectory("profile-merge")
        let today = d(2026, 12, 19)
        let file = folder.appendingPathComponent(ProfileFile.name)
        let json = stats([ProfileDays.text(today): models([old: ["word": use(5)], new: ["word": use(6)]])])
        writeFile(json.serialized(), to: file)
        let controller = ProfileController(source: { try await ProfileFile.load(from: FixedPhraseFolder(folder: folder)) }, today: { today })
        await controller.load()
        TestKit.expectEqual(controller.figures.providers().map(\.key), [new])
        TestKit.expectEqual(controller.snapshot.stats, json)
        TestKit.expectEqual(readText(file.path), json.serialized())
    }

    TestKit.test("profile: the other models are folded at first, stay as left, and a search result unfolds them") {
        let controller = ProfileController.sample(today: { d(2026, 12, 19) })
        TestKit.expect(!controller.othersShown, "folded at first")
        await controller.load()
        TestKit.expect(!controller.othersShown)
        for anchor in ["profile-totals", "profile-activity", "profile-models", "profile-insights", ""] { controller.reveal(anchor) }
        TestKit.expect(!controller.othersShown, "a row above or below leaves it folded")
        // The search: "voice" and "translation" of the Profile page are in the group.
        let index = SearchIndex(shown: strings("en-US"), chinese: strings("zh-CN"), traditional: strings("zh-TW"),
                                english: strings("en-US"), pinyin: .empty)
        for (query, key) in [("Other models", "profile.others"), ("voice", "profile.scene_voice"), ("translation", "profile.scene_translate")] {
            TestKit.expect(index.query(query).contains { $0.id == "profile/" + ProfileController.othersAnchor }, query + " " + key)
        }
        controller.reveal(ProfileController.othersAnchor)
        TestKit.expect(controller.othersShown)
        await controller.load()
        TestKit.expect(controller.othersShown, "kept while the window is open: opening the page again reads the file only")
        controller.othersShown = false
        controller.reveal("profile-models")
        TestKit.expect(!controller.othersShown)
        let row = SettingsSearch.rows.first { $0.anchor == ProfileController.othersAnchor }
        TestKit.expectEqual(row?.options, ["profile.scene_translate", "profile.scene_voice"])
        TestKit.expectEqual(SettingsSearch.rows.first { $0.anchor == "profile-models" }?.options,
                            ["profile.scene_word", "profile.scene_sentence", "profile.scene_next", "profile.bars_helped"])
        // The page's wiring: the system's disclosure group on that state, opened by the search.
        let folder = TestKit.repositoryRoot + "/mac/settings/Sources/App/"
        TestKit.expect(readText(folder + "ProfileViews.swift").contains("DisclosureGroup(isExpanded: $profile.othersShown)"))
        let page = readText(folder + "ProfilePage.swift")
        TestKit.expect(page.contains("onChange(of: router.target, initial: true)") && page.contains("profile.reveal(target.anchor)"))
    }

    TestKit.test("profile: insights (next words and translations are not a method)") {
        let today = d(2026, 12, 19)
        let day = JSONValue.object(["typing": .object([
            "hans": .object(["full": .object(["han": .int(60)]), "next": .object(["han": .int(500)]), "voice": .object(["han": .int(20)])]),
            "hant": .object(["table:cangjie5": .object(["han": .int(70)])]),
            "en": .object(["english": .object(["latin": .int(50)])]),
        ])])
        let f = ProfileFigures(stats: stats([ProfileDays.text(today): day, ProfileDays.text(today - 1): typing(5)]), today: today)
        let i = f.insights(today - 1, today)
        TestKit.expectEqual(i.topMethod?.method, "table:cangjie5", "70 against full pinyin's 65; next words (500) do not count")
        TestKit.expectEqual(i.topMethod?.share.whole, 60 + 5 + 20 + 70 + 50)
        let tie = ProfileFigures(stats: stats([ProfileDays.text(today): day, ProfileDays.text(today - 1): typing(10)]), today: today)
        TestKit.expectEqual(tie.insights(today - 1, today).topMethod?.method, "full", "a tie: the first by key")
        TestKit.expectEqual(i.languages.map(\.language), ["hans", "hant", "en"])
        TestKit.expectEqual(i.voice, 20)
        TestKit.expectEqual(i.busiest?.day, today)
        let text = ProfileText(strings: strings("zh-CN"))
        TestKit.expectEqual(text.methodName("table:cangjie5"), strings("zh-CN")("profile.m_table") + " cangjie5")
        TestKit.expectEqual(text.methodName("unknown"), "unknown")
        let rows = text.insights(i)
        TestKit.expectEqual(rows.count, 6)
        TestKit.expect(rows.allSatisfy { !$0.0.contains("profile.") && !$0.1.contains("{") }, "\(rows)")
        let empty = text.insights(ProfileFigures(stats: .object([:]), today: today).insights(today - 6, today))
        TestKit.expectEqual(empty.map(\.1), ["—", "—", "—", "—", "—", "—"])
        TestKit.expectEqual(ProfileText.pct(1, 3), "33.3%")
        TestKit.expectEqual(ProfileText.pct(1, 2), "50%")
        TestKit.expectEqual(ProfileText.pct(1, 0), "—")
    }

    TestKit.test("profile: the head: initials, a colour, the day of use") {
        TestKit.expectEqual(ProfileFigures.initials("Zhiyi Test"), "ZT")
        TestKit.expectEqual(ProfileFigures.initials("zhiyi"), "Z")
        TestKit.expectEqual(ProfileFigures.initials("知意"), "知")
        TestKit.expectEqual(ProfileFigures.initials("  "), "")
        TestKit.expect((0..<5).contains(ProfileFigures.avatarIndex("Zhiyi Test")))
        TestKit.expectEqual(ProfileFigures.avatarIndex("Zhiyi Test"), ProfileFigures.avatarIndex("Zhiyi Test"))
        let name = ProfileFile.accountName()
        TestKit.expect(!name.isEmpty && name == name.trimmingCharacters(in: .whitespaces))
    }

    TestKit.test("profile: the controller reads the data folder's file once; a move under way says busy") {
        let folder = makeTemporaryDirectory("profile-folder")
        let today = d(2026, 12, 19)
        writeFile(stats([ProfileDays.text(today): typing(42)]).serialized(), to: folder.appendingPathComponent(ProfileFile.name))
        let controller = ProfileController(source: { try await ProfileFile.load(from: FixedPhraseFolder(folder: folder)) }, today: { today })
        TestKit.expectEqual(controller.state, .notLoaded)
        await controller.load()
        TestKit.expectEqual(controller.state, .ready)
        TestKit.expectEqual(controller.figures.totals(today, today).typed, 42)
        TestKit.expectEqual(controller.dayOfUse, today - d(2026, 1, 1) + 1)
        TestKit.expectEqual(controller.range, .last30, "30 days by default")
        controller.choose(from: today, to: today - 3)
        TestKit.expectEqual(controller.range, .custom)
        TestKit.expect(controller.period == (today - 3, today))
        let moving = ProfileController(source: { throw PhraseError.moving }, today: { today })
        await moving.load()
        TestKit.expectEqual(moving.state, .failed(.errno(EBUSY)))
        let none = ProfileController(source: nil)
        await none.load()
        TestKit.expectEqual(none.state, .ready)
        TestKit.expectEqual(none.snapshot, .empty)
    }

    TestKit.test("profile: the made-up year is the same every time, has no plugin, and is never the user's") {
        let today = d(2026, 12, 19)
        let a = ProfileSample.stats(today: today), b = ProfileSample.stats(today: today)
        TestKit.expectEqual(a, b)
        let f = ProfileFigures(stats: a, today: today)
        TestKit.expectEqual(f.firstDay, today - 299)
        let kept = f.days.keys
        TestKit.expect(kept.min()! >= today - 299 && kept.max()! <= today)
        TestKit.expect(kept.count > 150 && kept.count < 300, "days off: \(kept.count)")
        TestKit.expect(!f.providers().contains { $0.plugin })
        // The built-in word model is updated 20 days ago: two names in the file, one card.
        func names(_ n: Int) -> [String] {
            (a.value(at: ["days", ProfileDays.text(n), "models"])?.objectValue ?? [:]).keys.filter { $0.contains("feather") }
        }
        for n in (today - 299)...today where f.days[n] != nil {
            TestKit.expectEqual(names(n), [n < today - 20 ? "builtin:zhiyi_feather_1212" : "builtin:zhiyi_feather_1222"], ProfileDays.text(n))
        }
        TestKit.expectEqual(f.providers().filter(\.main).map(\.key), ["builtin:zhiyi_feather_1222"])
        TestKit.expect(f.providers().contains { $0.key == "builtin:translator" })
        let sample = ProfileController.sample(today: { today })
        await sample.load()
        TestKit.expectEqual(sample.snapshot.name, ProfileSample.name)
        TestKit.expect(sample.figures.totals(today - 29, today).typed > 0)
    }

    TestKit.test("profile: every text the page uses is there, in the three languages") {
        var keys = ProfileRange.allCases.map(\.titleKey) + ProfileScene.allCases.map(\.titleKey) + ProfileHeatView.allCases.map(\.titleKey)
        keys += Array(ProfileText.methodKeys.values) + ["profile.m_table", "profile.model_translator", "nav.profile", "profile.others", "profile.no_plugins", "profile.browse"]
        keys += ["privacy.card_profile", "privacy.profile_what", "privacy.clear_profile", "privacy.clear_profile_confirm", "privacy.profile_cleared"]
        for language in ["zh-CN", "en-US", "zh-TW"] {
            let table = strings(language)
            for key in keys { TestKit.expect(table.resolution(of: key).layer != nil, "\(key) in \(language)") }
        }
        // The page sits before Privacy, as #78 has it.
        let order = PageRegistry.sidebar.map(\.page)
        TestKit.expectEqual(order.firstIndex(of: .profile).map { $0 + 1 }, order.firstIndex(of: .privacy))
        TestKit.expectEqual(ConfigSchema.spec(for: ConfigKey("profile.enabled"))?.defaultValue, .bool(true))
    }

    TestKit.test("profile: Clear statistics goes to the input method and nowhere else") {
        let fake = FakeBackend(config: ConfigSchema.defaultDocument())
        let model = ConfigModel(backend: fake, scheduler: ManualScheduler())
        await model.load()
        TestKit.expect(await model.perform(.clearProfileStats))
        TestKit.expectEqual(await fake.performedActions, [.clearProfileStats])
        // The page's wiring: a destructive confirmation, then the action.
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/PrivacyPage.swift")
        TestKit.expect(page.contains("privacy.clear_profile_confirm") && page.contains("role: .destructive"))
        TestKit.expect(page.contains("model.perform(.clearProfileStats)"))
        TestKit.expect(page.contains(#"model.boolBinding("profile.enabled")"#))
    }
}
