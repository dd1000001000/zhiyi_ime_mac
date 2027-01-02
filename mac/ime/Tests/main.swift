// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Fake-client tests of the adapter. Arguments (all optional, the first is the repository root as
// build_and_test.sh passes it):
//   --filter text      run only the tests whose name contains the text
//   --list             print the names of the tests
//   --seed N           run the fuzz test with the single seed N (replays a failure)
//   --fuzz-seeds N     number of fuzz sequences (default 200)
//   --fuzz-steps N     steps of each sequence (default 80)

import Foundation

var arguments = Array(CommandLine.arguments.dropFirst())
var listOnly = false
var fuzzSeeds = 200
var fuzzSteps = 80
var firstSeed: UInt64 = 1

@MainActor func takeValue(_ flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
    return value
}

if let value = takeValue("--filter") { TestKit.filter = value }
if let value = takeValue("--fuzz-seeds"), let number = Int(value) { fuzzSeeds = number }
if let value = takeValue("--fuzz-steps"), let number = Int(value) { fuzzSteps = number }
if let value = takeValue("--seed"), let number = UInt64(value) {
    firstSeed = number
    fuzzSeeds = 1
}
if let index = arguments.firstIndex(of: "--list") {
    listOnly = true
    arguments.remove(at: index)
}
if let root = arguments.first { TestKit.repositoryRoot = root }

registerKeyMapTests()
registerKeyDownTests()
registerModifierTests()
registerCompositionTests()
registerLifecycleTests()
registerContextTests()
registerAutoPairTests()
registerPanelTests()
registerSettingsTests()
registerIndicatorTests()
registerMenuTests()
registerMenuBarTests()
registerFixTests()
registerVoiceTests()
registerLiveVoiceTests()
registerSelectKeyTests()
registerMethodCommitTests()
registerWatchTests()
registerStartFailureTests()
registerPluginConfirmationTests()
registerMixedTests()
registerAppMemoryTests()
registerSentenceTests()
registerCorrectionTests()
registerFuzzTests(seedCount: fuzzSeeds, steps: fuzzSteps, firstSeed: firstSeed)
#if HAS_LOCAL_TESTS
// test/mac/ime/*.swift: local, git-ignored tests (see build_and_test.sh).
registerLocalImeTests()
#endif

if listOnly {
    TestKit.list()
    exit(0)
}
exit(TestKit.run())
