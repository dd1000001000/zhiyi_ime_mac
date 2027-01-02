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

    /// Rows that are only there in some settings, and the row that brings each ("": the page).
    static let standIn: [String: String] = ["uni-mixed-key": "uni-mixed"]

    /// Old page ids, and old "page#anchor" places whose row moved (search.js PAGE_ALIASES, ALIASES of
    /// Windows 1.9.0: Fuzzy pinyin and the input rows of General and Advanced are on Languages & input
    /// now). An old anchor not listed keeps its name on the new page (fuzzy#fuzzy-region ->
    /// input#fuzzy-region).
    static let pageAliases: [String: SettingsPage] = ["fuzzy": .input]
    static let aliases: [String: (page: SettingsPage, anchor: String)] = [
        "general#input-style": (.input, "languages"),
        "general#english-input": (.input, "languages"),
        "general#shuangpin-scheme": (.input, "shuangpin-scheme"),
        "general#aux-code": (.input, "aux-code"),
        "general#aux-scheme": (.input, "aux-scheme"),
        "general#english-correction": (.input, "english-correction"),
        "general#auto-space": (.input, "auto-space"),
        "general#english-mixed": (.input, "english-mixed"),
        "advanced#aux-key": (.input, "aux-key"),
        "advanced#aux-match": (.input, "aux-match"),
        "advanced#aux-show": (.input, "aux-show"),
        "advanced#aux-user": (.input, "aux-user"),
        "advanced#punctuation": (.input, "punctuation"),
        "advanced#auto-pair": (.general, "auto-pair"),
        "playground#mcp-enable": (.advanced, "mcp-enable"),
        "playground#mcp-server": (.advanced, "mcp-server"),
        "playground#mcp-methods": (.advanced, "mcp-methods"),
        "playground#mcp-changes": (.advanced, "mcp-changes"),
    ]

    /// Where an old or a current page id and anchor are now; nil for a page id that never was.
    static func resolve(page id: String, anchor: String) -> (page: SettingsPage, anchor: String)? {
        if !anchor.isEmpty, let moved = aliases[id + "#" + anchor] { return moved }
        guard let page = pageAliases[id] ?? SettingsPage(rawValue: id) else { return nil }
        return (page, anchor)
    }

    private static func row(_ page: SettingsPage, _ anchor: String, _ title: String, desc: String? = nil,
                            options: [String] = [], path: String? = nil, _ keywords: String = "") -> SearchEntry {
        SearchEntry(page: page, anchor: anchor, title: title, desc: desc, options: options, path: path, keywords: keywords)
    }

    private static let schemeButtons = ["scheme.import", "input.scheme_all"]

    /// The rows of the pages (upstream's lists, for the rows the macOS pages have).
    static let rows: [SearchEntry] = [
        // Languages & input (settings/web/pages/input.js search): a setting every pinyin method has
        // is one row; it opens the pinyin panel shown, else Simplified full pinyin's (InputPlaces).
        row(.input, "languages", "input.card_langs", desc: "input.langs_note", path: "languages.cycle",
            "语言 輪換 轮换 勾选 顺序 拖动 简体 English language order tick drag"),
        // Issue #134 (Windows 1.9.6): one input state, or one for each application.
        row(.input, "language-memory", "input.memory_scope", desc: "input.memory_hint",
            options: ["input.memory_global", "input.memory_app", "input.memory_clear"], path: "languages.memory_scope",
            "软件 应用 程序 中英文 标点 形码 全半角 输入方式 模式 状态 记忆 独立 全局 軟體 應用 程式 記憶 app program input state language memory scope"),
        row(.input, "switch-lang", "input.switch_lang", desc: "input.switch_lang_hint", path: "shortcuts.ascii_toggle",
            "中英切换 切换语言 shift language switch"),
        row(.input, "switch-method", "input.switch_method", desc: "input.switch_method_hint", path: "shortcuts.english_style",
            "输入方式切换 全拼 双拼 五笔 method switch"),
        row(.input, "shuangpin-scheme", "general.shuangpin_scheme",
            options: ["general.shuangpin_microsoft", "general.shuangpin_xiaohe", "general.shuangpin_ziranma",
                      "general.shuangpin_sogou", "general.shuangpin_abc", "general.shuangpin_shoudao"] + schemeButtons,
            path: "methods.zh_hans.shuangpin.shuangpin_scheme",
            "双拼 方案 导入 管理 键盘 键位 键位图 double pinyin scheme layout keyboard key map"),
        row(.input, "fuzzy-enable", "fuzzy.enable", desc: "fuzzy.hint", path: "methods.zh_hans.full.fuzzy_pinyin",
            "模糊 模糊音 前后鼻音 平翘舌 fuzzy"),
        row(.input, "fuzzy-region", "fuzzy.region",
            options: ["fuzzy.region_custom", "fuzzy.region_southwest", "fuzzy.region_huguang", "fuzzy.region_east",
                      "fuzzy.region_mintai", "fuzzy.region_guangdong", "fuzzy.save_preset", "fuzzy.delete_preset"],
            path: "methods.zh_hans.full.fuzzy_groups", "模糊音 川渝 两湖 江浙沪 闽台 广东 地区 口音 保存 方案 region preset save"),
        row(.input, "fuzzy-initials", "fuzzy.initials", path: "methods.zh_hans.full.fuzzy_groups",
            "模糊音 z=zh c=ch s=sh n=l l=r f=h 平舌 翘舌"),
        row(.input, "fuzzy-finals", "fuzzy.finals", path: "methods.zh_hans.full.fuzzy_groups",
            "模糊音 an=ang en=eng in=ing wang=huang 前鼻音 后鼻音"),
        row(.input, "aux-code", "general.aux_code", desc: "advanced.aux_code_hint", path: "methods.zh_hans.full.aux_code",
            "辅助码 形码 选字 aux code shape code auxiliary code"),
        row(.input, "aux-scheme", "advanced.aux_code_scheme",
            options: ["advanced.aux_code_scheme_components", "advanced.aux_code_scheme_wubi",
                      "advanced.aux_code_scheme_strokes", "advanced.aux_code_scheme_user"] + schemeButtons,
            path: "methods.zh_hans.full.aux_code_scheme", "辅助码方案 部件 笔画 五笔 aux scheme auxiliary code"),
        row(.input, "aux-key", "advanced.aux_code_key",
            options: ["advanced.aux_code_key_backtick", "advanced.aux_code_key_slash"], path: "methods.zh_hans.full.aux_code_key",
            "辅助码 引导键 反引号 斜杠 aux key auxiliary code"),
        row(.input, "aux-match", "advanced.aux_code_match",
            options: ["advanced.aux_code_match_last", "advanced.aux_code_match_any"], path: "methods.zh_hans.full.aux_code_match",
            "辅助码 aux match auxiliary code"),
        row(.input, "aux-show", "advanced.aux_code_show", path: "methods.zh_hans.full.aux_code_show",
            "辅助码 显示编码 aux show auxiliary code"),
        // Issue #93 (Windows 1.9.1): shuangpin's direct aux codes and the gather key.
        row(.input, "aux-direct", "input.aux_direct", desc: "input.aux_direct_hint", path: "methods.zh_hans.shuangpin.aux_direct",
            "辅助码 直接辅助码 双拼 万象 direct aux code shuangpin"),
        // Issue #116 (Windows 1.9.4): before the usual first candidate.
        row(.input, "aux-direct-first", "input.aux_direct_first", desc: "input.aux_direct_first_hint",
            path: "methods.zh_hans.shuangpin.aux_direct_first",
            "辅助码 直接辅助码 带辅码 首选 排第一 双拼 万象 direct aux code first shuangpin"),
        // Issue #96 (Windows 1.9.3): inside a sentence too.
        row(.input, "aux-direct-sentence", "input.aux_direct_sentence", desc: "input.aux_direct_sentence_hint",
            path: "methods.zh_hans.shuangpin.aux_direct_sentence",
            "辅助码 直接辅助码 句中 句子 整句 双拼 万象 direct aux code sentence shuangpin"),
        row(.input, "aux-gather", "input.aux_gather_key", desc: "input.aux_gather_key_hint",
            options: ["advanced.aux_code_key_backtick", "advanced.aux_code_key_slash", "advanced.aux_code_key_comma"],
            path: "methods.zh_hans.shuangpin.aux_gather_key", "辅助码 聚拢键 斜杠 反引号 逗号 双拼 gather key aux code"),
        row(.input, "aux-user", "advanced.aux_code_user", options: ["advanced.aux_code_user_open"],
            "辅助码 我的码表 码表 aux_user.tsv auxiliary code"),
        row(.input, "tab-key", "input.tab_key", desc: "input.tab_key_hint",
            options: ["input.tab_key_cycle", "input.tab_key_lock"], path: "methods.zh_hans.full.tab_key",
            "tab 锁定 鎖定 切换候选 切換候選 lock cycle candidates"),
        row(.input, "shift-letter", "input.shift_letter", desc: "input.shift_letter_hint",
            options: ["input.shift_letter_english", "input.shift_letter_capital"], path: "methods.zh_hans.full.shift_letter",
            "shift 大写 大写字母 英文 capital letter uppercase"),
        row(.input, "english-candidates", "input.english_candidates", desc: "input.english_candidates_hint",
            path: "methods.zh_hans.full.mixed_in_chinese", "中英混输 英文单词 english word candidates"),
        row(.input, "english-mixed", "general.english_mixed", desc: "general.english_mixed_hint",
            path: "methods.zh_hans.full.mixed_in_sentence", "中英混输 混合 整句 mixed english chinese"),
        row(.input, "mixed-space", "input.mixed_space", desc: "input.mixed_space_hint", path: "methods.zh_hans.full.mixed_space",
            "空格 中英 space between"),
        row(.input, "english-correction", "general.english_correction", desc: "general.english_correction_hint",
            path: "methods.en.words.correction", "拼写 纠错 spelling spell check"),
        row(.input, "auto-space", "general.auto_space", desc: "input.auto_space_hint", path: "methods.en.words.auto_space",
            "空格 英文 space"),
        row(.input, "punctuation", "input.punct", desc: "input.punct_zh_hans_hint",
            options: ["punct.edit", "punct.copy_from", "punct.reset_all"], path: "punctuation.keys",
            "标点 符号 中文标点 全角 半角 自定义标点 繁体标点 繁體標點 复制 複製 punctuation copy"),
        row(.input, "punctuation-en", "input.punct", desc: "input.punct_en_hint", options: ["punct.edit", "punct.copy_from"],
            path: "punctuation.en.keys", "英文标点 English 标点 符号 全角 半角 自定义标点 复制 複製 punctuation copy"),
        row(.input, "table-import", "tables.import_link", "导入码表 導入碼表 码表 碼表 形码 自定义码表 import table shape code"),
        // A table's rows: Wubi 86's panel unless a table's panel is open (InputPlaces).
        row(.input, "table-name", "tables.name", path: "methods.zh_hans.wubi.name", "码表 名字 改名 形码 table name rename"),
        row(.input, "table-source", "tables.source_file", options: ["tables.reimport", "tables.export", "tables.delete"],
            "码表 导入 重新导入 导出 删除 形码 table import export delete"),
        row(.input, "table-max-len", "tables.max_code_len", path: "methods.zh_hans.wubi.max_code_len", "码表 码长 最长码长 形码 code length"),
        row(.input, "wubi-sentence", "tables.sentence_input", desc: "tables.sentence_input_hint",
            path: "methods.zh_hans.wubi.sentence_input", "五笔 五筆 整句 连打 連打 四码 四碼 wubi sentence"),
        row(.input, "wubi-auto-commit", "tables.auto_commit", desc: "tables.auto_commit_hint",
            path: "methods.zh_hans.wubi.auto_commit_unique", "五笔 码表 上屏 唯一 wubi commit"),
        row(.input, "wubi-overflow", "tables.overflow", desc: "tables.overflow_hint", path: "methods.zh_hans.wubi.commit_on_overflow",
            "五笔 码表 顶屏 第五码 wubi fifth key"),
        row(.input, "table-before-empty", "tables.before_empty", desc: "tables.before_empty_hint",
            path: "methods.zh_hans.wubi.commit_before_empty_code", "码表 顶屏 顶功 空码 虎码 小鹤音形 形码 commit before empty code"),
        row(.input, "wubi-empty", "tables.empty_code", desc: "tables.empty_code_hint",
            options: ["tables.empty_clear", "tables.empty_hint", "tables.empty_keep"], path: "methods.zh_hans.wubi.empty_code",
            "五笔 码表 空码 wubi empty code"),
        row(.input, "table-select-keys", "tables.select_keys", desc: "tables.select_keys_hint",
            options: ["tables.keys_digits", "tables.keys_space_digits", "tables.keys_custom"], path: "methods.zh_hans.wubi.select_keys",
            "选字键 码表 五笔 数字 自定义 select keys"),
        row(.input, "table-short-first", "tables.short_first", path: "methods.zh_hans.wubi.short_code_first", "简码 码表 五笔 short code"),
        row(.input, "table-words", "tables.words", desc: "tables.words_hint", options: ["tables.words_words", "tables.words_chars"],
            path: "methods.zh_hans.wubi.words", "出词 单字 码表 五笔 words characters"),
        row(.input, "wubi-code-hint", "tables.code_hint", desc: "tables.code_hint_hint", path: "methods.zh_hans.wubi.code_hint",
            "五笔 码表 编码提示 剩余编码 wubi code hint"),
        row(.input, "table-pinyin", "tables.pinyin_lookup", desc: "tables.pinyin_lookup_hint", path: "methods.zh_hans.wubi.pinyin_lookup",
            "临时拼音 反查 码表 五笔 pinyin lookup"),
        row(.input, "table-pinyin-key", "tables.pinyin_key", desc: "tables.pinyin_key_hint",
            path: "methods.zh_hans.wubi.pinyin_lookup_key", "引导键 临时拼音 反引号 码表 lead key"),
        row(.input, "table-make", "tables.make_auto", options: ["tables.my_words", "tables.add_word"],
            "造词 自动造词 添加词 我造的词 码表 五笔 make words"),
        // Traditional's rows: not on the page while its data is not installed (InputPlaces.hiddenAnchors).
        row(.input, "hant-variant", "input.variant", desc: "input.variant_hint",
            options: ["input.variant_generic", "input.variant_tw", "input.variant_hk"], path: "languages.zh_hant.variant",
            "繁体 繁體 字形 字形标准 台湾 台灣 香港 traditional glyph variant taiwan hong kong"),
        row(.input, "punctuation-preset", "input.hant_punct_preset", desc: "input.hant_punct_preset_hint",
            options: ["input.hant_punct_corner_marks", "input.hant_punct_curly_marks"],
            "繁体标点 繁體標點 引号 引號 直角引号 弯引号 「」 『』 punctuation preset quotes"),
        row(.input, "zy-layout", "zhuyin.layout", options: ZhuyinMethodSettings.layouts.map { "zhuyin.layout_" + $0 },
            path: "methods.zh_hant.zhuyin.layout",
            "注音 键盘 鍵盤 ㄅㄆㄇ 大千 倚天 许氏 許氏 zhuyin bopomofo keyboard layout"),
        row(.input, "zy-mode", "zhuyin.mode", desc: "zhuyin.mode_hint", options: ["zhuyin.mode_sentence", "zhuyin.mode_char"],
            path: "methods.zh_hant.zhuyin.mode", "注音 整句 逐字 组字 組字 zhuyin bopomofo sentence"),
        row(.input, "zy-tone", "zhuyin.tone", desc: "zhuyin.tone_hint", options: ["zhuyin.tone_optional", "zhuyin.tone_required"],
            path: "methods.zh_hant.zhuyin.tone", "注音 声调 聲調 ˊˇˋ˙ zhuyin bopomofo tone"),
        row(.input, "zy-initials", "zhuyin.initials_only", desc: "zhuyin.initials_only_hint",
            path: "methods.zh_hant.zhuyin.initials_only", "注音 声母 聲母 简拼 簡拼 zhuyin bopomofo initials"),
        row(.input, "zy-select-from", "zhuyin.select_from", desc: "zhuyin.select_from_hint",
            options: ["zhuyin.select_before", "zhuyin.select_after"], path: "methods.zh_hant.zhuyin.select_from",
            "注音 选字 選字 光标 游標 zhuyin bopomofo cursor"),
        row(.input, "zy-space", "zhuyin.space", desc: "zhuyin.space_hint", options: ["zhuyin.space_select", "zhuyin.space_commit"],
            path: "methods.zh_hant.zhuyin.space", "注音 空格 上屏 zhuyin bopomofo space"),
        row(.input, "zy-esc", "zhuyin.esc", desc: "zhuyin.esc_hint", options: ["zhuyin.esc_clear", "zhuyin.esc_close"],
            path: "methods.zh_hant.zhuyin.esc", "注音 Esc 清空 zhuyin bopomofo escape"),
        row(.input, "zy-tab-break", "zhuyin.tab_break", desc: "zhuyin.tab_break_hint", path: "methods.zh_hant.zhuyin.tab_break",
            "注音 断词 斷詞 tab zhuyin bopomofo"),
        row(.input, "zy-select-keys", "zhuyin.select_keys", desc: "zhuyin.select_keys_hint",
            "注音 选字键 選字鍵 数字 數字 1-9 zhuyin bopomofo select keys"),
        row(.input, "jp-initials", "jyutping.initials_only", desc: "jyutping.initials_only_hint",
            path: "methods.zh_hant.jyutping.initials_only",
            "粤拼 粵拼 粤语 粵語 广东话 廣東話 声母 聲母 简拼 簡拼 jyutping cantonese initials"),
        row(.input, "jp-tab-key", "input.tab_key", desc: "input.tab_key_hint",
            options: ["input.tab_key_cycle", "input.tab_key_lock"], path: "methods.zh_hant.jyutping.tab_key",
            "粤拼 粵拼 粤语 粵語 jyutping cantonese tab 锁定 鎖定 切换候选 切換候選 lock cycle candidates"),
        row(.input, "jp-lazy", "jyutping.lazy", desc: "jyutping.lazy_hint", path: "methods.zh_hant.jyutping.lazy",
            "粤拼 粵拼 粤语 粵語 懒音 懶音 容错 容錯 模糊 jyutping cantonese lazy fuzzy"),
        row(.input, "jp-pairs", "jyutping.pairs", options: JyutpingMethodSettings.allLazyPairs.map { "jyutping.pair_" + $0 },
            path: "methods.zh_hant.jyutping.lazy_pairs", "粤拼 粵拼 懒音 懶音 n=l ng gw kw jyutping cantonese lazy pairs"),
        row(.input, "jp-colloquial", "jyutping.colloquial_first", desc: "jyutping.colloquial_first_hint",
            path: "methods.zh_hant.jyutping.colloquial_first", "粤拼 粵拼 粤语 粵語 口语 口語 佢 哋 jyutping cantonese colloquial"),
        row(.input, "jp-data", "input.group_data",
            "粤拼 粵拼 词库 詞庫 数据来源 資料來源 rime-cantonese words.hk jyutping data source"),

        row(.general, "emoji", "general.emoji_candidates", desc: "general.emoji_hint", path: "engine.emoji_candidates",
            "表情 符号 emoji symbol"),
        row(.general, "slash", "general.slash_symbols", desc: "general.slash_symbols_hint", path: "engine.slash_symbols",
            "斜杠 符号 表情 菜单 slash symbol emoji menu"),
        row(.general, "auto-pair", "punct.auto_pair", desc: "punct.auto_pair_hint", path: "punctuation.auto_pair",
            "成对 括号 引号 书名号 自动补全 配对 光标 pair bracket quote"),
        // Windows 1.9.1 (issue #95, general.js searchRows): the three switches and where the pick goes.
        row(.general, "laya", "general.laya_rank", desc: "general.laya_rank_hint", path: "laya.rank",
            "上文 推荐 选词 星标 排序 模型 智能 model context rank star ai"),
        row(.general, "promote-position", "general.promote_position", desc: "general.promote_position_hint",
            options: ["general.promote_first", "general.promote_second"], path: "laya.promote_position",
            "星标 推荐 首位 第二位 首选 空格 位置 star pick first second position"),
        row(.general, "laya-compose", "general.laya_compose", desc: "general.laya_compose_hint", path: "laya.compose",
            "上文 组句 整句 长句 长拼音 模型 智能 sentence compose long model context ai"),
        row(.general, "exact-pinyin", "general.exact_pinyin", desc: "general.exact_pinyin_hint",
            path: "laya.exact_pinyin_first", "首位 拼音 exact"),
        row(.general, "next-words", "general.next_words", desc: "general.next_words_hint", path: "laya.next_words",
            "联想 续写 预测 上文 模型 next word prediction"),
        row(.general, "settings-theme", "general.settings_theme", desc: "general.settings_theme_hint",
            options: ["general.follow_system", "general.light", "general.dark"], path: "ui.settings_theme",
            "主题 外观 深色 浅色 暗色 夜间 theme dark light appearance"),
        row(.general, "language", "general.language", options: ["general.follow_system"], path: "ui.language",
            "语言 界面 English 中文 language interface"),
        row(.general, "language-notice", "general.language_notice", desc: "general.language_notice_hint", path: "style.language_notice",
            "切换语言 当前语言 光标 提示 中英 语言状态 language switch caret notice indicator"),
        row(.general, "private-plugins", "general.private_plugins", desc: "general.private_plugins_hint", path: "plugins.in_private_boxes",
            "插件 外掛 密码框 密碼框 无痕 無痕 隐私 隱私 私密 语音 語音 plugin password private incognito voice"),
        row(.general, "data-location", "general.data_location", desc: "general.data_hint",
            options: ["general.data_change", "general.data_default"], "数据位置 文件夹 目录 移动数据 data folder location"),

        row(.skin, "skin-list", "skin.card", desc: "skin.card_hint",
            options: ["skin.builtin_light", "skin.builtin_dark", "skin.use", "skin.use_light", "skin.use_dark",
                      "skin.import", "skin.rename", "skin.delete", "skin.refresh", "skin.open_folder"],
            "皮肤 外观 主题 配色 候选框颜色 skin theme color"),
        row(.skin, "skin-follow", "skin.follow", desc: "skin.follow_hint",
            "浅色 深色 暗色 夜间 跟随系统 外观 自动切换 候选框颜色 dark light mode appearance follow system"),
        row(.skin, "font-size", "general.font_size", options: FontSizeChoice.allCases.map(\.titleKey),
            path: "style.font_point", "字号 字体大小 文字大小 font size"),
        row(.skin, "layout", "general.layout", desc: "general.layout_hint",
            options: ["general.vertical", "general.horizontal"], path: "style.layout",
            "竖排 横排 排列 方向 layout vertical horizontal"),
        row(.skin, "pinyin-in-box", "skin.pinyin_in_box", desc: "skin.pinyin_in_box_hint", path: "style.pinyin_in_candidates",
            "拼音 输入码 编码 候选框 显示拼音 上方 预编辑 pinyin preedit composition input code"),
        row(.skin, "expand-on-down", "skin.expand_on_down", desc: "skin.expand_on_down_hint", path: "style.expand_on_down",
            "展开 更多候选 下箭头 方向键 候选面板 多行 翻页 微信 expand more candidates down arrow panel grid"),
        row(.skin, "page-size", "mac.general.page_size", path: "engine.page_size", "候选个数 每页 数量 candidates per page"),

        row(.keys, "switch-ascii", "keys.switch", desc: "keys.switch_hint", path: "shortcuts.ascii_toggle",
            "中英切换 切换语言 切换键 快捷键 shift control hotkey shortcut language ascii_composer.switch_key"),
        row(.keys, "switch-style", "keys.style", desc: "keys.style_hint", path: "shortcuts.english_style",
            "输入方式 切换输入方式 全拼 双拼 五笔 快捷键 method hotkey"),
        row(.keys, "switch-punct", "keys.punct", path: "shortcuts.punct_toggle", "标点 中英文标点 快捷键 punctuation hotkey"),
        row(.keys, "switch-shape", "keys.shape", path: "shortcuts.shape_toggle", "全角 半角 快捷键 full width hotkey"),
        row(.keys, "keys-restore", "keys.restore", desc: "keys.capture_hint", "恢复默认 重置 快捷键 reset default"),
        row(.keys, "shift-action", "keys.shift_action", desc: "keys.shift_action_hint",
            options: ["keys.shift_code", "keys.shift_clear", "keys.shift_candidate"], path: "ascii_composer.shift_action",
            "单按 轻按 shift 切换语言 已打的字母 上屏 清空 候选 tap alone letters typed"),
        row(.keys, "page-up", "keys.page_up", desc: "keys.page_hint",
            options: ["keys.page_minus", "keys.page_comma", "keys.page_left_bracket", "keys.page_none"],
            path: "shortcuts.page_up", "翻页 上翻 page up"),
        row(.keys, "page-down", "keys.page_down",
            options: ["keys.page_equal", "keys.page_period", "keys.page_right_bracket", "keys.page_none"],
            path: "shortcuts.page_down", "翻页 下翻 page down"),
        // Issue #98 (Windows 1.9.4).
        row(.keys, "select-keys", "keys.select", desc: "keys.select_hint",
            options: ["keys.select_off", "keys.select_marks", "keys.select_shift", "keys.select_ctrl"],
            path: "shortcuts.select_second_third",
            "二三候选 次选 三选 选词键 分号 引号 shift control ctrl second third candidate semicolon quote"),

        row(.dictionary, "learning", "dictionary.learning", desc: "dictionary.learning_hint",
            path: "engine.candidate_learning", "自学习 调频 记忆 词频 learning"),
        row(.dictionary, "clear-learning", "dictionary.clear", "清除 删除 学习记录 重置 clear learning data"),
        row(.dictionary, "backup", "backup.card", desc: "backup.hint", options: ["backup.export", "backup.import"],
            "备份 导出 导入 迁移 换电脑 重装 backup restore export import"),

        row(.wordlists, "wordlists-list", "wordlists.card_imported", desc: "wordlists.hint",
            options: ["wordlists.import", "wordlists.view", "wordlists.remove", "wordlists.format_scel",
                      "wordlists.format_rime", "wordlists.format_pinyin_text", "wordlists.format_english_text",
                      "web.replace", "wlgroup.manage", "mixedimport.title"],
            "导入词库 细胞词库 词表 词库 混合导入 跟词 跟詞 表情 scel rime dict.yaml OpenCC emoji import dictionary word lists"),
        row(.wordlists, "group-filter", "followers.title", desc: "followers.hint", options: ["wlgroup.position", "wlgroup.tab"],
            "固定词 固定位置 整组 跟词 跟詞 表情 位置 OpenCC emoji position"),
        row(.wordlists, "my-words", "wordlists.mine", options: ["wordlists.add_words", "wordlists.edit", "words.export", "words.import"],
            "我的词表 自造词 添加词语 用户词库 个人词库 导出 导入 备份 my words user dictionary personal export import backup"),

        row(.phrases, "phrases-enable", "phrases.enable", path: "phrases.enable",
            "快捷短语 自定义短语 phrase quick phrases custom phrases"),
        row(.phrases, "phrases-builtin", "phrases.builtin_date", options: ["phrases.builtin_time", "phrases.builtin_week"],
            path: "phrases.builtin_date", "rq sj xq 日期 时间 星期 date time week"),
        row(.phrases, "phrases-list", "phrases.list_label",
            options: ["phrases.add", "phrases.import", "phrases.export", "phrases.clear", "phrases.edit",
                      "phrases.date_template", "phrases.expression"],
            "短语 列表 快捷短语 下周二 昨天 后天 表达式 模板 phrases.ini 搜狗 sogou quick phrases template weekday"),
        row(.phrases, "phrases-followers", "followers.title", desc: "followers.hint", options: ["wlgroup.manage"],
            "跟词 跟詞 候选 候選 对照表 對照表 OpenCC word followers mappings"),

        // Windows 1.8.2 (voice.js): the voice key and the built-in models moved here.
        row(.voice, "voice-enable", "voice.enable", desc: "voice.enable_desc", path: "voice.enable",
            "语音输入 开关 打开 关闭 麦克风 voice input on off microphone"),
        row(.voice, "voice-key", "voice.key", desc: "voice.usage", options: ["keys.voice_tap", "keys.voice_hold"],
            path: "voice.key_mode", "语音键 语音 快捷键 按键 说话 按住说话 voice key hotkey shortcut shortcuts.voice_input"),
        // Issue #117 (Windows 1.9.4).
        row(.voice, "voice-text-in-box", "voice.text_in_box", desc: "voice.text_in_box_hint", path: "voice.text_in_box",
            "语音 实时 上屏 边说边出字 输入框 光标 语音条 voice live text streaming caret input box"),
        row(.voice, "voice-models", "voice.card_builtin", desc: "voice.card_builtin_hint",
            options: ["models.row_sensevoice", "models.row_qwen", "learning.download", "voice.use_this"],
            "语音模型 下载 识别 SenseVoice Qwen ASR voice model download"),
        row(.voice, "voice-offline", "offline.link", options: ["offline.import"], "离线包 离线 导入 语音 offline package import"),
        // Issue #118 (Windows 1.9.5).
        row(.voice, "voice-own", "voice.own", desc: "voice.own_desc", path: "voice.own_voice",
            "语音 只识别我 自己的声音 别人 旁边 噪音 说话人 声纹 voice only mine others background speaker"),
        row(.voice, "voice-own-model", "voice.own_model", desc: "voice.own_model_hint",
            options: ["learning.download", "learning.check", "learning.remove"], "语音 声纹模型 说话人模型 下载 speaker model download"),
        row(.voice, "voice-own-sample", "voice.own_sample", desc: "voice.own_sample_hint",
            options: ["voice.own_record", "voice.own_record_again", "voice.own_delete"], "语音 录音 声音样本 重录 删除 voice sample record"),
        row(.voice, "voice-own-offline", "offline.link", options: ["offline.import"], "离线包 离线 导入 说话人模型 offline package import"),
        row(.voice, "voice-language", "voice.language", desc: "voice.language_hint",
            options: ["voice.lang_auto", "voice.lang_zh", "voice.lang_en", "voice.lang_yue"], path: "voice.language",
            "语音 粤语 普通话 英语 cantonese language"),
        row(.voice, "voice-itn", "voice.itn", desc: "voice.itn_hint", path: "voice.itn", "语音 数字 阿拉伯数字 日期 numbers"),
        row(.voice, "microphone", "mac.voice.microphone", options: ["mac.voice.microphone_open"], "麦克风 权限 microphone permission"),

        row(.learning, "chinese-target", "learning.chinese", desc: "learning.hint", path: "learning.chinese_target",
            "学习模式 翻译 外语 释义 预览 translation learning mode preview"),
        row(.learning, "english-target", "learning.english", path: "learning.english_target",
            "学习模式 翻译 释义 translation"),
        row(.learning, "digits-translation", "learning.digits_translation", desc: "learning.digits_translation_hint",
            path: "learning.digits_type_translation", "数字键 翻译 上屏 control"),
        row(.learning, "translator-switch", "learning.translator_switch", desc: "learning.translator_switch_desc",
            path: "learning.translator", "翻译 翻译模型 开关 打开 关闭 释义 translator translation on off"),
        row(.learning, "translator-only", "learning.translator_only", desc: "learning.translator_only_desc",
            path: "learning.translator_only", "语言包 不用语言包 只用模型 全部翻译 翻译模型 translator only language pack model"),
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
        row(.models, "model-context", "models.context", desc: "models.context_hint", options: ["models.context_none"], path: "context.rank",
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
        // The MCP card, on this page since Windows 1.9.6.
        row(.advanced, "mcp-enable", "playground.mcp.title", desc: "playground.mcp.desc", path: "playground.mcp.enable",
            "人工智能 助手 智能体 代理 大模型 agent assistant claude chatgpt"),
        row(.advanced, "mcp-server", "playground.mcp.server", desc: "playground.mcp.server_desc",
            options: ["playground.mcp.copy_command", "playground.mcp.copy_json"],
            "连接 路径 命令 配置 stdio zhiyi-mcp connect path command config"),
        row(.advanced, "mcp-methods", "playground.mcp.tab_methods", desc: "playground.mcp.reconnect",
            options: ConfigSchema.mcpMethods.map(\.titleKey), "权限 工具 MCP AI permission tools"),
        row(.advanced, "mcp-changes", "playground.mcp.tab_changes", "AI 改过什么 记录 历史 MCP history log"),

        // The Playground page: 高级模型 and its sub-pages (AdvancedPlace).
        row(.playground, "uni-enable", "playground.uni.title", desc: "playground.uni.desc",
            path: "playground.uni.enable",
            "大模型 本地模型 本机 人工智能 实验 local model llm ai experiment"),
        row(.playground, "uni-model", "playground.uni.model", desc: "playground.uni.model_desc",
            options: UniModelKind.allCases.map(\.titleKey), path: "playground.uni.model",
            "高级模型 0.5B 1.7B 切换 大小 内存 advanced model switch size memory"),
        row(.playground, "uni-files", "playground.uni.files",
            options: ["learning.download", "learning.check", "learning.remove", "mac.uni.licenses"],
            "高级模型 下载 更新 卸载 advanced model download update remove"),
        row(.playground, "uni-offline", "offline.link",
            options: ["offline.import"],
            "高级模型 离线包 离线 导入 下载 魔搭 offline package import modelscope"),
        row(.playground, "uni-device", "learning.translator_device",
            path: "playground.uni.device",
            "高级模型 GPU CPU 设备 速度 device speed"),
        row(.playground, "uni-threads", "mac.uni.threads", desc: "mac.uni.threads_hint",
            path: "playground.uni.cpu_threads", "高级模型 线程 CPU threads"),
        row(.playground, "uni-idle", "mac.uni.idle", desc: "mac.uni.idle_hint",
            path: "playground.uni.idle_seconds", "高级模型 空闲 内存 卸载 idle unload memory"),
        row(.playground, "uni-mixed", "playground.uni.mixed", desc: "playground.uni.mixed_desc",
            path: "playground.uni.mixed",
            "高级模型 拼音 英文 数字 整句 混合 中英混输 advanced model mixed pinyin english tab 自己的模型 插件 plugin own model"),
        row(.playground, "uni-mixed-key", "playground.uni.mixed_key", desc: "playground.uni.mixed_key_hint",
            path: "shortcuts.mixed",
            "混输快捷键 混輸快捷鍵 混輸快速鍵 高级模型 混输 按键 Control Option M mixed typing hotkey shortcut"),
        row(.playground, "uni-mixed-hans", "mcp.short_zh_hans",
            options: ["input.m_full", "input.m_shuangpin"],
            path: "methods.mixed.hans",
            "混输 简体 mixed typing simplified"),
        row(.playground, "uni-mixed-en", "mcp.short_en",
            path: "methods.mixed.en",
            "混输 混輸 英文 代码 公式 mixed typing english code"),
        row(.playground, "uni-mixed-hant", "mcp.short_zh_hant",
            options: ["input.m_pinyin", "input.m_zhuyin", "input.m_jyutping"],
            path: "methods.mixed.hant",
            "混输 繁體 混輸 mixed typing traditional"),
        row(.playground, "uni-mixed-space", "playground.uni.mixed_space",
            path: "methods.mixed.space",
            "混输 空格 中英 mixed typing space between"),
        row(.playground, "uni-mixed-expand", "playground.uni.mixed_expand",
            path: "methods.mixed.expand_on_down",
            "混输 混輸 展开 展開 下箭头 方向键 横排 mixed typing expand down arrow horizontal"),
        row(.playground, "uni-correct", "playground.uni.correct", desc: "playground.uni.correct_desc",
            path: "playground.uni.correct.enable",
            "高级模型 改错 错字 错别字 润色 校对 整理 語病 correct proofread typo polish 自己的模型 插件 plugin own model"),
        row(.playground, "uni-correct-key", "playground.uni.correct_key",
            path: "shortcuts.correct",
            "高级模型 改错 快捷键 按键 correct key hotkey shortcut"),
        row(.playground, "uni-memory", "playground.uni.memory", desc: "playground.uni.memory_desc",
            path: "playground.uni.memory.enable",
            "高级模型 记忆 记住 个人信息 名字 advanced model memory notes"),
        row(.playground, "uni-memory-auto", "playground.uni.memory_auto", desc: "playground.uni.memory_auto_desc",
            options: ["playground.uni.memory_can_read", "playground.uni.memory_can_add", "playground.uni.memory_can_edit"],
            path: "playground.uni.memory.model_access",
            "高级模型 记忆 记住 自动 权限 memory notes automatic permission 自己的模型 插件 plugin own model"),
        row(.playground, "uni-memory-list", "playground.uni.memory_global",
            options: ["playground.uni.memory_add", "playground.uni.memory_others", "playground.uni.memory_changes", "playground.uni.memory_clear"],
            "高级模型 记忆 记住 个人信息 名字 memory notes"),
        row(.playground, "uni-choice", "playground.uni.choice", desc: "playground.uni.choice_desc",
            path: "playground.uni.choice.enable",
            "高级模型 选词 候选 排序 advanced model word choice ranking 自己的模型 插件 plugin own model"),
        row(.playground, "uni-predict", "playground.uni.predict", desc: "playground.uni.predict_desc",
            path: "playground.uni.predict.enable",
            "高级模型 联想 下一个词 advanced model next words 自己的模型 插件 plugin own model"),

        // The Profile page (profile.js search).
        row(.profile, "profile-totals", "profile.typed",
            options: ["profile.peak", "profile.helped", "profile.longest", "profile.current", "profile.range"],
            "个人主页 统计 打字数 连续 profile statistics streak"),
        row(.profile, "profile-activity", "profile.activity",
            options: ["profile.view_daily", "profile.view_weekly", "profile.view_total"], "热力图 活动 heatmap"),
        row(.profile, "profile-models", "profile.rate_top",
            options: ["profile.scene_word", "profile.scene_sentence", "profile.scene_next",
                      "profile.bars_helped"], "模型 选对率 帮到 速度 model accuracy speed"),
        row(.profile, "profile-plugins", "profile.others",
            options: ["profile.scene_translate", "profile.scene_voice"], "插件 外掛 plugin"),
        row(.profile, "profile-insights", "profile.insights",
            options: ["profile.top_method", "profile.languages", "profile.next_rate", "profile.sentence_rate",
                      "profile.voice_typed", "profile.best_day"], "洞察 占比 insights"),

        row(.privacy, "experience", "privacy.experience", desc: "privacy.what", path: "privacy.experience_program",
            "体验改进 统计 隐私 telemetry"),
        row(.privacy, "collect-input", "privacy.collect_input", desc: "privacy.input_what", path: "privacy.collect_input",
            "收集 输入 记录 隐私"),
        row(.privacy, "profile-stats", "profile.enabled", desc: "privacy.profile_what", options: ["privacy.clear_profile"],
            path: "profile.enabled", "个人主页 统计 打字数 清除 profile"),
        // The diagnostic log's switch (Windows 1.9.3).
        row(.privacy, "diagnostic-log", "privacy.trace", desc: "privacy.trace_what", path: "diagnostics.trace_mode",
            "诊断 日志 调试 排查 问题 diagnostic trace debug log"),
        row(.privacy, "records", "privacy.card_records", desc: "privacy.local",
            options: ["privacy.open_logs", "privacy.delete_logs", "privacy.doc_link"], "日志 记录 删除 log"),

        row(.update, "update-notify", "update.notify", desc: "update.notify_hint", path: "update.notify",
            "自动更新 检查更新 提醒 update"),
        row(.update, "update-check", "update.check", options: ["update.install", "update.view_release"],
            "新版本 升级 下载 安装 upgrade version"),

        row(.about, "about-version", "about.version", options: ["about.tagline"], "版本 关于 许可 GPL license version"),
        row(.about, "about-links", "about.card_links", options: ["about.website", "about.project", "about.based_on", "about.glossary",
                                                                     "mac.about.group"],
            "官网 website GitHub 项目主页 CxxIME 链接 homepage QQ 群 交流群 group"),
        // Only once Traditional's data is installed (RootView hides it otherwise).
        row(.about, "about-data", "about.card_data", options: ["about.data_zhuyin", "about.data_jyutping", "about.data_wordshk"],
            "数据来源 署名 许可 第三方 注音 粤拼 粵拼 rime-cantonese libchewing wordshk CC BY LGPL OpenCC attribution license third-party"),
        row(.about, "diagnostics", "mac.diag.card", "诊断 排查 问题 日志 diagnostics troubleshooting"),
    ]

    /// Every page and then its rows, in the sidebar's order (the order of results of one score).
    static let entries: [SearchEntry] = PageRegistry.sidebar.flatMap { info in
        [SearchEntry(page: info.page, anchor: "", title: info.titleKey)] + rows.filter { $0.page == info.page }
    }
}

extension SwitchSlot {
    /// The switch's row: on the Keys page, the voice key's on the Voice input page (keys.js, voice.js),
    /// 改错's and 混输's on the Playground page.
    var searchAnchor: String {
        switch self {
        case .chineseEnglish: return "switch-ascii"
        case .inputStyle: return "switch-style"
        case .punctuation: return "switch-punct"
        case .width: return "switch-shape"
        case .voice: return "voice-key"
        case .correct: return "uni-correct-key"
        case .mixed: return "uni-mixed-key"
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
        /// The title in the interface language, then in Simplified and Traditional Chinese and in
        /// English (no repeats): a setting is found in any of the three languages.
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

    init(shown: UIStrings, chinese: UIStrings, traditional: UIStrings? = nil, english englishStrings: UIStrings, pinyin: PinyinTable,
         entries all: [SearchEntry] = SettingsSearch.entries) {
        english = !shown.language.hasPrefix("zh")
        let tables = [shown, chinese] + (traditional.map { [$0] } ?? []) + [englishStrings]
        func variants(_ key: String) -> [String] {
            var out: [String] = []
            for table in tables {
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
    private var tables: (shown: UIStrings, chinese: UIStrings, traditional: UIStrings, english: UIStrings)?
    private var pinyin: PinyinTable?

    /// `readings`: uv_chars.tsv of the input method's data (nil: no pinyin search).
    init(readings: URL?) {
        self.readings = readings
    }

    var searching: Bool { !query.allSatisfy(\.isWhitespace) }

    /// The interface language is `strings`'s from now on; `directory` holds the strings files.
    func follow(_ strings: UIStrings, from directory: URL) {
        tables = (strings, tables?.chinese ?? UIStrings.load(language: "zh-CN", from: directory),
                  tables?.traditional ?? UIStrings.load(language: "zh-TW", from: directory),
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
            index = SearchIndex(shown: tables.shown, chinese: tables.chinese, traditional: tables.traditional, english: tables.english,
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
