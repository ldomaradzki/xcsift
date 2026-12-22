import XCTest

@testable import XCSiftCore

final class LineParserTests: XCTestCase {

    func testXcbeautifyInitializerFunctionReferenceRemainsSourceCompatible() {
        let factory: (Bool) -> LineParser = LineParser.init(xcbeautify:)

        _ = factory(false)
    }

    // MARK: - Ignored line

    func testIgnoredLine() {
        var parser = LineParser()
        XCTAssertEqual(parser.feed("note: some note message"), .ignored)
    }

    func testLongNonASCIIDiagnosticStaysWithinTheLineBudget() {
        var parser = LineParser()
        let line = "main.swift:1:1: error: " + String(repeating: "é", count: 3_000)

        guard case .consumed(let event) = parser.feed(line), case .error(let error) = event else {
            return XCTFail("Expected .consumed(.error), got \(parser.feed(line))")
        }
        XCTAssertEqual(error.file, "main.swift")
        XCTAssertEqual(error.message.count, 3_000)
    }

    func testLineLengthLimitUsesUTF8Bytes() {
        var parser = LineParser()
        let padding = String(repeating: "é", count: LineParser.maximumLineBytes / 2)

        XCTAssertEqual(parser.feed("main.swift:1:1: error: " + padding), .ignored)
    }

    // MARK: - Error

    func testError() {
        var parser = LineParser()
        let result = parser.feed("main.swift:10:5: error: use of undeclared identifier 'foo'")
        guard case .consumed(let event) = result, case .error(let error) = event else {
            return XCTFail("Expected .consumed(.error), got \(result)")
        }
        XCTAssertEqual(error.file, "main.swift")
        XCTAssertEqual(error.line, 10)
        XCTAssertEqual(error.message, "use of undeclared identifier 'foo'")
    }

    // MARK: - Warning

    func testWarning() {
        var parser = LineParser()
        let result = parser.feed("Foo.swift:3:1: warning: unused variable 'x'")
        guard case .consumed(let event) = result, case .warning(let warning) = event else {
            return XCTFail("Expected .consumed(.warning), got \(result)")
        }
        XCTAssertEqual(warning.file, "Foo.swift")
        XCTAssertEqual(warning.line, 3)
        XCTAssertEqual(warning.message, "unused variable 'x'")
    }

    func testJSONLikeDiagnosticTextRemainsIgnored() {
        let lines = [
            #"{"message":"Foo.swift:3:1: warning: not a diagnostic"}"#,
            #"  "message" : "Foo.swift:3:1: error: not a diagnostic""#,
            #"payload=\"Foo.swift:3:1: warning: not a diagnostic\""#,
        ]

        for line in lines {
            var parser = LineParser()
            XCTAssertEqual(parser.feed(line), .ignored, "Unexpected diagnostic for: \(line)")
        }
    }

    func testWarningLocationParsingPreservesColonAndMalformedFieldSemantics() {
        let cases: [(String, String?, Int?, Int?, String)] = [
            ("Foo.swift:12: warning: line only", "Foo.swift", 12, nil, "line only"),
            ("Foo.swift:12:3: warning: line and column", "Foo.swift", 12, 3, "line and column"),
            (#"C:\work\Foo.swift:7:2: warning: Windows path"#, #"C:\work\Foo.swift"#, 7, 2, "Windows path"),
            ("scheme:Foo.swift:9:4: warning: colon path", "scheme:Foo.swift", 9, 4, "colon path"),
            ("a::2: warning: empty component", "a:", 2, nil, "empty component"),
            ("Foo.swift:line:x: warning: malformed", "Foo.swift:line:x", nil, nil, "malformed"),
            (":1:2: warning: empty file", "", 1, 2, "empty file"),
            ("路径/Fóo.swift:8:1: warning: 注意", "路径/Fóo.swift", 8, 1, "注意"),
        ]

        for (line, expectedFile, expectedLine, expectedColumn, expectedMessage) in cases {
            var parser = LineParser()
            let result = parser.feed(line)
            guard case .consumed(let event) = result, case .warning(let warning) = event else {
                XCTFail("Expected warning for: \(line)")
                continue
            }
            XCTAssertEqual(warning.file, expectedFile, "Unexpected file for: \(line)")
            XCTAssertEqual(warning.line, expectedLine, "Unexpected line for: \(line)")
            XCTAssertEqual(warning.column, expectedColumn, "Unexpected column for: \(line)")
            XCTAssertEqual(warning.message, expectedMessage, "Unexpected message for: \(line)")
        }
    }

    func testWarningMarkerRequiresExactASCIIBytes() {
        let lines = [
            "Foo.swift:1:1: warning:no space",
            "Foo.swift:1:1: Warning: wrong case",
            "Foo.swift:1:1: warning:\u{301} combining mark before space",
        ]

        for line in lines {
            var parser = LineParser()
            XCTAssertEqual(parser.feed(line), .ignored, "Unexpected warning for: \(line)")
        }
    }

    func testErrorMarkerRequiresExactASCIIBytes() {
        let lines = [
            "Foo.swift:1:1: error:no space",
            "Foo.swift:1:1: Error: wrong case",
            "Foo.swift:1:1: error:\u{301} combining mark before space",
        ]

        for line in lines {
            var parser = LineParser()
            XCTAssertEqual(parser.feed(line), .ignored, "Unexpected error for: \(line)")
        }
    }

    // MARK: - Failed test

    func testFailedTest() {
        var parser = LineParser()
        let result = parser.feed(
            "Test Case '-[MyModule.MyTests testFoo]' failed (0.123 seconds)."
        )
        guard case .consumed(let event) = result, case .testFailed(let failed) = event else {
            return XCTFail("Expected .consumed(.testFailed), got \(result)")
        }
        XCTAssertEqual(failed.test, "-[MyModule.MyTests testFoo]")
    }

    func testFailedTestWithLogGluedToTheDuration() {
        var parser = LineParser()
        let result = parser.feed("Test Case '-[MyModule.MyTests testFoo]' failed (0.020 seconds2026-11-06 (Fig) err")
        guard case .consumed(let event) = result, case .testFailed(let failed) = event else {
            return XCTFail("Expected .consumed(.testFailed), got \(result)")
        }
        XCTAssertNil(failed.duration)
    }

    // MARK: - Passed test

    func testPassedTest() {
        var parser = LineParser()
        let result = parser.feed(
            "Test Case '-[MyModule.MyTests testBar]' passed (0.001 seconds)."
        )
        guard case .consumed(let event) = result, case .testPassed(let name, let duration) = event
        else {
            return XCTFail("Expected .consumed(.testPassed), got \(result)")
        }
        XCTAssertEqual(name, "-[MyModule.MyTests testBar]")
        XCTAssertEqual(duration ?? 0, 0.001, accuracy: 0.0001)
    }

    func testPassedTestWithLogGluedToTheDuration() {
        var parser = LineParser()
        let result = parser.feed("Test Case '-[MyModule.MyTests testBar]' passed (0.020 seconds2026-11-06 (Fig) err")
        guard case .consumed(let event) = result, case .testPassed(_, let duration) = event else {
            return XCTFail("Expected .consumed(.testPassed), got \(result)")
        }
        XCTAssertNil(duration)
    }

    // MARK: - Test started

    func testTestStarted() {
        var parser = LineParser()
        let result = parser.feed("Test Case '-[MyModule.MyTests testBaz]' started.")
        guard case .consumed(let event) = result, case .testStarted(let name) = event else {
            return XCTFail("Expected .consumed(.testStarted), got \(result)")
        }
        XCTAssertEqual(name, "-[MyModule.MyTests testBaz]")
    }

    func testSwiftTestingRunLifecycleIsNotTrackedAsATest() {
        for line in ["◇ Test run started.", "◇ Test run started.\r"] {
            var parser = LineParser()

            XCTAssertEqual(parser.feed(line), .ignored)
            XCTAssertTrue(parser.flush().isEmpty)
        }
    }

    // MARK: - Linker: undefined symbol (3-line sequence)

    func testLinkerUndefinedSymbol() {
        var parser = LineParser()
        XCTAssertEqual(
            parser.feed("Undefined symbols for architecture arm64:"),
            .ignored
        )
        XCTAssertEqual(
            parser.feed("  \"_MissingSymbol\", referenced from:"),
            .ignored
        )
        let result = parser.feed("      objc-class-ref in SomeFile.o")
        guard case .consumed(let event) = result, case .linkerError(let linkerError) = event else {
            return XCTFail("Expected .consumed(.linkerError), got \(result)")
        }
        XCTAssertEqual(linkerError.symbol, "_MissingSymbol")
        XCTAssertEqual(linkerError.architecture, "arm64")
        XCTAssertEqual(linkerError.referencedFrom, "SomeFile.o")
    }

    // MARK: - Linker: duplicate symbol (multi-line)

    func testLinkerDuplicateSymbol() {
        var parser = LineParser()
        XCTAssertEqual(parser.feed("duplicate symbol '_dupVar' in:"), .ignored)
        XCTAssertEqual(parser.feed("    /path/to/FileA.o"), .ignored)
        XCTAssertEqual(parser.feed("    /path/to/FileB.o"), .ignored)
        let result = parser.feed("ld: 1 duplicate symbol for architecture arm64")
        guard case .consumed(let event) = result, case .linkerError(let linkerError) = event else {
            return XCTFail("Expected .consumed(.linkerError), got \(result)")
        }
        XCTAssertEqual(linkerError.symbol, "_dupVar")
        XCTAssertEqual(linkerError.conflictingFiles.count, 2)
    }

    // MARK: - Swift Testing look-ahead: buffering

    func testSwiftTestingBuffering() {
        var parser = LineParser()
        let result = parser.feed(
            "✘ Test \"myTest()\" recorded an issue at Foo.swift:10:1: Expectation failed"
        )
        XCTAssertEqual(result, .buffering)
    }

    func testRecordedIssueCandidateRequiresACharacterBoundary() {
        var parser = LineParser()

        XCTAssertEqual(parser.feed("✘ Test x recorded an issue\u{301}"), .ignored)
        XCTAssertTrue(parser.flush().isEmpty)
    }

    // MARK: - Swift Testing look-ahead: comment appended

    func testSwiftTestingCommentAppended() {
        var parser = LineParser()
        _ = parser.feed(
            "✘ Test \"myTest()\" recorded an issue at Foo.swift:10:1: Expectation failed"
        )
        let result = parser.feed("↳ Custom failure reason")
        guard case .consumed(let event) = result, case .testFailed(let failed) = event else {
            return XCTFail("Expected .consumed(.testFailed), got \(result)")
        }
        XCTAssert(
            failed.message.contains("Custom failure reason"),
            "Expected comment in message, got: \(failed.message)"
        )
    }

    // MARK: - Swift Testing look-ahead: no comment, unrelated line

    func testSwiftTestingNoComment() {
        var parser = LineParser()
        // First feed: buffering
        let r1 = parser.feed(
            "✘ Test \"myTest()\" recorded an issue at Foo.swift:10:1: Expectation failed"
        )
        XCTAssertEqual(r1, .buffering)

        // Second feed (error line): emits testFailed from buffer
        let r2 = parser.feed("other.swift:5:1: error: something broke")
        guard case .consumed(let e2) = r2, case .testFailed = e2 else {
            return XCTFail("Expected .consumed(.testFailed) from flushed buffer, got \(r2)")
        }

        // Third feed: should return the overflow error event
        let r3 = parser.feed("note: irrelevant")
        guard case .consumed(let e3) = r3, case .error = e3 else {
            return XCTFail("Expected .consumed(.error) from pendingEvent, got \(r3)")
        }
    }

    // MARK: - flush drains pending buffer

    func testFlushDrainsBuffer() {
        var parser = LineParser()
        _ = parser.feed(
            "✘ Test \"myTest()\" recorded an issue at Foo.swift:10:1: Expectation failed"
        )
        let events = parser.flush()
        XCTAssertEqual(events.count, 1)
        guard case .testFailed(let failed) = events[0] else {
            return XCTFail("Expected .testFailed, got \(events[0])")
        }
        XCTAssertFalse(failed.message.contains(":"), "No comment should be in message")
    }

    // MARK: - Build time

    func testBuildTime() {
        var parser = LineParser()
        let result = parser.feed("** BUILD SUCCEEDED ** [12.345 seconds]")
        guard case .consumed(let event) = result, case .buildTime(let buildTime) = event else {
            return XCTFail("Expected .consumed(.buildTime), got \(result)")
        }
        XCTAssertEqual(buildTime, "12.345 seconds")
    }

    // MARK: - Test run failed

    func testTestRunFailed() {
        var parser = LineParser()
        let result = parser.feed("** TEST FAILED **")
        guard case .consumed(let event) = result, case .testRunFailed = event else {
            return XCTFail("Expected .consumed(.testRunFailed), got \(result)")
        }
    }

    // MARK: - Terminal markers

    func testSawSuccessMarker() {
        for marker in ["** BUILD SUCCEEDED **", "** TEST SUCCEEDED **", "Build complete!", "Build succeeded in 1.2s"] {
            var parser = LineParser()
            _ = parser.feed(marker)
            XCTAssertTrue(parser.sawSuccessMarker, "Expected success marker for \(marker)")
            XCTAssertFalse(parser.sawFailureMarker, "Unexpected failure marker for \(marker)")
        }
    }

    func testSawFailureMarker() {
        // `** TEST FAILED **` is absent on purpose: it arrives as .testRunFailed instead.
        for marker in ["** BUILD FAILED **", "** ARCHIVE FAILED **", "Build failed after 1.2s"] {
            var parser = LineParser()
            _ = parser.feed(marker)
            XCTAssertTrue(parser.sawFailureMarker, "Expected failure marker for \(marker)")
            XCTAssertFalse(parser.sawSuccessMarker, "Unexpected success marker for \(marker)")
        }
    }

    func testNoTerminalMarker() {
        var parser = LineParser()
        _ = parser.feed("CompileSwiftSources normal arm64")
        XCTAssertFalse(parser.sawSuccessMarker)
        XCTAssertFalse(parser.sawFailureMarker)
    }

    // MARK: - Build phase

    func testBuildPhase() {
        var parser = LineParser()
        let result = parser.feed(
            "CompileSwiftSources /some/path (in target 'MyApp' from project 'MyProject')"
        )
        guard case .consumed(let event) = result, case .buildPhase(let target, let phase) = event
        else {
            return XCTFail("Expected .consumed(.buildPhase), got \(result)")
        }
        XCTAssertEqual(target, "MyApp")
        XCTAssertEqual(phase, "CompileSwiftSources")
    }

    func testBuildPhaseParsingCanBeDisabled() {
        var parser = LineParser(parseBuildInfo: false)

        let result = parser.feed(
            "CompileSwiftSources /some/path (in target 'MyApp' from project 'MyProject')"
        )

        XCTAssertEqual(result, .ignored)
    }

    func testDisablingBuildInfoDoesNotDiscardDiagnosticOnBuildPhaseLine() {
        var parser = LineParser(parseBuildInfo: false)

        let result = parser.feed(
            "CompileSwiftSources /tmp/Foo.swift:1:2: warning: diagnostic on phase line"
        )

        guard case .consumed(let event) = result, case .warning(let warning) = event else {
            return XCTFail("Expected .consumed(.warning), got \(result)")
        }
        XCTAssertEqual(warning.file, "CompileSwiftSources /tmp/Foo.swift")
        XCTAssertEqual(warning.line, 1)
        XCTAssertEqual(warning.column, 2)
        XCTAssertEqual(warning.message, "diagnostic on phase line")
    }

    // MARK: - Executable

    func testExecutable() {
        var parser = LineParser()
        let result = parser.feed(
            "RegisterWithLaunchServices /path/to/MyApp.app (in target 'MyApp' from project 'MyProject')"
        )
        guard case .consumed(let event) = result, case .executable(let executable) = event else {
            return XCTFail("Expected .consumed(.executable), got \(result)")
        }
        XCTAssertEqual(executable.name, "MyApp.app")
        XCTAssertEqual(executable.target, "MyApp")
    }

    // MARK: - Crash detection

    func testCrashDetection() {
        var parser = LineParser()
        _ = parser.feed("Test Case '-[MyModule.MyTests testCrashing]' started.")
        _ = parser.feed("Exited with signal code 11")
        let result = parser.feed("Restarting after unexpected exit, crash, or test timeout in")
        guard case .consumed(let event) = result, case .testFailed(let failed) = event else {
            return XCTFail("Expected .consumed(.testFailed) on crash confirmation, got \(result)")
        }
        XCTAssert(failed.message.contains("signal 11"), "Expected signal code in message, got: \(failed.message)")
    }

    // MARK: - flush emits synthetic testFailed for in-flight test on TEST FAILED without crash confirmation

    func testFlushEmitsCrashForInFlightTestOnTestRunFailed() {
        var parser = LineParser()
        _ = parser.feed("Test Case '-[MyModule.MyTests testCrashing]' started.")
        _ = parser.feed("** TEST FAILED **")
        let events = parser.flush()
        let failedEvents = events.compactMap { event -> FailedTest? in
            if case .testFailed(let failed) = event { return failed }
            return nil
        }
        XCTAssertEqual(failedEvents.count, 1)
        XCTAssertEqual(failedEvents[0].test, "-[MyModule.MyTests testCrashing]")
        XCTAssertEqual(failedEvents[0].message, "Test did not complete (possible crash or timeout)")
    }

    func testFlushEmitsCrashForInFlightTestOnTestExecuteFailed() {
        var parser = LineParser()
        _ = parser.feed("Test Case '-[MyModule.MyTests testCrashing]' started.")
        _ = parser.feed("** TEST EXECUTE FAILED **")
        let events = parser.flush()
        let failedEvents = events.compactMap { event -> FailedTest? in
            if case .testFailed(let failed) = event { return failed }
            return nil
        }
        XCTAssertEqual(failedEvents.count, 1)
        XCTAssertEqual(failedEvents.first?.test, "-[MyModule.MyTests testCrashing]")
    }

    // MARK: - No phantom testFailed after last test passes then TEST FAILED fires (issue #52 variant)

    func testNoPhantomFailureAfterPassedLastTest() {
        var parser = LineParser()
        _ = parser.feed("Test Case '-[MyModule.MyTests testLast]' started.")
        _ = parser.feed("Test Case '-[MyModule.MyTests testLast]' passed (0.001 seconds).")
        _ = parser.feed("** TEST FAILED **")
        let events = parser.flush()
        let failed = events.compactMap { event -> FailedTest? in
            if case .testFailed(let f) = event { return f }
            return nil
        }
        XCTAssertTrue(
            failed.isEmpty,
            "Expected no phantom testFailed, got: \(failed.map(\.test))"
        )
    }

    // MARK: - No phantom testFailed for Swift Testing tests that finished before TEST FAILED

    func testNoPhantomFailureAfterSwiftTestingTestsFinish() {
        // Swift Testing starts tests in parallel, so the last one started can pass while another fails.
        let input = """
            ◇ Test leaks() started.
            ◇ Test tidiesUp() started.
            ✔ Test tidiesUp() passed after 0.160 seconds.
            ✘ Test leaks() recorded an issue at LeakTests.swift:12:9: Expectation failed: weakObject == nil
            ✘ Test leaks() failed after 0.972 seconds with 1 issue.
            ✘ Test run with 2 tests in 1 suite failed after 0.972 seconds with 1 issue.

            Failing tests:
            \tLeakTests.leaks()

            ** TEST FAILED **
            """

        let result = OutputParser().parse(input: input)

        XCTAssertEqual(result.summary.passedTests, 1)
        XCTAssertEqual(result.summary.failedTests, 1)
        XCTAssertEqual(result.failedTests.map(\.test), ["leaks()"])
    }

    // MARK: - Consecutive recordedIssue lines do not drop the second event

    func testConsecutiveRecordedIssueLines() {
        var parser = LineParser()
        let issue1 = "✘ Test \"testA()\" recorded an issue at Foo.swift:10:1: Expectation failed"
        let issue2 = "✘ Test \"testB()\" recorded an issue at Bar.swift:20:1: Expectation failed"

        let r1 = parser.feed(issue1)
        XCTAssertEqual(r1, .buffering)

        // issue2 is an unrelated line — buffer should flush issue1, queue issue2
        let r2 = parser.feed(issue2)
        guard case .consumed(let e2) = r2, case .testFailed(let t2) = e2 else {
            return XCTFail("Expected .consumed(.testFailed) for issue1, got \(r2)")
        }
        XCTAssert(t2.test.contains("testA"), "Expected testA from flushed buffer, got: \(t2.test)")

        // issue2 is now buffered — feed an unrelated line to flush it
        let r3 = parser.feed("note: unrelated")
        guard case .consumed(let e3) = r3, case .testFailed(let t3) = e3 else {
            return XCTFail("Expected .consumed(.testFailed) for issue2, got \(r3)")
        }
        XCTAssert(t3.test.contains("testB"), "Expected testB from flushed buffer, got: \(t3.test)")
    }

    // MARK: - Regression: OutputParser still produces same results

    func testOutputParserRegression() throws {
        let fixtureURL = Bundle.module.url(forResource: "build", withExtension: "txt")!
        let input = try String(contentsOf: fixtureURL, encoding: .utf8)
        let result = OutputParser().parse(input: input)
        // The fixture is a successful build — basic sanity
        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.errors, 0)
    }

    // MARK: - XCTest suite totals

    func testEachXCTestSuiteReportsItsOwnFailedTests() {
        var parser = LineParser()
        let log = """
            Test Suite 'All tests' started at 2026-10-29 08:24:16.060.
            Test Suite 'ATests.xctest' started at 2026-10-29 08:24:16.060.
            Test Suite 'A1' started at 2026-10-29 08:24:16.060.
            Test Case '-[ATests.A1 testOne]' failed (0.002 seconds).
            Test Case '-[ATests.A1 testTwo]' failed (0.002 seconds).
            Test Suite 'A1' failed at 2026-10-29 08:24:16.064.
            \t Executed 2 tests, with 2 failures (0 unexpected) in 0.003 (0.004) seconds
            Test Suite 'A2' started at 2026-10-29 08:24:16.064.
            Test Case '-[ATests.A2 testThreeFailures]' failed (0.002 seconds).
            Test Suite 'A2' failed at 2026-10-29 08:24:16.065.
            \t Executed 1 test, with 3 failures (0 unexpected) in 0.003 (0.004) seconds
            Test Suite 'ATests.xctest' failed at 2026-10-29 08:24:16.065.
            \t Executed 3 tests, with 5 failures (0 unexpected) in 0.006 (0.008) seconds
            Test Suite 'BTests.xctest' started at 2026-10-29 08:24:16.066.
            Test Suite 'B' started at 2026-10-29 08:24:16.066.
            Test Case '-[BTests.B testTwoFailures]' failed (0.002 seconds).
            Test Suite 'B' failed at 2026-10-29 08:24:16.067.
            \t Executed 1 test, with 2 failures (0 unexpected) in 0.003 (0.004) seconds
            Test Suite 'BTests.xctest' failed at 2026-10-29 08:24:16.067.
            \t Executed 1 test, with 2 failures (0 unexpected) in 0.003 (0.004) seconds
            Test Suite 'All tests' failed at 2026-10-29 08:24:16.067.
            \t Executed 4 tests, with 7 failures (0 unexpected) in 0.009 (0.012) seconds
            """

        var totals: [String] = []
        for line in log.split(separator: "\n") {
            if case .consumed(.testSuiteCompleted(let suiteName, let executed, let failed, _)) = parser.feed(
                String(line)
            ) {
                totals.append("\(suiteName): \(failed) of \(executed)")
            }
        }

        XCTAssertEqual(
            totals,
            [
                "A1: 2 of 2", "A2: 1 of 1", "ATests.xctest: 3 of 3", "B: 1 of 1", "BTests.xctest: 1 of 1",
                "All tests: 4 of 4",
            ]
        )
    }
}

// MARK: - Equatable conformances for test assertions

extension BuildError: Equatable {
    public static func == (lhs: BuildError, rhs: BuildError) -> Bool {
        lhs.file == rhs.file && lhs.line == rhs.line && lhs.message == rhs.message
            && lhs.column == rhs.column
    }
}

extension BuildWarning: Equatable {
    public static func == (lhs: BuildWarning, rhs: BuildWarning) -> Bool {
        lhs.file == rhs.file && lhs.line == rhs.line && lhs.message == rhs.message
            && lhs.type == rhs.type
    }
}

extension FailedTest: Equatable {
    public static func == (lhs: FailedTest, rhs: FailedTest) -> Bool {
        lhs.test == rhs.test && lhs.message == rhs.message && lhs.file == rhs.file
            && lhs.line == rhs.line && lhs.duration == rhs.duration
    }
}

extension LinkerError: Equatable {
    public static func == (lhs: LinkerError, rhs: LinkerError) -> Bool {
        lhs.symbol == rhs.symbol && lhs.architecture == rhs.architecture
            && lhs.referencedFrom == rhs.referencedFrom && lhs.message == rhs.message
            && lhs.conflictingFiles == rhs.conflictingFiles
    }
}

extension Executable: Equatable {
    public static func == (lhs: Executable, rhs: Executable) -> Bool {
        lhs.path == rhs.path && lhs.name == rhs.name && lhs.target == rhs.target
    }
}

extension ParseEvent: Equatable {
    public static func == (lhs: ParseEvent, rhs: ParseEvent) -> Bool {
        switch (lhs, rhs) {
        case (.error(let lhsVal), .error(let rhsVal)): return lhsVal == rhsVal
        case (.warning(let lhsVal), .warning(let rhsVal)): return lhsVal == rhsVal
        case (.linkerError(let lhsVal), .linkerError(let rhsVal)): return lhsVal == rhsVal
        case (.testStarted(let lhsVal), .testStarted(let rhsVal)): return lhsVal == rhsVal
        case (.testPassed(let an, let ad), .testPassed(let bn, let bd)): return an == bn && ad == bd
        case (.testFailed(let lhsVal), .testFailed(let rhsVal)): return lhsVal == rhsVal
        case (.testSuiteCompleted(let an, let ae, let af, let ad), .testSuiteCompleted(let bn, let be, let bf, let bd)):
            return an == bn && ae == be && af == bf && ad == bd
        case (.swiftTestingCompleted(let ae, let af, let ad), .swiftTestingCompleted(let be, let bf, let bd)):
            return ae == be && af == bf && ad == bd
        case (.parallelTestScheduled(let ai, let at), .parallelTestScheduled(let bi, let bt)):
            return ai == bi && at == bt
        case (.buildTime(let lhsVal), .buildTime(let rhsVal)): return lhsVal == rhsVal
        case (.testRunFailed, .testRunFailed): return true
        case (.buildPhase(let at, let ap), .buildPhase(let bt, let bp)): return at == bt && ap == bp
        case (.targetCompleted(let an, let ad), .targetCompleted(let bn, let bd)): return an == bn && ad == bd
        case (.targetDependency(let at, let ad), .targetDependency(let bt, let bd)): return at == bt && ad == bd
        case (.targetDiscovered(let lhsVal), .targetDiscovered(let rhsVal)): return lhsVal == rhsVal
        case (.executable(let lhsVal), .executable(let rhsVal)): return lhsVal == rhsVal
        default: return false
        }
    }
}

extension LineResult: Equatable {
    public static func == (lhs: LineResult, rhs: LineResult) -> Bool {
        switch (lhs, rhs) {
        case (.buffering, .buffering): return true
        case (.ignored, .ignored): return true
        case (.consumed(let lhsVal), .consumed(let rhsVal)): return lhsVal == rhsVal
        default: return false
        }
    }
}
