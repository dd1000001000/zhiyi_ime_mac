// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
//   settings-tests <repository-root> <staged-strings-dir> [--filter text] [--list]

import Foundation

// A write to a peer that has gone must come back as EPIPE (the sockets set SO_NOSIGPIPE): with the
// default action a SIGPIPE ends the run, so a missing SO_NOSIGPIPE fails the tests (SocketNitTests).
signal(SIGPIPE, SIG_DFL)

let arguments = CommandLine.arguments
if arguments.count > 1 { TestKit.repositoryRoot = arguments[1] }
if arguments.count > 2 { TestKit.stagedStringsDirectory = arguments[2] }

registerJSONTests()
registerMergePatchTests()
registerSchemaTests()
registerSchemeTests()
registerStringsTests()
registerErrorTests()
registerPageTests()
registerConfigModelTests()
registerBackendTests()
registerPageLogicTests()
registerBindingTests()
registerViewWiringTests()
registerSchedulerTests()
registerControlWireTests()
registerSocketBackendTests()
registerDataFolderTests()
registerGeneralPrivacyTests()
registerSocketNitTests()
registerUserFilesTests()
registerUserFilesRepairTests()
registerUserFilesNameTests()
registerUserFilesSocketTests()
registerUserFilesViewTests()
registerPhraseTests()
registerPhraseControllerTests()
registerPhraseViewTests()
registerPackManifestTests()
registerPackDownloadTests()
registerPackSourceTests()
registerPackArchiveTests()
registerPackStoreTests()
registerPackLogicTests()
registerLearningTests()
registerAdvancedTests()
registerMemoryTests()
registerVoiceTests()
registerOwnVoiceTests()
registerModelsTests()
registerSkinTests()
registerSchemeManagerTests()
registerSearchTests()
registerInputRulesTests()
registerTrialTests()
registerOpeningTests()
registerSwitchKeyTests()
registerPunctuationTests()
registerPunctuationControllerTests()
registerPunctuationViewTests()
registerMyWordsTests()
registerMyWordsViewTests()
registerWordGroupTests()
registerPhraseTemplateTests()
registerUpdateTests()
registerGuideTests()
registerDiagnosticsTests()
registerReduceTransparencyTests()
registerTableLogicTests()
registerProfileTests()
registerPlaygroundTests()
registerFirstRunTests()
// The interop tests need the C++ test server that build_settings.sh builds (Tests/interop/).
if let interop = ProcessInfo.processInfo.environment["ZHIYI_INTEROP_SERVER"], !interop.isEmpty {
    registerInteropTests(server: interop)
    registerMyWordsInteropTests(server: interop)
} else {
    print("interop: SKIPPED (ZHIYI_INTEROP_SERVER is not set: the C++ test server was not built)")
}

// The phrase parser against the engine's, which build_settings.sh builds (Tests/interop/).
if let oracle = ProcessInfo.processInfo.environment["ZHIYI_PHRASE_ORACLE"], !oracle.isEmpty {
    registerPhraseOracleTests(oracle: oracle)
} else {
    print("phrase oracle: SKIPPED (ZHIYI_PHRASE_ORACLE is not set: the C++ phrase parser was not built)")
}

// The engine's own lookup of installed packs and models (Tests/interop/), and the published files
// when ZHIYI_PACK_DOWNLOADS names their folder.
let packOracle = ProcessInfo.processInfo.environment["ZHIYI_PACK_ORACLE"].flatMap { $0.isEmpty ? nil : $0 }
if let packOracle {
    registerPackOracleTests(oracle: packOracle)
} else {
    print("pack oracle: SKIPPED (ZHIYI_PACK_ORACLE is not set: the engine's lookup was not built)")
}
if let downloads = ProcessInfo.processInfo.environment["ZHIYI_PACK_DOWNLOADS"], !downloads.isEmpty {
    registerPackDownloadsTests(downloads: downloads, oracle: packOracle)
} else {
    print("published packs: SKIPPED (ZHIYI_PACK_DOWNLOADS is not set)")
}
if let packOracle {
    registerGlossaryOracleTests(oracle: packOracle,
                                downloads: ProcessInfo.processInfo.environment["ZHIYI_PACK_DOWNLOADS"].flatMap { $0.isEmpty ? nil : $0 })
}

// The switch keys against the engine's own code and the Windows boxes (Tests/interop/).
if let oracle = ProcessInfo.processInfo.environment["ZHIYI_SWITCH_KEY_ORACLE"], !oracle.isEmpty {
    registerSwitchKeyOracleTests(oracle: oracle)
} else {
    print("switch key oracle: SKIPPED (ZHIYI_SWITCH_KEY_ORACLE is not set: the C++ code was not built)")
}

// Custom punctuation against the engine's own reading and the input method's settings store.
if let oracle = ProcessInfo.processInfo.environment["ZHIYI_PUNCTUATION_ORACLE"], !oracle.isEmpty {
    registerPunctuationOracleTests(oracle: oracle)
} else {
    print("punctuation oracle: SKIPPED (ZHIYI_PUNCTUATION_ORACLE is not set: the C++ side was not built)")
}

// The Languages & input rules against the Windows program's and the engine's (Tests/interop/).
if let oracle = ProcessInfo.processInfo.environment["ZHIYI_INPUT_ORACLE"], !oracle.isEmpty {
    registerInputOracleTests(oracle: oracle)
} else {
    print("input oracle: SKIPPED (ZHIYI_INPUT_ORACLE is not set: the C++ side was not built)")
}

// The advanced model as installed here, found by the engine (Tests/interop/uni_oracle.cc).
if let oracle = ProcessInfo.processInfo.environment["ZHIYI_UNI_ORACLE"], !oracle.isEmpty {
    registerUniOracleTests(oracle: oracle)
} else {
    print("advanced model oracle: SKIPPED (ZHIYI_UNI_ORACLE is not set: the C++ side was not built)")
}

// zhiyi-table itself, which build_settings.sh builds (tools/zhiyi_table).
if let tool = ProcessInfo.processInfo.environment["ZHIYI_TABLE_TOOL"], !tool.isEmpty {
    registerTableToolTests(tool: tool)
} else {
    print("table tool: SKIPPED (ZHIYI_TABLE_TOOL is not set: zhiyi-table was not built)")
}

// The trial runs' clients against stand-ins for llama-server and zhiyi-asr-worker (Tests/interop/).
let trialLlama = ProcessInfo.processInfo.environment["ZHIYI_TRIAL_LLAMA"] ?? ""
let trialWorker = ProcessInfo.processInfo.environment["ZHIYI_TRIAL_WORKER"] ?? ""
if !trialLlama.isEmpty && !trialWorker.isEmpty {
    registerTrialProgramTests(llama: trialLlama, worker: trialWorker)
} else {
    print("trial stand-ins: SKIPPED (ZHIYI_TRIAL_LLAMA and ZHIYI_TRIAL_WORKER are not set: they were not built)")
}

if arguments.contains("--list") {
    for name in TestKit.testNames { print(name) }
    exit(0)
}
var filter: String?
if let at = arguments.firstIndex(of: "--filter"), at + 1 < arguments.count { filter = arguments[at + 1] }
let status = await TestKit.run(filter: filter)
removeTemporaryDirectories()
exit(status)
