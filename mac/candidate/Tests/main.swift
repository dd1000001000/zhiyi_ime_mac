// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

if CommandLine.arguments.count > 1 {
    TestKit.repositoryRoot = CommandLine.arguments[1]
}
registerThemeTests()
registerGlassTests()
registerLayoutTests()
registerExpandedTests()
registerPreeditTests()
registerPlacementTests()
registerScrollTests()
registerSparkleTests()
registerSkinTests()
registerMixedTests()
#if HAS_LOCAL_TESTS
// test/mac/candidate/*.swift: local, git-ignored tests (see build_and_test.sh).
registerLocalTests()
#endif
exit(TestKit.run())
