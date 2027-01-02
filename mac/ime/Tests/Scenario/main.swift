// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

TestKit.parseArguments(CommandLine.arguments)
registerFakeTests()
registerKeyMapTests()
registerKeyScenarioTests()
registerModifierTests()
registerCompositionTests()
registerStaleTests()
registerSecureInputTests()
registerSessionTests()
registerRegistryTests()
registerCandidateClickTests()
registerMenuTests()
registerIndicatorTests()
registerContextTests()
registerNextWordsTests()
registerWordEditingTests()
registerAuxDirectTests()
registerTypingCodesTests()
#if HAS_LOCAL_TESTS
// test/mac/ime/*.swift: local, git-ignored tests (see build_and_test.sh).
registerLocalTests()
#endif
exit(TestKit.run())
