// MARK: - xcodebuild/SPM Parsing Constants

/// String constants for raw xcodebuild and SPM output patterns.
/// Extracted from inline literals to reduce duplication and improve discoverability.
enum XcodebuildSymbols {
    // Diagnostic format patterns (used in parseError/parseWarning)
    static let errorFormat = ": error: "
    static let warningFormat = ": warning: "
    static let noteFormat = ": note: "
    /// clang's form for an error it cannot recover from, such as a missing header:
    /// `<file>:<line>:<column>: fatal error: 'Missing.h' file not found`.
    static let compilerFatalErrorFormat = ": fatal error: "
    /// The Swift runtime's form for a crash, with a capital F and no column.
    static let fatalErrorFormat = ": Fatal error: "
    static let fatalErrorSuffix = ": Fatal error"

    // Runtime log noise (os_log/NSLog output that embeds `: error:`/`: warning:` but is not a diagnostic)
    static let coreDataLogPrefix = "CoreData: "

    // Fast-path filter keywords
    static let errorKeyword = "error:"
    static let warningKeyword = "warning:"
    static let noteKeyword = "note:"
    static let fatalErrorKeyword = "Fatal error"
    static let passedKeyword = "passed"
    static let skippedKeyword = " skipped"
    static let failedKeyword = "failed"
    static let startedSuffix = "' started"
    static let recordedIssue = "recorded an issue"
    static let signalCode = "signal code "
    static let restartingAfter = "Restarting after"

    // Test patterns
    static let testCasePrefix = "Test Case '"
    static let testCaseLowerPrefix = "Test case '"  // parallel testing format
    static let testPassedSuffix = "' passed ("
    static let testFailedSuffix = "' failed ("
    static let testPassedOnSuffix = "' passed on '"
    static let testFailedOnSuffix = "' failed on '"
    /// Xcode's console log restates a test failure as `<file>:test failure:<message>`, without the
    /// test's name — a rendering of a failure the transcript also reports in full elsewhere.
    static let testFailureRestatement = ":test failure:"
    /// Stands in for the test a failure could not be attributed to.
    static let unnamedTestFailure = "Test assertion"
    /// `<file>:<line>: error: -[<Class> <test>] : <message>`: how XCTest reports any failure in a
    /// test, whether an assertion, `XCTFail`, `XCTUnwrap`, a thrown error or an unmet expectation.
    static let xctestFailureFormat = ": error: -["
    static let xctestFailureMessageSeparator = "] : "
    /// XCTest's own log line about `XCTExpectFailure`, for example
    /// `XCTExpectFailure: matcher accepted Assertion Failure at T.swift:7: XCTAssertTrue failed`.
    static let expectFailureLogPrefix = "XCTExpectFailure: "
    /// `<file>:<line>: Expected failure in -[<test>]: <message>`, a failure that `XCTExpectFailure`
    /// absorbed. The test still passes. An unmet strict expectation is a real failure, and XCTest
    /// reports it as `error: … : Expected failure '<reason>' but none recorded`.
    static let expectedFailureMarker = ": Expected failure in "
    static let testSuitePrefix = "Test Suite '"
    static let testSuiteLowerPrefix = "Test suite '"
    static let testSuiteStartedSuffix = "' started"
    static let testSuitePassedMarker = " passed"
    static let testSuiteFailedMarker = " failed"

    // Swift Testing symbols (macOS Private Use Area + Linux fallback)
    static let swiftTestingPass = "✓"
    /// Xcode's own console transcript writes the heavy check, not the light one the terminal uses.
    static let swiftTestingPassHeavy = "✔"
    static let swiftTestingFail = "✘"
    static let swiftTestingStartedPrefix = "◇ Test "
    static let swiftTestingRunStarted = "◇ Test run started."
    static let swiftTestingAliasPrefix = " (aka '"
    static let swiftTestingAliasSuffix = "')"
    static let swiftTestingFunctionNameSuffix = ") "
    static let swiftTestingArgumentsPrefix = " with "
    static let swiftTestingArgument = " argument"
    static let swiftTestingSourceLocationPrefix = " at "
    // `◇ Test case passing 1 argument n → 1 to allPass(n:) started.` — one case of a parameterized test
    static let swiftTestingCasePrefix = "case passing "
    static let swiftTestingExpectationFailed = "Expectation failed"
    // `↳ a == b → false` — the expansion of a failed expectation's expression, after its comments
    static let swiftTestingExpansionArrow = " → "
    static let emojiError = "❌"
    // U+100135 (macOS PUA) / U+21B3 (Linux) — carries #expect custom comment on the line after recorded-issue
    static let swiftTestingDetailsPrefix = "􀄵"
    static let swiftTestingDetailsPrefixFallback = "↳"

    // Build status — xcodebuild ends every operation with `** <PHASE> SUCCEEDED/FAILED **`
    // (BUILD, TEST, TEST EXECUTE, ARCHIVE, EXPORT, CLEAN, INSTALL, ANALYZE …)
    static let succeededMarkerSuffix = " SUCCEEDED **"
    static let failedMarkerSuffix = " FAILED **"
    // The two keywords below route a line to the status parser. They are wider than the two
    // markers above on purpose: the fast-path filter must not drop a line the parser still reads.
    static let succeededKeyword = "SUCCEEDED"
    static let failedUppercaseKeyword = "FAILED"
    static let testFailed = "TEST FAILED"
    static let testExecuteFailed = "TEST EXECUTE FAILED"
    static let buildComplete = "Build complete!"
    static let buildSucceededInPrefix = "Build succeeded in "
    static let buildFailedAfterPrefix = "Build failed after "
    static let secondsKeyword = " seconds"

    // `Command <Name> failed with a nonzero exit code` — how Xcode reports any build command that
    // exited non-zero. What the tool printed, if anything, comes just before it.
    static let commandPrefix = "Command "
    static let commandFailedSuffix = " failed with a nonzero exit code"
    // `xcodebuild test` restates the failures that stopped it, indented, under this heading.
    static let testingFailedHeader = "Testing failed:"
    // An error of xcodebuild itself. One that ends in `:` continues on the indented lines after it
    // (`Unable to find a device matching the provided destination specifier:`).
    static let xcodebuildErrorPrefix = "xcodebuild: error: "

    // File extensions
    static let swiftFilePattern = ".swift:"
    static let objectFileExt = ".o"
    static let archiveFileExt = ".a"
    static let appBundleExt = ".app"

    // Linker patterns
    static let undefinedSymbols = "Undefined symbols for architecture "
    static let referencedFrom = "\", referenced from:"
    static let frameworkNotFound = "ld: framework not found "
    static let libraryNotFound = "ld: library not found for "
    static let duplicateSymbolSingle = "duplicate symbol '"
    static let duplicateSymbolDouble = "duplicate symbol \""

    // Executable / target patterns
    static let registerWithLaunchServices = "RegisterWithLaunchServices"
    static let validate = "Validate"
    static let inTarget = "(in target '"

    // Dependency graph
    static let targetPrefix = "Target '"
    static let dependencyOnTarget = "dependency on target '"

    // SPM phases
    static let spmCompiling = "] Compiling "
    static let spmLinking = "] Linking "
}
