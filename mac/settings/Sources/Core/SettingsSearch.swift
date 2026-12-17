// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Settings search (settings/web/search.js of the Windows program): every page and every row of a
// page is an entry. A word matches, whatever the interface language, a case-insensitive substring
// of the Chinese or English text of the title, the options, the keywords, the description or the
// config key, or the pinyin of the Chinese title, in full or by initials ("fuzhuma", "fzm" ->
// 辅助码). Several words must each match. Up to 12 results, ranked title > pinyin > keywords >
// options > description > key. The line under a result shows what matched, in the interface's
// language only.
//
// A row's `anchor` is on its view (App/SearchViews.swift, .searchAnchor); Tests/SearchTests.swift
// checks that every anchor is, and that every key has a text in both languages.

import Foundation

struct SearchEntry: Sendable {
    var page: SettingsPage
    /// The row on the page; empty for the page itself.
    var anchor: String
    var title: String
    var desc: String? = nil
    /// Keys of the row's choices and buttons.
    var options: [String] = []
    var path: String? = nil
    /// Words of our own, Chinese and English, with spaces between them. The one that matched is shown.
    var keywords = ""

    var isPage: Bool { anchor.isEmpty }
}

enum SettingsSearch {
    static let mostResults = 12

    /// Rows that are only there in some settings, and the row that brings each.
    static let standIn = ["aux-scheme": "aux-code"]

    private static func row(_ page: SettingsPage, _ anchor: String, _ title: String, desc: String? = nil,
                            options: [String] = [], path: String? = nil, _ keywords: String = "") -> SearchEntry {
        SearchEntry(page: page, anchor: anchor, title: title, desc: desc, options: options, path: path, keywords: keywords)
    }

    private static let schemeButtons = ["scheme.import", "scheme.manage"]

    /// The rows of the pages (upstream's lists, for the rows the macOS pages have).
    static let rows: [SearchEntry] = [
        row(.general, "input-style", "general.chinese_input", desc: "general.input_style_hint",
            options: ["general.full_pinyin", "general.wubi", "general.shuangpin"],
            path: "engine.input_style", "拼音 简拼 输入方式 pinyin input method"),
        row(.general, "shuangpin-scheme", "general.shuangpin_scheme",
            options: ["general.shuangpin_microsoft", "general.shuangpin_xiaohe", "general.shuangpin_ziranma",
                      "general.shuangpin_sogou", "general.shuangpin_abc", "general.shuangpin_shoudao"] + schemeButtons,
            path: "engine.shuangpin_scheme", "方案 导入 管理 键盘 键位 键位图 double pinyin scheme layout keyboard key map"),
        row(.general, "aux-code", "general.aux_code", desc: "general.aux_code_hint", path: "advanced.aux_code",
            "形码 选字 aux code shape code auxiliary code"),
        row(.general, "aux-scheme", "advanced.aux_code_scheme",
            options: ["advanced.aux_code_scheme_components", "advanced.aux_code_scheme_wubi",
                      "advanced.aux_code_scheme_strokes", "advanced.aux_code_scheme_user"] + schemeButtons,
            path: "advanced.aux_code_scheme", "辅助码方案 部件 笔画 五笔 aux scheme auxiliary code"),
        row(.general, "english-input", "general.english_input", desc: "general.english_input_hint",
            options: ["general.english_words", "general.english_letters"], path: "english.word_mode", "英文模式 english mode"),
        row(.general, "english-correction", "general.english_correction", desc: "general.english_correction_hint",
            path: "english.correction", "拼写 纠错 spelling spell check"),
        row(.general, "auto-space", "general.auto_space", desc: "general.auto_space_hint", path: "engine.auto_space",
            "空格 space"),
        row(.general, "english-mixed", "general.english_mixed", desc: "general.english_mixed_hint",
            path: "english.mixed_in_sentence", "中英混输 混合 mixed english chinese"),
        row(.general, "emoji", "general.emoji_candidates", desc: "general.emoji_hint", path: "engine.emoji_candidates",
            "表情 符号 emoji symbol"),
        row(.general, "slash", "general.slash_symbols", desc: "general.slash_symbols_hint", path: "engine.slash_symbols",
            "斜杠 符号 表情 菜单 slash symbol emoji menu"),
        row(.general, "laya", "general.laya_enable", desc: "general.laya_hint", path: "laya.enable",
            "上文 推荐 模型 组句 整句 智能 model context ai"),
        row(.general, "exact-pinyin", "general.exact_pinyin", desc: "general.exact_pinyin_hint",
            path: "laya.exact_pinyin_first", "首位 拼音 exact"),
        row(.general, "next-words", "general.next_words", desc: "general.next_words_hint", path: "laya.next_words",
            "联想 续写 预测 next word prediction"),
        row(.general, "settings-theme", "general.settings_theme", desc: "general.settings_theme_hint",
            options: ["general.follow_system", "general.light", "general.dark"], path: "ui.settings_theme",
            "主题 外观 深色 浅色 暗色 夜间 theme dark light appearance"),
        row(.general, "language", "general.language", options: ["general.follow_system"], path: "ui.language",
            "语言 界面 English 中文 language interface"),
        row(.general, "data-location", "general.data_location", desc: "general.data_hint",
            options: ["general.data_change", "general.data_default"], "数据位置 文件夹 目录 移动数据 data folder location"),

        row(.skin, "skin-list", "skin.card", desc: "skin.card_hint",
            options: ["skin.builtin_light", "skin.builtin_dark", "skin.use", "skin.use_light", "skin.use_dark",
                      "skin.import", "skin.rename", "skin.delete", "skin.refresh", "skin.open_folder"],
            "皮肤 外观 主题 配色 候选框颜色 skin theme color"),
        row(.skin, "skin-follow", "skin.follow", desc: "skin.follow_hint",
            "浅色 深色 暗色 夜间 跟随系统 外观 自动切换 候选框颜色 dark light mode appearance follow system"),
        row(.skin, "font-size", "general.font_size", options: ["general.small", "general.medium", "general.large"],
            path: "style.font_point", "字号 字体大小 文字大小 font size"),
        row(.skin, "layout", "general.layout", desc: "general.layout_hint",
            options: ["general.vertical", "general.horizontal"], path: "style.layout",
            "竖排 横排 排列 方向 layout vertical horizontal"),
        row(.skin, "pinyin-in-box", "skin.pinyin_in_box", desc: "skin.pinyin_in_box_hint", path: "style.pinyin_in_candidates",
            "拼音 输入码 编码 候选框 显示拼音 上方 预编辑 pinyin preedit composition input code"),
        row(.skin, "expand-on-down", "skin.expand_on_down", desc: "skin.expand_on_down_hint", path: "style.expand_on_down",
            "展开 更多候选 下箭头 方向键 候选面板 多行 翻页 微信 expand more candidates down arrow panel grid"),
        row(.skin, "page-size", "mac.general.page_size", path: "engine.page_size", "候选个数 每页 数量 candidates per page"),

        row(.fuzzy, "fuzzy-enable", "fuzzy.enable", desc: "fuzzy.hint", path: "engine.fuzzy_pinyin",
            "模糊 前后鼻音 平翘舌 fuzzy"),
        row(.fuzzy, "fuzzy-region", "fuzzy.region",
            options: ["fuzzy.region_custom", "fuzzy.region_southwest", "fuzzy.region_huguang", "fuzzy.region_east",
                      "fuzzy.region_mintai", "fuzzy.region_guangdong", "fuzzy.save_preset", "fuzzy.delete_preset"],
            path: "engine.fuzzy_groups", "川渝 两湖 江浙沪 闽台 广东 地区 口音 保存 方案 region preset save"),
        row(.fuzzy, "fuzzy-initials", "fuzzy.initials", path: "engine.fuzzy_groups",
            "z=zh c=ch s=sh n=l l=r f=h 平舌 翘舌"),
        row(.fuzzy, "fuzzy-finals", "fuzzy.finals", path: "engine.fuzzy_groups",
            "an=ang en=eng in=ing wang=huang 前鼻音 后鼻音"),

        row(.keys, "switch-ascii", "keys.switch", desc: "keys.switch_hint", path: "shortcuts.ascii_toggle",
            "中英切换 切换键 快捷键 shift control hotkey shortcut ascii_composer.switch_key"),
        row(.keys, "switch-style", "keys.style", desc: "keys.style_hint", path: "shortcuts.english_style",
            "输入方式 切换 快捷键 hotkey"),
        row(.keys, "switch-punct", "keys.punct", path: "shortcuts.punct_toggle", "标点 中英文标点 快捷键 punctuation hotkey"),
        row(.keys, "switch-shape", "keys.shape", path: "shortcuts.shape_toggle", "全角 半角 快捷键 full width hotkey"),
        row(.keys, "keys-restore", "keys.restore", desc: "keys.capture_hint", "恢复默认 重置 快捷键 reset default"),
        row(.keys, "page-up", "keys.page_up", desc: "keys.page_hint",
            options: ["keys.page_minus", "keys.page_comma", "keys.page_left_bracket", "keys.page_none"],
            path: "shortcuts.page_up", "翻页 上翻 page up"),
        row(.keys, "page-down", "keys.page_down",
            options: ["keys.page_equal", "keys.page_period", "keys.page_right_bracket", "keys.page_none"],
            path: "shortcuts.page_down", "翻页 下翻 page down"),

        row(.dictionary, "learning", "dictionary.learning", desc: "dictionary.learning_hint",
            path: "engine.candidate_learning", "自学习 调频 记忆 词频 learning"),
        row(.dictionary, "clear-learning", "dictionary.clear", "清除 删除 学习记录 重置 clear learning data"),
        row(.dictionary, "backup", "backup.card", desc: "backup.hint", options: ["backup.export", "backup.import"],
            "备份 导出 导入 迁移 换电脑 重装 backup restore export import"),

        row(.wordlists, "wordlists-list", "wordlists.card", desc: "wordlists.hint",
            options: ["wordlists.import", "wordlists.view", "wordlists.remove", "wordlists.format_scel",
                      "wordlists.format_rime", "wordlists.format_pinyin_text", "wordlists.format_english_text"],
            "导入词库 细胞词库 词表 词库 scel rime dict.yaml import dictionary word lists"),
        row(.wordlists, "my-words", "wordlists.mine", options: ["wordlists.add_words", "wordlists.edit", "words.export", "words.import"],
            "我的词表 自造词 添加词语 用户词库 个人词库 导出 导入 备份 my words user dictionary personal export import backup"),

        row(.phrases, "phrases-enable", "phrases.enable", path: "phrases.enable",
            "快捷短语 自定义短语 phrase quick phrases custom phrases"),
        row(.phrases, "phrases-builtin", "phrases.builtin_date", options: ["phrases.builtin_time", "phrases.builtin_week"],
            path: "phrases.builtin_date", "rq sj xq 日期 时间 星期 date time week"),
        row(.phrases, "phrases-list", "phrases.list_label",
            options: ["phrases.add", "phrases.import", "phrases.export", "phrases.clear", "phrases.edit"],
            "短语 列表 快捷短语 phrases.ini 搜狗 sogou quick phrases"),

        // Windows 1.8.2 (voice.js): the voice key and the built-in models moved here.
        row(.voice, "voice-enable", "voice.enable", desc: "voice.enable_desc", path: "voice.enable",
            "语音输入 开关 打开 关闭 麦克风 voice input on off microphone"),
        row(.voice, "voice-key", "voice.key", desc: "voice.usage", options: ["keys.voice_tap", "keys.voice_hold"],
            path: "voice.key_mode", "语音键 语音 快捷键 按键 说话 按住说话 voice key hotkey shortcut shortcuts.voice_input"),
        row(.voice, "voice-models", "voice.card_builtin", desc: "voice.card_builtin_hint",
            options: ["models.row_sensevoice", "models.row_qwen", "learning.download", "voice.use_this"],
            "语音模型 下载 识别 SenseVoice Qwen ASR voice model download"),
        row(.voice, "voice-offline", "offline.link", options: ["offline.import"], "离线包 离线 导入 语音 offline package import"),
        row(.voice, "voice-language", "voice.language", desc: "voice.language_hint",
            options: ["voice.lang_auto", "voice.lang_zh", "voice.lang_en", "voice.lang_yue"], path: "voice.language",
            "语音 粤语 普通话 英语 cantonese language"),
        row(.voice, "voice-itn", "voice.itn", desc: "voice.itn_hint", path: "voice.itn", "语音 数字 阿拉伯数字 日期 numbers"),
        row(.voice, "microphone", "mac.voice.microphone", options: ["mac.voice.microphone_open"], "麦克风 权限 microphone permission"),

        row(.learning, "chinese-target", "learning.chinese", desc: "learning.hint", path: "learning.chinese_target",
            "学习模式 翻译 外语 释义 预览 translation learning mode preview"),
        row(.learning, "english-target", "learning.english", path: "learning.english_target",
            "学习模式 翻译 释义 translation"),
        row(.learning, "digits-translation", "learning.digits_translation", desc: "learning.keys_hint",
            path: "learning.digits_type_translation", "数字键 翻译 上屏 control"),
        row(.learning, "translator-switch", "learning.translator_switch", desc: "learning.translator_switch_desc",
            path: "learning.translator", "翻译 翻译模型 开关 打开 关闭 释义 translator translation on off"),
        row(.learning, "translator-builtin", "learning.card_translator_builtin", desc: "learning.card_translator_builtin_hint",
            options: ["learning.download", "learning.check", "learning.remove"], "翻译模型 离线翻译 下载 卸载 V5 translator download"),
        row(.learning, "translator-device", "learning.translator_device", desc: "learning.translator_hint",
            path: "learning.translator_device", "显卡 GPU CPU 设备 翻译 device"),
        row(.learning, "translator-offline", "offline.link", options: ["offline.import"],
            "离线包 离线 导入 下载 魔搭 翻译模型 offline package import modelscope"),
        row(.learning, "packs", "learning.card_packs",
            options: ["learning.tab_chinese", "learning.tab_english", "learning.check_all", "learning.download",
                      "offline.link", "offline.import"],
            "语言包 下载 词典 离线 更新 卸载 glossary language pack download offline update remove"),

        row(.models, "models-privacy", "models.card", desc: "models.privacy", "插件 隐私 自定义模型 plugin privacy"),
        row(.models, "model-rank", "models.rank", desc: "models.rank_hint", options: ["models.builtin"],
            path: "plugins.rank", "选词 模型 插件 rank model"),
        row(.models, "model-compose", "models.compose", desc: "models.compose_hint", path: "plugins.compose",
            "组句 整句 长句 compose sentence"),
        row(.models, "model-next", "models.next", desc: "models.next_hint", path: "plugins.next", "联想 续写 next word"),
        row(.models, "model-context", "models.context", desc: "models.context_hint", path: "context.rank",
            "上文 字数 长度 context length"),
        row(.models, "model-translate", "models.translate", desc: "models.translate_choice_hint",
            options: ["models.row_translator"], path: "plugins.translate", "翻译 翻译模型 插件 translator V5 plugin"),
        row(.models, "model-voice", "models.voice", desc: "models.voice_choice_hint",
            options: ["models.row_sensevoice", "models.row_qwen"], path: "plugins.voice",
            "语音识别 语音模型 插件 voice speech recognition plugin voice.model"),
        row(.models, "installed-models", "models.card_installed", desc: "models.installed_hint",
            options: ["models.import", "models.delete", "plugins.reload", "plugins.open_folder", "plugins.open_data_folder"],
            "插件 导入 已安装 删除 plugin install"),

        row(.advanced, "u-mode", "advanced.u_mode", desc: "advanced.u_mode_hint", path: "advanced.u_mode",
            "U模式 笔画 拆字 生僻字 不认识的字 stroke"),
        row(.advanced, "v-mode", "advanced.v_mode", desc: "advanced.v_mode_hint", path: "advanced.v_mode",
            "V模式 数字 日期 计算器 大写金额 calculator"),
        row(.advanced, "aux-key", "advanced.aux_code_key",
            options: ["advanced.aux_code_key_backtick", "advanced.aux_code_key_slash"], path: "advanced.aux_code_key",
            "辅助码 引导键 反引号 斜杠 aux key auxiliary code"),
        row(.advanced, "aux-match", "advanced.aux_code_match",
            options: ["advanced.aux_code_match_last", "advanced.aux_code_match_any"], path: "advanced.aux_code_match",
            "辅助码 aux match auxiliary code"),
        row(.advanced, "aux-show", "advanced.aux_code_show", path: "advanced.aux_code_show",
            "辅助码 显示编码 aux show auxiliary code"),
        row(.advanced, "aux-user", "advanced.aux_code_user", options: ["advanced.aux_code_user_open"],
            "辅助码 我的码表 码表 aux_user.tsv auxiliary code"),
        row(.advanced, "punctuation", "punct.card", desc: "punct.hint", options: ["punct.open", "punct.reset_all"],
            path: "punctuation.keys", "标点 符号 全角 半角 自定义标点 punctuation"),
        row(.advanced, "auto-pair", "punct.auto_pair", desc: "punct.auto_pair_hint", path: "punctuation.auto_pair",
            "成对 括号 引号 书名号 自动补全 配对 光标 pair bracket quote"),

        row(.privacy, "experience", "privacy.experience", desc: "privacy.what", path: "privacy.experience_program",
            "体验改进 统计 隐私 telemetry"),
        row(.privacy, "collect-input", "privacy.collect_input", desc: "privacy.input_what", path: "privacy.collect_input",
            "收集 输入 记录 隐私"),
        row(.privacy, "records", "privacy.card_records", desc: "privacy.local",
            options: ["privacy.open_logs", "privacy.delete_logs", "privacy.doc_link"], "日志 记录 删除 log"),

        row(.update, "update-notify", "update.notify", desc: "update.notify_hint", path: "update.notify",
            "自动更新 检查更新 提醒 update"),
        row(.update, "update-check", "update.check", options: ["update.install", "update.view_release"],
            "新版本 升级 下载 安装 upgrade version"),

        row(.about, "about-version", "about.version", options: ["about.tagline"], "版本 关于 许可 GPL license version"),
        row(.about, "about-links", "about.card_links", options: ["about.project", "about.based_on", "about.glossary"],
            "GitHub 项目主页 CxxIME 链接 homepage"),
        row(.about, "diagnostics", "mac.diag.card", "诊断 排查 问题 日志 diagnostics troubleshooting"),
    ]

    /// Every page and then its rows, in the sidebar's order (the order of results of one score).
    static let entries: [SearchEntry] = PageRegistry.sidebar.flatMap { info in
        [SearchEntry(page: info.page, anchor: "", title: info.titleKey)] + rows.filter { $0.page == info.page }
    }
}

extension SwitchSlot {
    /// The switch's row: on the Keys page, the voice key's on the Voice input page (keys.js, voice.js).
    var searchAnchor: String {
        switch self {
        case .chineseEnglish: return "switch-ascii"
        case .inputStyle: return "switch-style"
        case .punctuation: return "switch-punct"
        case .width: return "switch-shape"
        case .voice: return "voice-key"
        }
    }
}

// MARK: - Pinyin

/// The toneless readings of characters (several for some), from data/uv_chars.tsv.
struct PinyinTable: Sendable {
    var readings: [Character: [String]] = [:]

    static let empty = PinyinTable()

    /// The lines of `data` for the characters of `wanted`: character, strokes, readings, toneless
    /// readings ("zhong,chong"), ...; "#" lines are comments.
    static func parse(_ data: Data, wanted: Set<Character>) -> PinyinTable {
        var table = PinyinTable()
        let scalars = Set(wanted.flatMap { $0.unicodeScalars.count == 1 ? Array($0.unicodeScalars) : [] })
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard line.first != UInt8(ascii: "#"), let tab = line.firstIndex(of: UInt8(ascii: "\t")) else { continue }
            let first = String(decoding: line[line.startIndex..<tab], as: UTF8.self).unicodeScalars
            guard first.count == 1, let scalar = first.first, scalars.contains(scalar) else { continue }
            let fields = line.split(separator: UInt8(ascii: "\t"), maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count >= 4 else { continue }
            let toneless = String(decoding: fields[3], as: UTF8.self).split(separator: ",").map(String.init)
            if !toneless.isEmpty { table.readings[Character(scalar)] = toneless }
        }
        return table
    }

    static func load(_ file: URL?, wanted: Set<Character>) -> PinyinTable {
        guard let file, let data = try? Data(contentsOf: file) else { return .empty }
        return parse(data, wanted: wanted)
    }

    static func isHan(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x3400...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value)
    }

    /// One spelling of a text: the letters, and for each the character it came from.
    struct Spelling: Equatable, Sendable {
        var full: [Character] = []
        var fullSource: [Int] = []
        var initials: [Character] = []
        var initialSource: [Int] = []
    }

    static let mostSpellings = 8

    /// The spellings of `text`: up to 8 combinations of the characters' readings.
    func spellings(_ text: String) -> [Spelling] {
        var combos = [Spelling()]
        for (index, character) in text.enumerated() {
            if Self.isHan(character), let choices = readings[character] {
                var next: [Spelling] = []
                for combo in combos {
                    for (number, reading) in choices.enumerated() {
                        if number > 0 && next.count >= Self.mostSpellings { break }
                        guard let initial = reading.first else { continue }
                        var spelling = combo
                        spelling.full += reading
                        spelling.fullSource += repeatElement(index, count: reading.count)
                        spelling.initials.append(initial)
                        spelling.initialSource.append(index)
                        next.append(spelling)
                    }
                }
                combos = Array(next.prefix(Self.mostSpellings))
            } else if let lower = character.lowercased().first, lower.isASCII, lower.isLetter || lower.isNumber {
                for at in combos.indices {
                    combos[at].full.append(lower)
                    combos[at].fullSource.append(index)
                    combos[at].initials.append(lower)
                    combos[at].initialSource.append(index)
                }
            }
        }
        return combos.filter { !$0.full.isEmpty }
    }
}

// MARK: - Matching

struct SearchResult: Identifiable, Equatable, Sendable {
    struct Snippet: Equatable, Sendable {
        var before: String
        var match: String
        var after: String
    }

    var page: SettingsPage
    var anchor: String
    var pageName: String
    var title: String
    var isPage: Bool
    var score: Int
    /// The characters of `title` that matched, as written or by pinyin.
    var marked: Set<Int>
    /// What matched elsewhere; only when nothing of the title did.
    var snippet: Snippet?

    var id: String { page.rawValue + "/" + anchor }
}

struct SearchIndex: Sendable {
    private enum Kind: Sendable {
        case title, options, keywords, desc, path

        var score: Int {
            switch self {
            case .title: 80
            case .keywords: 50
            case .options: 45
            case .desc: 30
            case .path: 25
            }
        }
    }

    private struct Text: Sendable {
        var kind: Kind
        var text: String
    }

    private struct Indexed: Sendable {
        var entry: SearchEntry
        var pageName: String
        var title: String
        /// The title in the interface language, then in Chinese and in English (no repeats).
        var titles: [String]
        var spellings: [PinyinTable.Spelling]
        var others: [Text]
    }

    private let entries: [Indexed]
    private let english: Bool

    /// A label as a result shows it: no colon, no "…".
    static func clean(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "…", with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = text.last, last == ":" || last == "：" || last == " " { text.removeLast() }
        return text
    }

    /// The characters whose pinyin the index needs.
    static func characters(of chinese: UIStrings, entries: [SearchEntry] = SettingsSearch.entries) -> Set<Character> {
        Set(entries.flatMap { chinese($0.title).filter(PinyinTable.isHan) })
    }

    init(shown: UIStrings, chinese: UIStrings, english englishStrings: UIStrings, pinyin: PinyinTable,
         entries all: [SearchEntry] = SettingsSearch.entries) {
        english = !shown.language.hasPrefix("zh")
        func variants(_ key: String) -> [String] {
            var out: [String] = []
            for table in [shown, chinese, englishStrings] {
                let text = Self.clean(table(key))
                if !text.isEmpty && !out.contains(text) { out.append(text) }
            }
            return out
        }
        entries = all.map { entry in
            var others: [Text] = []
            for key in entry.options { others += variants(key).map { Text(kind: .options, text: $0) } }
            if !entry.keywords.isEmpty { others.append(Text(kind: .keywords, text: entry.keywords)) }
            if let desc = entry.desc { others += variants(desc).map { Text(kind: .desc, text: $0) } }
            if let path = entry.path { others.append(Text(kind: .path, text: path)) }
            let info = PageRegistry.info(for: entry.page)
            return Indexed(entry: entry, pageName: Self.clean(shown(info.titleKey)), title: Self.clean(shown(entry.title)),
                           titles: variants(entry.title), spellings: pinyin.spellings(Self.clean(chinese(entry.title))),
                           others: others)
        }
    }

    private struct Match {
        var score: Int
        var marked: Set<Int> = []
        var snippet: SearchResult.Snippet?
    }

    /// Where `term` is in `text`, in characters.
    private static func find(_ term: [Character], in text: [Character]) -> Int? {
        guard !term.isEmpty, term.count <= text.count else { return nil }
        return (0...(text.count - term.count)).first { start in text[start..<(start + term.count)].elementsEqual(term) }
    }

    private static func folded(_ text: String) -> [Character] {
        // One character for one: positions found in the folded text are those of the text.
        text.map { $0.lowercased().first ?? $0 }
    }

    private func snippet(_ kind: Kind, _ text: String, _ start: Int, _ length: Int) -> SearchResult.Snippet? {
        if kind == .path { return nil }  // the config key: matched, never shown
        var characters = Array(text)
        var start = start
        if kind == .keywords {
            // Only the keyword that matched.
            let from = characters[..<start].lastIndex(of: " ").map { $0 + 1 } ?? 0
            let to = characters[start...].firstIndex(of: " ") ?? characters.count
            if start + length > to { return nil }  // typed across two keywords
            characters = Array(characters[from..<to])
            start -= from
        }
        if english && characters.contains(where: PinyinTable.isHan) { return nil }
        let end = start + length
        let first = max(0, start - 18), last = min(characters.count, end + 30)
        return SearchResult.Snippet(
            before: (first > 0 ? "…" : "") + String(characters[first..<start]), match: String(characters[start..<end]),
            after: String(characters[end..<last]) + (last < characters.count ? "…" : ""))
    }

    private func match(_ entry: Indexed, _ term: String) -> Match? {
        var best: Match?
        func take(_ match: Match) { if match.score > (best?.score ?? -1) { best = match } }
        let needle = Self.folded(term)
        let pageBonus = entry.entry.isPage ? 15 : 0
        for (number, text) in entry.titles.enumerated() {
            guard let at = Self.find(needle, in: Self.folded(text)) else { continue }
            let shown = number == 0 && text == entry.title
            take(Match(score: (shown ? 100 : Kind.title.score) + (at == 0 ? 20 : 0) + pageBonus,
                       marked: shown ? Set(at..<(at + needle.count)) : [],
                       snippet: shown ? nil : snippet(.title, text, at, needle.count)))
        }
        let letters = Array(term.filter { $0 != "'" && !$0.isWhitespace })
        if letters.count >= 2 && letters.allSatisfy({ $0 >= "a" && $0 <= "z" }) {
            let isShownChinese = entry.titles.first == entry.title && !english
            func pinyin(_ score: Int, _ spelled: [Character], _ source: [Int]) {
                guard let at = Self.find(letters, in: spelled) else { return }
                // Marked only on the Chinese title itself.
                let marked = isShownChinese ? Set(source[at]...source[at + letters.count - 1]) : []
                take(Match(score: score + (at == 0 ? 10 : 0) + pageBonus, marked: marked))
            }
            for spelling in entry.spellings {
                pinyin(70, spelling.full, spelling.fullSource)
                pinyin(60, spelling.initials, spelling.initialSource)
            }
        }
        for other in entry.others {
            if other.kind == .path && term.count < 3 { continue }
            guard let at = Self.find(needle, in: Self.folded(other.text)) else { continue }
            take(Match(score: other.kind.score, snippet: snippet(other.kind, other.text, at, needle.count)))
        }
        return best
    }

    /// The best results for what was typed; none for a blank query.
    func query(_ typed: String) -> [SearchResult] {
        let terms = typed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty { return [] }
        var results: [(result: SearchResult, order: Int)] = []
        entries: for (order, entry) in entries.enumerated() {
            var result = SearchResult(page: entry.entry.page, anchor: entry.entry.anchor, pageName: entry.pageName,
                                      title: entry.title, isPage: entry.entry.isPage, score: 0, marked: [])
            for term in terms {
                guard let found = match(entry, term) else { continue entries }
                result.score += found.score
                result.marked.formUnion(found.marked)
                if result.snippet == nil { result.snippet = found.snippet }
            }
            if !result.marked.isEmpty { result.snippet = nil }
            results.append((result, order))
        }
        results.sort { $0.result.score != $1.result.score ? $0.result.score > $1.result.score : $0.order < $1.order }
        return results.prefix(SettingsSearch.mostResults).map(\.result)
    }
}

// MARK: - The box

/// The row a chosen result asks the page to show.
struct SearchTarget: Equatable, Sendable {
    var anchor: String
    /// The same row chosen again is a new target.
    var serial: Int
}

/// What the search box holds and shows.
@MainActor
final class SearchController: ObservableObject {
    @Published var query = "" {
        didSet { if query != oldValue { refresh() } }
    }
    @Published private(set) var results: [SearchResult] = []
    /// The result Return would open.
    @Published private(set) var active = 0
    /// Counts Command+F: the box takes the keyboard when it changes.
    @Published private(set) var focusRequests = 0

    private let readings: URL?
    private var index: SearchIndex?
    private var tables: (shown: UIStrings, chinese: UIStrings, english: UIStrings)?
    private var pinyin: PinyinTable?

    /// `readings`: uv_chars.tsv of the input method's data (nil: no pinyin search).
    init(readings: URL?) {
        self.readings = readings
    }

    var searching: Bool { !query.allSatisfy(\.isWhitespace) }

    /// The interface language is `strings`'s from now on; `directory` holds the strings files.
    func follow(_ strings: UIStrings, from directory: URL) {
        tables = (strings, tables?.chinese ?? UIStrings.load(language: "zh-CN", from: directory),
                  tables?.english ?? UIStrings.load(language: "en-US", from: directory))
        index = nil
        refresh()
    }

    private func refresh() {
        active = 0
        guard searching, let tables else {
            results = []
            return
        }
        if index == nil {
            // The readings are read once, when something is first typed.
            let readingsOfTitles = pinyin ?? PinyinTable.load(readings, wanted: SearchIndex.characters(of: tables.chinese))
            pinyin = readingsOfTitles
            index = SearchIndex(shown: tables.shown, chinese: tables.chinese, english: tables.english,
                                pinyin: readingsOfTitles)
        }
        results = index?.query(query) ?? []
    }

    func focus() { focusRequests += 1 }

    /// The arrow keys, around the ends.
    func move(_ step: Int) {
        if !results.isEmpty { active = (active + step + results.count) % results.count }
    }

    func activate(_ number: Int) {
        if results.indices.contains(number) { active = number }
    }

    /// Opens the result's page and asks it for the row; the box is cleared. `hidden`: the rows
    /// that are not on their page now (SettingsSearch.standIn says which to show instead).
    func choose(_ number: Int, router: Router, hidden: Set<String>) {
        guard results.indices.contains(number) else { return }
        let result = results[number]
        let anchor = hidden.contains(result.anchor) ? SettingsSearch.standIn[result.anchor] ?? "" : result.anchor
        query = ""
        router.show(result.page, anchor: anchor)
    }

    /// Esc: what was typed goes.
    func cancel() { query = "" }
}
