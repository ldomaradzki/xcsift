import XCTest
import XCSiftCore

/// Tests for basic parsing functionality: errors, warnings, tests, and build output
final class ParsingTests: XCTestCase {
    func testParseError() {
        let parser = OutputParser()
        let input = """
            main.swift:15:5: error: use of undeclared identifier 'unknown'
            unknown = 5
            ^
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.errors, 1)
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].file, "main.swift")
        XCTAssertEqual(result.errors[0].line, 15)
        XCTAssertEqual(result.errors[0].message, "use of undeclared identifier 'unknown'")
    }

    func testParseSuccessfulBuild() {
        let parser = OutputParser()
        let input = """
            Building for debugging...
            Build complete!
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.errors, 0)
        XCTAssertEqual(result.summary.failedTests, 0)
        XCTAssertNil(result.summary.passedTests)
    }

    func testFailingTest() {
        let parser = OutputParser()
        let input = """
            Test Case 'LoginTests.testInvalidCredentials' failed (0.045 seconds).
            XCTAssertEqual failed: Expected valid login
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.failedTests, 2)
        XCTAssertEqual(result.failedTests.count, 2)
        XCTAssertNil(result.summary.passedTests)
        XCTAssertEqual(result.failedTests[0].test, "LoginTests.testInvalidCredentials")
        XCTAssertEqual(result.failedTests[1].test, "Test assertion")
    }

    func testMultipleErrors() {
        let parser = OutputParser()
        let input = """
            UserService.swift:45:12: error: cannot find 'invalidFunction' in scope
            NetworkManager.swift:23:5: error: use of undeclared identifier 'unknownVariable'
            AppDelegate.swift:67:8: warning: unused variable 'config'
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.errors, 2)
        XCTAssertEqual(result.errors.count, 2)
        XCTAssertNil(result.summary.passedTests)
    }

    func testInvalidAssertion() {
        let line = "XCTAssertTrue failed - Connection should be established"
        let parser = OutputParser()
        let result = parser.parse(input: line)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.failedTests, 1)
        XCTAssertNil(result.summary.passedTests)
        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertEqual(result.failedTests[0].test, "Test assertion")
        XCTAssertEqual(result.failedTests[0].message, line.trimmingCharacters(in: .whitespaces))
    }

    func testWrongFileReference() {
        let parser = OutputParser()
        let input = """
            NonexistentFile.swift:999:1: error: file not found
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.errors, 1)
        XCTAssertNil(result.summary.passedTests)
        XCTAssertEqual(result.errors[0].file, "NonexistentFile.swift")
        XCTAssertEqual(result.errors[0].line, 999)
        XCTAssertEqual(result.errors[0].message, "file not found")
    }

    func testBuildTimeExtraction() {
        let parser = OutputParser()
        let input = """
            Building for debugging...
            Build failed after 5.7 seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.buildTime, "5.7 seconds")
        XCTAssertNil(result.summary.passedTests)
    }

    func testParseCompileError() {
        let parser = OutputParser()
        let input = """
            UserManager.swift:42:10: error: cannot find 'undefinedVariable' in scope
            print(undefinedVariable)
            ^
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.errors, 1)
        XCTAssertNil(result.summary.passedTests)
        XCTAssertEqual(result.errors[0].file, "UserManager.swift")
        XCTAssertEqual(result.errors[0].line, 42)
        XCTAssertEqual(result.errors[0].message, "cannot find 'undefinedVariable' in scope")
    }

    func testPassedTestCountFromExecutedSummary() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testExample' passed (0.001 seconds).
            Executed 5 tests, with 0 failures (0 unexpected) in 5.017 (5.020) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.passedTests, 5)
        XCTAssertEqual(result.summary.failedTests, 0)
        XCTAssertEqual(result.summary.testTime, "5.017s")
    }

    func testPassedTestCountFromPassLineOnly() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testExample' passed (0.001 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.passedTests, 1)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    /// Tests that XCTest and Swift Testing counts are aggregated correctly
    /// Regression test for issue where only Swift Testing count was reported
    func testCombinedXCTestAndSwiftTestingCounts() {
        let parser = OutputParser()
        // Simulates output from `swift test` with both XCTest and Swift Testing tests
        let input = """
            Test Suite 'All tests' started at 2024-01-01 12:00:00.000.
            Test Suite 'MyPackageTests.xctest' started at 2024-01-01 12:00:00.001.
            Test Suite 'MyXCTests' started at 2024-01-01 12:00:00.002.
            Test Case '-[MyPackageTests.MyXCTests testExample1]' started.
            Test Case '-[MyPackageTests.MyXCTests testExample1]' passed (0.001 seconds).
            Test Case '-[MyPackageTests.MyXCTests testExample2]' started.
            Test Case '-[MyPackageTests.MyXCTests testExample2]' passed (0.001 seconds).
            Test Suite 'MyXCTests' passed at 2024-01-01 12:00:00.003.
            Test Suite 'MyPackageTests.xctest' passed at 2024-01-01 12:00:00.004.
            Test Suite 'All tests' passed at 2024-01-01 12:00:00.005.
            Executed 1624 tests, with 0 failures (0 unexpected) in 2.728 (2.768) seconds
            􀟈  Test run started.
            ✓ Test "SwiftTest1" passed after 0.001 seconds.
            ✓ Test "SwiftTest2" passed after 0.001 seconds.
            ✓ Test "SwiftTest3" passed after 0.001 seconds.
            􁁛  Test run with 82 tests in 7 suites passed after 0.166 seconds.
            """

        let result = parser.parse(input: input)

        // Should aggregate both XCTest (1624) and Swift Testing (82) counts
        XCTAssertEqual(result.summary.passedTests, 1624 + 82)
        XCTAssertEqual(result.summary.failedTests, 0)
        XCTAssertEqual(result.status, "success")
    }

    /// Tests combined counts when both XCTest and Swift Testing have failures
    func testCombinedXCTestAndSwiftTestingWithFailures() {
        let parser = OutputParser()
        let input = """
            Executed 100 tests, with 2 failures (2 unexpected) in 1.5 (1.6) seconds
            ✘ Test run with 3 tests failed, 7 tests passed after 0.5 seconds.
            """

        let result = parser.parse(input: input)

        // XCTest: 100 total, 2 failed = 98 passed
        // Swift Testing: 3 failed + 7 passed = 10 total
        // Combined: 100 + 10 = 110 total, 2 + 3 = 5 failed, 110 - 5 = 105 passed
        XCTAssertEqual(result.summary.passedTests, 105)
        XCTAssertEqual(result.summary.failedTests, 5)
    }

    /// Tests combined counts with Swift Testing parallel output + XCTest
    /// Parallel output uses [N/M] Testing format which sets parallelTestsTotalCount
    func testCombinedParallelSwiftTestingAndXCTest() {
        let parser = OutputParser()
        let input = """
            Executed 50 tests, with 0 failures (0 unexpected) in 1.0 (1.1) seconds
            [1/20] Testing MyModule.TestClass/testMethod1
            [2/20] Testing MyModule.TestClass/testMethod2
            [20/20] Testing MyModule.TestClass/testMethod20
            ✓ Test "testMethod1" passed after 0.001 seconds.
            􁁛  Test run with 20 tests in 3 suites passed after 0.5 seconds.
            """

        let result = parser.parse(input: input)

        // XCTest: 50 tests from summary line
        // Swift Testing: 20 tests from parallel count (not summary, which would also be 20)
        // Combined: 50 + 20 = 70 passed, 0 failed
        XCTAssertEqual(result.summary.passedTests, 70)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    func testSwiftTestingPassedTestsAreAccumulatedAcrossMultipleRuns() {
        let parser = OutputParser()
        let input = #"""
            Test Suite 'All tests' started at 2026-04-05 21:46:30.868.
            Test Suite 'All tests' passed at 2026-04-05 21:46:30.869.
                 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.000) seconds
            􁁛 Test run with 20 tests in 8 suites passed after 0.064 seconds.
            Test Suite 'All tests' started at 2026-04-05 21:46:31.452.
            Test Suite 'All tests' passed at 2026-04-05 21:46:31.452.
                 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.000) seconds
            􁁛 Test run with 2 tests in 1 suite passed after 0.241 seconds.
            Test Suite 'All tests' started at 2026-04-05 21:46:32.179.
            Test Suite 'All tests' passed at 2026-04-05 21:46:32.179.
                 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.000) seconds
            􁁛 Test run with 14 tests in 8 suites passed after 0.016 seconds.
            ** TEST SUCCEEDED **
            """#

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.passedTests, 36)
        XCTAssertEqual(result.summary.failedTests, 0)
        XCTAssertEqual(result.status, "success")
    }

    func testXCTestPassedTestsAreAccumulatedAcrossBundles() {
        let parser = OutputParser()
        let input = """
            Test Suite 'UnitTests.xctest' passed at 2026-01-15 12:00:00.001.
            Executed 2 tests, with 0 failures in 0.100 seconds
            Test Suite 'UITests.xctest' passed at 2026-01-15 12:00:00.002.
            Executed 3 tests, with 0 failures in 0.200 seconds
            ** TEST SUCCEEDED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.passedTests, 5)
        XCTAssertEqual(result.summary.failedTests, 0)
        XCTAssertEqual(result.status, "success")
    }

    func testNestedXCTestSuiteSummaryDoesNotDoubleCountBundleTotals() {
        let parser = OutputParser()
        let input = """
            Test Suite 'FeatureTests' passed at 2026-01-15 12:00:00.001.
            Executed 2 tests, with 0 failures in 0.100 seconds
            Test Suite 'MyPackageTests.xctest' passed at 2026-01-15 12:00:00.002.
            Executed 2 tests, with 0 failures in 0.100 seconds
            ** TEST SUCCEEDED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.passedTests, 2)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    /// Issue #83: `swift test --filter` prints the same totals for the nested suite, the `.xctest`
    /// bundle and the `Selected tests` wrapper. Only one of them may count.
    func testSelectedTestsWrapperDoesNotDoubleCountBundleTotals() {
        let parser = OutputParser()
        let input = """
            Test Suite 'Selected tests' started at 2026-08-18 11:16:21.129.
            Test Suite 'xcsiftPackageTests.xctest' started at 2026-08-18 11:16:21.130.
            Test Suite 'PluginFilesTests' started at 2026-08-18 11:16:21.130.
            Test Suite 'PluginFilesTests' passed at 2026-08-18 11:16:21.132.
                 Executed 4 tests, with 0 failures (0 unexpected) in 0.002 (0.002) seconds
            Test Suite 'xcsiftPackageTests.xctest' passed at 2026-08-18 11:16:21.132.
                 Executed 4 tests, with 0 failures (0 unexpected) in 0.002 (0.002) seconds
            Test Suite 'Selected tests' passed at 2026-08-18 11:16:21.132.
                 Executed 4 tests, with 0 failures (0 unexpected) in 0.002 (0.003) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.passedTests, 4)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    /// Issue #83: the wrapper repeats the failure count too, so a filtered run with failures
    /// must not report more failures than XCTest ran.
    func testSelectedTestsWrapperDoesNotDoubleCountFailures() {
        let parser = OutputParser()
        let input = """
            Test Suite 'FeatureTests' failed at 2026-08-18 11:16:21.132.
                 Executed 4 tests, with 1 failure (0 unexpected) in 0.002 (0.002) seconds
            Test Suite 'MyPackageTests.xctest' failed at 2026-08-18 11:16:21.132.
                 Executed 4 tests, with 1 failure (0 unexpected) in 0.002 (0.002) seconds
            Test Suite 'Selected tests' failed at 2026-08-18 11:16:21.132.
                 Executed 4 tests, with 1 failure (0 unexpected) in 0.002 (0.003) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.failedTests, 1)
        XCTAssertEqual(result.summary.passedTests, 3)
    }

    /// Issue #83: every suite level repeats the same duration, so test_time must count one level only.
    func testXCTestSuiteDurationsAreNotDoubleCountedAcrossSuiteLevels() {
        let parser = OutputParser()
        let input = """
            Test Suite 'PluginFilesTests' passed at 2026-08-18 11:16:21.132.
                 Executed 4 tests, with 0 failures (0 unexpected) in 1.500 (1.510) seconds
            Test Suite 'xcsiftPackageTests.xctest' passed at 2026-08-18 11:16:21.132.
                 Executed 4 tests, with 0 failures (0 unexpected) in 1.500 (1.510) seconds
            Test Suite 'Selected tests' passed at 2026-08-18 11:16:21.132.
                 Executed 4 tests, with 0 failures (0 unexpected) in 1.500 (1.520) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.testTime, "1.500s")
    }

    /// Separate bundles hold disjoint tests, so their durations still add up.
    func testXCTestBundleDurationsAccumulateAcrossBundles() {
        let parser = OutputParser()
        let input = """
            Test Suite 'UnitTests.xctest' passed at 2026-01-15 12:00:00.001.
            Executed 2 tests, with 0 failures in 0.100 seconds
            Test Suite 'UITests.xctest' passed at 2026-01-15 12:00:00.002.
            Executed 3 tests, with 0 failures in 0.200 seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.testTime, "0.300s")
        XCTAssertEqual(result.summary.passedTests, 5)
    }

    /// Tests that test_time is accumulated correctly when both XCTest and Swift Testing are present
    /// Regression test for fix where test times are summed across multiple test bundles
    func testCombinedTestTimeAccumulation() {
        let parser = OutputParser()
        let input = """
            Executed 100 tests, with 0 failures (0 unexpected) in 2.500 (2.600) seconds
            􁁛  Test run with 50 tests in 5 suites passed after 1.500 seconds.
            """

        let result = parser.parse(input: input)

        // XCTest: 2.500 seconds + Swift Testing: 1.500 seconds = 4.000 seconds total
        XCTAssertEqual(result.summary.testTime, "4.000s")
        // Also verify counts are correct
        XCTAssertEqual(result.summary.passedTests, 150)
    }

    func testSwiftCompilerVisualErrorLinesAreFiltered() {
        let parser = OutputParser()
        // Swift compiler outputs each error twice:
        // 1. Main error line with file:line:column
        // 2. Visual caret line with pipe and backtick
        // We should only capture the first one
        let input = """
            /Users/test/project/Tests/TestFile.swift:16:34: error: missing argument for parameter 'fragments' in call
             14 |             kind: "class",
             15 |             language: "swift",
             16 |             structuredContent: []
                |                                  `- error: missing argument for parameter 'fragments' in call
             17 |         )
             18 |
            """

        let result = parser.parse(input: input)

        // Should only have 1 error (not 2), and it should have file/line info
        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.errors, 1)
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].file, "/Users/test/project/Tests/TestFile.swift")
        XCTAssertEqual(result.errors[0].line, 16)
        XCTAssertEqual(result.errors[0].message, "missing argument for parameter 'fragments' in call")
    }

    func testLargeRealWorldBuildOutput() throws {
        let parser = OutputParser()

        let fixtureURL = Bundle.module.url(forResource: "build", withExtension: "txt")!
        let input = try String(contentsOf: fixtureURL, encoding: .utf8)

        // This is a large successful build output (2.6MB, 8000+ lines)
        // Test that it parses without hanging and completes in reasonable time
        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.errors, 0)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    func testTruncatedRealWorldBuildIsIncomplete() throws {
        // Real successful build output truncated before its terminal "** BUILD SUCCEEDED **"
        // marker — the OOM / Killed: 9 case. Must not read as success.
        let fixtureURL = Bundle.module.url(forResource: "build", withExtension: "txt")!
        let full = try String(contentsOf: fixtureURL, encoding: .utf8)

        let marker = "** BUILD SUCCEEDED **"
        let markerRange = try XCTUnwrap(full.range(of: marker), "fixture must contain a terminal marker")
        let truncated = String(full[..<markerRange.lowerBound])

        XCTAssertFalse(truncated.contains(marker), "truncated input must drop the success marker")

        let result = OutputParser().parse(input: truncated)

        XCTAssertEqual(result.status, "incomplete")
        XCTAssertEqual(result.summary.errors, 0)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    func testParseWarning() {
        let parser = OutputParser()
        let input = """
            AppDelegate.swift:67:8: warning: unused variable 'config'
            Build complete!
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.warnings, 1)
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertEqual(result.warnings[0].file, "AppDelegate.swift")
        XCTAssertEqual(result.warnings[0].line, 67)
        XCTAssertEqual(result.warnings[0].message, "unused variable 'config'")
    }

    func testParseMultipleWarnings() {
        let parser = OutputParser()
        let input = """
            UserService.swift:45:12: warning: variable 'temp' was never used
            NetworkManager.swift:23:5: warning: initialization of immutable value 'data' was never used
            AppDelegate.swift:67:8: warning: unused variable 'config'
            Build complete!
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.warnings, 3)
        XCTAssertEqual(result.warnings.count, 3)
    }

    func testParseErrorsAndWarnings() {
        let parser = OutputParser()
        let input = """
            UserService.swift:45:12: error: cannot find 'invalidFunction' in scope
            NetworkManager.swift:23:5: warning: variable 'temp' was never used
            AppDelegate.swift:67:8: warning: unused variable 'config'
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.errors, 1)
        XCTAssertEqual(result.summary.warnings, 2)
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.warnings.count, 2)
    }

    // MARK: - Deduplication Tests

    func testParseDuplicateWarnings() {
        let parser = OutputParser()
        let input = """
            /path/to/File.swift:10:5: warning: unused variable 'x'
            /path/to/File.swift:10:5: warning: unused variable 'x'
            /path/to/File.swift:10:5: warning: unused variable 'x'
            /path/to/Other.swift:20:1: warning: different warning
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.warnings, 2)  // Only 2 unique warnings
        XCTAssertEqual(result.warnings.count, 2)
    }

    // MARK: - Runtime Warning Tests

    func testParseSwiftUIEnvironmentWarning() {
        let parser = OutputParser()
        let input =
            "/Users/test/Project/Sources/View.swift:42 Accessing Environment<Bool>'s value outside of being installed on a View. This will always read the default value and will not update."

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.summary.warnings, 1)
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertEqual(result.warnings[0].file, "/Users/test/Project/Sources/View.swift")
        XCTAssertEqual(result.warnings[0].line, 42)
        XCTAssertEqual(result.warnings[0].type, .swiftui)
        XCTAssertTrue(result.warnings[0].message.contains("Accessing Environment"))
    }

    func testParseSwiftUIPublishingChangesWarning() {
        let parser = OutputParser()
        let input =
            "/path/to/ViewModel.swift:100 Publishing changes from background threads is not allowed; make sure to publish values from the main thread."

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.summary.warnings, 1)
        XCTAssertEqual(result.warnings[0].type, .swiftui)
        XCTAssertTrue(result.warnings[0].message.contains("Publishing changes from background"))
    }

    func testParseSwiftUIModifyingStateWarning() {
        let parser = OutputParser()
        let input = "/path/to/View.swift:50 Modifying state during view update, this will cause undefined behavior."

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.summary.warnings, 1)
        XCTAssertEqual(result.warnings[0].type, .swiftui)
    }

    func testParseSwiftUIStateObjectWrappedValueWarning() {
        let parser = OutputParser()
        let input =
            "/path/to/View.swift:30 StateObject's wrappedValue should only be accessed after the property has been installed on a View."

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.summary.warnings, 1)
        XCTAssertEqual(result.warnings[0].type, .swiftui)
        XCTAssertTrue(result.warnings[0].message.contains("StateObject's wrappedValue"))
    }

    func testParseCustomRuntimeWarning() {
        let parser = OutputParser()
        let input = "/path/to/Custom.swift:25 Custom warning from swift-issue-reporting library"

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.summary.warnings, 1)
        XCTAssertEqual(result.warnings[0].file, "/path/to/Custom.swift")
        XCTAssertEqual(result.warnings[0].line, 25)
        XCTAssertEqual(result.warnings[0].type, .runtime)
        XCTAssertEqual(result.warnings[0].message, "Custom warning from swift-issue-reporting library")
    }

    func testCompileWarningHasCompileType() {
        let parser = OutputParser()
        let input = "/path/to/File.swift:10:5: warning: unused variable 'x'"

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.summary.warnings, 1)
        XCTAssertEqual(result.warnings[0].type, .compile)
    }

    func testMixedCompileAndRuntimeWarnings() {
        let parser = OutputParser()
        let input = """
            /path/to/File.swift:10:5: warning: unused variable 'x'
            /path/to/View.swift:42 Accessing Environment<Bool>'s value outside of being installed on a View.
            /path/to/Custom.swift:25 Custom runtime warning message
            """

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.summary.warnings, 3)
        XCTAssertEqual(result.warnings.count, 3)

        // Check types
        let compileWarnings = result.warnings.filter { $0.type == .compile }
        let swiftuiWarnings = result.warnings.filter { $0.type == .swiftui }
        let runtimeWarnings = result.warnings.filter { $0.type == .runtime }

        XCTAssertEqual(compileWarnings.count, 1)
        XCTAssertEqual(swiftuiWarnings.count, 1)
        XCTAssertEqual(runtimeWarnings.count, 1)
    }

    func testRuntimeWarningDeduplication() {
        let parser = OutputParser()
        let input = """
            /path/to/View.swift:42 Accessing Environment<Bool>'s value outside of being installed on a View.
            /path/to/View.swift:42 Accessing Environment<Bool>'s value outside of being installed on a View.
            /path/to/Other.swift:10 Different runtime warning
            """

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.summary.warnings, 2)  // Only 2 unique warnings
        XCTAssertEqual(result.warnings.count, 2)
    }

    func testRuntimeWarningNotParsedForCompileWarningFormat() {
        let parser = OutputParser()
        // This has `: warning:` so should be parsed as compile warning, not runtime
        let input = "/path/to/File.swift:10: warning: some warning message"

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertEqual(result.warnings[0].type, .compile)
    }

    func testRuntimeWarningJSONEncoding() throws {
        let parser = OutputParser()
        let input = "/path/to/View.swift:42 Accessing Environment<Bool>'s value outside of being installed on a View."

        let result = parser.parse(input: input, printWarnings: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(result)
        let json = String(data: data, encoding: .utf8)!

        XCTAssertTrue(json.contains("\"type\":\"swiftui\""))
    }

    func testParseDuplicateErrors() {
        let parser = OutputParser()
        let input = """
            /path/to/File.swift:10:5: error: use of undeclared identifier
            /path/to/File.swift:10:5: error: use of undeclared identifier
            /path/to/Other.swift:20:1: error: different error
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.errors, 2)  // Only 2 unique errors
        XCTAssertEqual(result.errors.count, 2)
    }

    func testParseDuplicateLinkerErrors() {
        let parser = OutputParser()
        let input = """
            Undefined symbols for architecture arm64:
              "_MissingSymbol", referenced from:
                  ViewController.o in main.o
            Undefined symbols for architecture arm64:
              "_MissingSymbol", referenced from:
                  ViewController.o in main.o
            ld: symbol(s) not found for architecture arm64
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.linkerErrors, 1)  // Only 1 unique linker error
        XCTAssertEqual(result.linkerErrors.count, 1)
    }

    func testPrintWarningsFlagFalse() {
        let parser = OutputParser()
        let input = """
            AppDelegate.swift:67:8: warning: unused variable 'config'
            """

        let result = parser.parse(input: input, printWarnings: false)

        XCTAssertEqual(result.summary.warnings, 1)
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertEqual(result.printWarnings, false)

        // Encode to JSON and verify warnings are not included
        let encoder = JSONEncoder()
        let jsonData = try! encoder.encode(result)
        let jsonString = String(data: jsonData, encoding: .utf8)!

        XCTAssertFalse(jsonString.contains("\"warnings\":["))
        XCTAssertTrue(jsonString.contains("\"warnings\":1"))  // Summary should still show count
    }

    func testPrintWarningsFlagTrue() {
        let parser = OutputParser()
        let input = """
            AppDelegate.swift:67:8: warning: unused variable 'config'
            """

        let result = parser.parse(input: input, printWarnings: true)

        XCTAssertEqual(result.summary.warnings, 1)
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertEqual(result.printWarnings, true)

        // Encode to JSON and verify warnings are included
        let encoder = JSONEncoder()
        let jsonData = try! encoder.encode(result)
        let jsonString = String(data: jsonData, encoding: .utf8)!

        XCTAssertTrue(jsonString.contains("\"warnings\":["))
        XCTAssertTrue(jsonString.contains("unused variable"))
    }

    func testSwiftTestingSummaryPassed() {
        let parser = OutputParser()
        let input = """
            ✓ Test "LocaleUrlTag handles deep paths correctly in default locale" passed after 0.022 seconds.
            ✓ Test "LocaleUrlTag generates correct URLs in non-default locale (en)" passed after 0.022 seconds.
            ✓ Test "LocaleUrlTag handles deep paths correctly in non-default locale" passed after 0.023 seconds.
            Test run with 23 tests in 5 suites passed after 0.031 seconds.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.passedTests, 23)
        XCTAssertEqual(result.summary.failedTests, 0)
        XCTAssertEqual(result.summary.testTime, "0.031s")
    }

    func testRealWorldSwiftTestingOutput() throws {
        let parser = OutputParser()

        let fixtureURL = Bundle.module.url(forResource: "swift-testing-output", withExtension: "txt")!
        let input = try String(contentsOf: fixtureURL, encoding: .utf8)

        // This is real Swift Testing output with 23 passed tests
        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.errors, 0)
        XCTAssertEqual(result.summary.failedTests, 0)
        XCTAssertEqual(result.summary.passedTests, 23)
        XCTAssertEqual(result.summary.testTime, "0.031s")
    }

    func testJSONLikeLinesAreFiltered() {
        let parser = OutputParser()
        // This simulates the actual problematic case: Swift compiler warning/note lines
        // with string interpolation patterns that were incorrectly parsed as errors
        let input = """
            /Path/To/File.swift:79:41: warning: string interpolation produces a debug description for an optional value; did you mean to make this explicit?

                return "Encryption error: \\(message)"

                                            ^~~~~~~

            /Path/To/File.swift:79:41: note: use 'String(describing:)' to silence this warning

                return "Encryption error: \\(message)"

                                            ^~~~~~~

                                            String(describing:  )

            /Path/To/File.swift:79:41: note: provide a default value to avoid this warning

                return "Encryption error: \\(message)"

                                            ^~~~~~~

                                                    ?? <#default value#>
            Build complete!
            """

        let result = parser.parse(input: input)

        // Should parse the warning correctly, but NOT parse the note lines as errors
        // The note lines contain \\(message) pattern which shouldn't be treated as error messages
        XCTAssertEqual(result.status, "success")  // No actual errors, just warnings
        XCTAssertEqual(result.summary.errors, 0)
        XCTAssertEqual(result.summary.warnings, 1)  // Should parse the warning
        XCTAssertEqual(result.errors.count, 0)
    }

    func testJSONLikeLinesWithActualErrors() {
        let parser = OutputParser()
        // Mix of compiler note lines (with interpolation patterns) and actual errors
        // Should only parse the real errors, not the note lines
        let input = """
            /Path/To/File.swift:79:41: note: use 'String(describing:)' to silence this warning
                return "Encryption error: \\(message)"
                                            ^~~~~~~
            main.swift:15:5: error: use of undeclared identifier 'unknown'
            """

        let result = parser.parse(input: input)

        // Should parse the real error but ignore note lines with interpolation patterns
        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.errors, 1)
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].file, "main.swift")
        XCTAssertEqual(result.errors[0].line, 15)
        XCTAssertEqual(result.errors[0].message, "use of undeclared identifier 'unknown'")
    }

    // MARK: - Swift Test Parallel Tests

    func testSwiftTestParallelAllPassed() {
        let parser = OutputParser()
        let input = """
            Building for debugging...
            Build complete! (5.00s)
            [1/20] Testing ModuleA.TestClassA/testMethod1
            [2/20] Testing ModuleA.TestClassA/testMethod2
            [3/20] Testing ModuleA.TestClassA/testMethod3
            [4/20] Testing ModuleA.TestClassB/testMethod1
            [5/20] Testing ModuleA.TestClassB/testMethod2
            [6/20] Testing ModuleB.TestClassC/testMethod1
            [7/20] Testing ModuleB.TestClassC/testMethod2
            [8/20] Testing ModuleB.TestClassC/testMethod3
            [9/20] Testing ModuleB.TestClassD/testMethod1
            [10/20] Testing ModuleB.TestClassD/testMethod2
            [11/20] Testing ModuleC.TestClassE/testMethod1
            [12/20] Testing ModuleC.TestClassE/testMethod2
            [13/20] Testing ModuleC.TestClassE/testMethod3
            [14/20] Testing ModuleC.TestClassE/testMethod4
            [15/20] Testing ModuleC.TestClassF/testMethod1
            [16/20] Testing ModuleC.TestClassF/testMethod2
            [17/20] Testing ModuleD.TestClassG/testMethod1
            [18/20] Testing ModuleD.TestClassG/testMethod2
            [19/20] Testing ModuleD.TestClassG/testMethod3
            [20/20] Testing ModuleD.TestClassH/testMethod1
            ◇ Test run started.
            ↳ Testing Library Version: 6.0.3
            ◇ Suite "TestClassG" started.
            ✔ Test "testMethod1" passed after 0.005 seconds.
            ✔ Test "testMethod2" passed after 0.004 seconds.
            ✔ Test "testMethod3" passed after 0.003 seconds.
            ✔ Suite "TestClassG" passed after 0.010 seconds.
            ✔ Test run with 4 tests passed after 0.015 seconds.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.passedTests, 20)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    func testSwiftTestParallelWithFailure() {
        let parser = OutputParser()
        let input = """
            Building for debugging...
            Build complete! (5.00s)
            [1/10] Testing ModuleA.TestClassA/testMethod1
            [2/10] Testing ModuleA.TestClassA/testMethod2
            [3/10] Testing ModuleA.TestClassA/testMethod3
            [4/10] Testing ModuleA.TestClassB/testMethod1
            [5/10] Testing ModuleA.TestClassB/testMethod2
            [6/10] Testing ModuleB.TestClassC/testMethod1
            [7/10] Testing ModuleB.TestClassC/testMethod2
            [8/10] Testing ModuleB.TestClassC/testMethod3
            [9/10] Testing ModuleB.TestClassD/testMethod1
            [10/10] Testing ModuleB.TestClassD/testMethod2
            ◇ Test run started.
            ↳ Testing Library Version: 6.0.3
            ◇ Suite "TestClassD" started.
            ✔ Test "testMethod1" passed after 0.005 seconds.
            ✘ Test "testMethod2" failed after 0.010 seconds.
            ✘ Test run with 1 test failed, 1 test passed after 0.020 seconds.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.passedTests, 9)
        XCTAssertEqual(result.summary.testTime, "0.020s")
    }

    func testSwiftTestParallelLargeCount() {
        let parser = OutputParser()
        // Simulate a large test run with 1306 tests
        var input = "Building for debugging...\nBuild complete! (5.00s)\n"
        for i in 1 ... 1306 {
            input += "[\(i)/1306] Testing Module.TestClass/testMethod\(i)\n"
        }
        input += "◇ Test run started.\n"
        input += "✔ Test run with 82 tests passed after 0.170 seconds.\n"

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.passedTests, 1306)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    func testSwiftTestParallelPrioritizesSchedulingCount() {
        let parser = OutputParser()
        // When both [N/TOTAL] and "Test run with X tests passed" are present,
        // the [N/TOTAL] count should take priority
        let input = """
            [1/100] Testing Module.TestClass/testMethod1
            [100/100] Testing Module.TestClass/testMethod100
            ◇ Test run started.
            ✔ Test run with 5 tests passed after 0.015 seconds.
            """

        let result = parser.parse(input: input)

        // Should use 100 from [N/TOTAL], not 5 from summary
        XCTAssertEqual(result.summary.passedTests, 100)
    }

    func testSwiftTestParallelAccumulatesAcrossMultipleRuns() {
        let parser = OutputParser()
        let input = """
            [1/20] Testing ModuleA.TestClass/testMethod1
            [20/20] Testing ModuleA.TestClass/testMethod20
            ◇ Test run started.
            ✔ Test run with 4 tests passed after 0.015 seconds.
            [1/5] Testing ModuleB.TestClass/testMethod1
            [5/5] Testing ModuleB.TestClass/testMethod5
            ◇ Test run started.
            ✔ Test run with 2 tests passed after 0.010 seconds.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.passedTests, 25)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    func testSwiftTestingFailureSummaryParsing() {
        let parser = OutputParser()
        let input = """
            ◇ Test run started.
            ✘ Test "testMethod" failed after 0.010 seconds.
            ✘ Test run with 3 tests failed, 7 tests passed after 0.050 seconds.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        // Without [N/TOTAL] lines, should use summary: 3 failed + 7 passed = 10 total
        // passed = 10 - 3 = 7
        XCTAssertEqual(result.summary.passedTests, 7)
        XCTAssertEqual(result.summary.testTime, "0.050s")
    }

    func testSwiftTesting() {
        let parser = OutputParser()
        let input = """
            􀟈  Test shouldPass() started.
            􀟈  Test shouldFail() started.
            􁁛  Test shouldPass() passed after 0.001 seconds.
            􀢄  Test shouldFail() recorded an issue at xcsift_problemsTests.swift:9:5: Expectation failed: Bool(false)
            􀢄  Test shouldFail() failed after 0.001 seconds with 1 issue.
            􀢄  Test run with 2 tests in 0 suites failed after 0.001 seconds with 1 issue.

            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.passedTests, 1)
        XCTAssertEqual(result.summary.failedTests, 1)
        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertEqual(result.failedTests[0].test, "shouldFail()")
        XCTAssertEqual(result.failedTests[0].message, "Expectation failed: Bool(false)")
        XCTAssertEqual(result.failedTests[0].file, "xcsift_problemsTests.swift")
        XCTAssertEqual(result.failedTests[0].line, 9)
        XCTAssertEqual(result.failedTests[0].duration, 0.001)
    }

    func testSwiftTestingWithQuotes() {
        let parser = OutputParser()
        let input = """
            ✘ Test "Food truck exists" recorded an issue at FoodTruckTests.swift:15:5: Assertion failed
            ✘ Test "Food truck exists" failed after 0.002 seconds with 1 issue.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertEqual(result.failedTests[0].test, "Food truck exists")
        XCTAssertEqual(result.failedTests[0].message, "Assertion failed")
        XCTAssertEqual(result.failedTests[0].file, "FoodTruckTests.swift")
        XCTAssertEqual(result.failedTests[0].line, 15)
    }

    func testSwiftTestingMixedFormats() {
        // Test that both quoted and unquoted formats work together
        let parser = OutputParser()
        let input = """
            ✘ Test "Human readable test" recorded an issue at Tests.swift:10:3: First failure
            ✘ Test "Human readable test" failed after 0.001 seconds with 1 issue.
            􀢄  Test functionTest() recorded an issue at Tests.swift:20:5: Second failure
            􀢄  Test functionTest() failed after 0.002 seconds with 1 issue.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failedTests.count, 2)
        XCTAssertEqual(result.failedTests[0].test, "Human readable test")
        XCTAssertEqual(result.failedTests[0].message, "First failure")
        XCTAssertEqual(result.failedTests[1].test, "functionTest()")
        XCTAssertEqual(result.failedTests[1].message, "Second failure")
    }

    // MARK: - Test Duration Parsing

    func testParseDurationFromXCTestPassed() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testExample' passed (0.123 seconds).
            Test Case 'SampleTests.testSlowTest' passed (2.567 seconds).
            """

        let result = parser.parse(input: input, slowThreshold: 1.0)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.passedTests, 2)
        XCTAssertEqual(result.slowTests.count, 1)
        XCTAssertTrue(result.slowTests.contains { $0.test == "SampleTests.testSlowTest" })
        XCTAssertFalse(result.slowTests.contains { $0.test == "SampleTests.testExample" })
        XCTAssertEqual(result.slowTests[0].duration, 2.567)
    }

    func testParseDurationFromXCTestFailed() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testSlowFailing' failed (3.456 seconds).
            """

        let result = parser.parse(input: input, slowThreshold: 1.0)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertEqual(result.failedTests[0].duration, 3.456)
        XCTAssertEqual(result.slowTests.count, 1)
        XCTAssertTrue(result.slowTests.contains { $0.test == "SampleTests.testSlowFailing" })
        XCTAssertEqual(result.slowTests[0].duration, 3.456)
    }

    func testParseDurationFromSwiftTestingPassed() {
        let parser = OutputParser()
        let input = """
            ✓ Test "testQuickOperation" passed after 0.022 seconds.
            ✓ Test "testSlowNetworkCall" passed after 5.123 seconds.
            """

        let result = parser.parse(input: input, slowThreshold: 1.0)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.passedTests, 2)
        XCTAssertEqual(result.slowTests.count, 1)
        XCTAssertTrue(result.slowTests.contains { $0.test == "testSlowNetworkCall" })
        XCTAssertEqual(result.slowTests[0].duration, 5.123)
    }

    /// A Swift Testing test without a display name is reported by its function name. Its pass is not
    /// a passed-test event (a name that two suites share is not a flaky test), but it can be slow.
    func testSlowSwiftTestingTestsWithoutDisplayName() {
        let parser = OutputParser()
        let input = """
            ◇ Test run started.
            ◇ Test slowUnnamed() started.
            ✔ Test slowUnnamed() passed after 1.500 seconds.
            ◇ Test "Slow named" started.
            ✔ Test "Slow named" passed after 1.500 seconds.
            ◇ Test slowParameterized(value:) started.
            ✔ Test slowParameterized(value:) with 3 test cases passed after 2.000 seconds.
            ◇ Test fastUnnamed() started.
            ✔ Test fastUnnamed() passed after 0.001 seconds.
            ✔ Test run with 4 tests in 1 suite passed after 5.000 seconds.
            """

        let result = parser.parse(input: input, slowThreshold: 0.5)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.passedTests, 4)
        XCTAssertEqual(result.summary.slowTests, 3)
        // Two tests share a duration, so their order is not part of the result.
        XCTAssertEqual(
            Dictionary(result.slowTests.map { ($0.test, $0.duration) }, uniquingKeysWith: { first, _ in first }),
            ["slowParameterized(value:)": 2.0, "Slow named": 1.5, "slowUnnamed()": 1.5]
        )
        XCTAssertEqual(result.slowTests.first?.test, "slowParameterized(value:)")
        XCTAssertTrue(result.flakyTests.isEmpty)
    }

    /// Four suites declare `roundTrip()`: three pass, one fails quickly. The name is slow once, with
    /// the longest duration (not the first or the last), and it is still not a flaky test.
    func testSlowSwiftTestingFunctionNameSharedAcrossSuites() {
        let parser = OutputParser()
        let input = """
            ◇ Test run started.
            ◇ Test roundTrip() started.
            ◇ Test roundTrip() started.
            ◇ Test roundTrip() started.
            ◇ Test roundTrip() started.
            ✔ Test roundTrip() passed after 0.300 seconds.
            ✔ Test roundTrip() passed after 1.200 seconds.
            ✔ Test roundTrip() passed after 0.500 seconds.
            ✘ Test roundTrip() recorded an issue at T.swift:3:48: Expectation failed: 1 == 2
            ✘ Test roundTrip() failed after 0.001 seconds with 1 issue.
            ✘ Test run with 4 tests in 4 suites failed after 2.001 seconds with 1 issue.
            """

        let result = parser.parse(input: input, slowThreshold: 1.0)

        XCTAssertEqual(result.slowTests.map(\.test), ["roundTrip()"])
        XCTAssertEqual(result.slowTests.first?.duration, 1.2)
        XCTAssertTrue(result.flakyTests.isEmpty)
        XCTAssertEqual(result.summary.passedTests, 3)
        XCTAssertEqual(result.summary.failedTests, 1)
    }

    /// A failure under the same name, reported first, does not hide a longer pass.
    func testSlowSwiftTestingFunctionNameKeepsTheLongerDurationOverAFailure() {
        let parser = OutputParser()
        let input = """
            ✘ Test roundTrip() failed after 1.500 seconds with 1 issue.
            ✔ Test roundTrip() passed after 3.000 seconds.
            """

        let result = parser.parse(input: input, slowThreshold: 1.0)

        XCTAssertEqual(result.slowTests.map(\.test), ["roundTrip()"])
        XCTAssertEqual(result.slowTests.first?.duration, 3.0)
    }

    /// The durations are in dictionaries, which have no fixed order. Tests of equal duration must
    /// still come in the same order in each run: by name.
    func testSlowTestsOfEqualDurationAreSortedByName() {
        let names = (0 ..< 10).map { "SampleTests.test\($0)" }
        let input =
            (names.reversed().map { "Test Case '\($0)' passed (0.5 seconds)." }
            + ["Test Case 'SampleTests.testSlowest' passed (0.9 seconds)."])
            .joined(separator: "\n")

        for _ in 0 ..< 5 {
            let result = OutputParser().parse(input: input, slowThreshold: 0.1)
            XCTAssertEqual(result.slowTests.map(\.test), ["SampleTests.testSlowest"] + names)
        }
    }

    func testParseDurationFromSwiftTestingFailed() {
        let parser = OutputParser()
        let input = """
            ✘ Test "testSlowFailure" failed after 2.345 seconds with 1 issue.
            """

        let result = parser.parse(input: input, slowThreshold: 1.0)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertEqual(result.failedTests[0].duration, 2.345)
        XCTAssertEqual(result.slowTests.count, 1)
    }

    func testSlowThresholdNotSet() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testSlowTest' passed (10.0 seconds).
            """

        // No slowThreshold set - should not detect slow tests
        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertTrue(result.slowTests.isEmpty)
        XCTAssertNil(result.summary.slowTests)
    }

    func testSlowThresholdCustomValue() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testFast' passed (0.4 seconds).
            Test Case 'SampleTests.testMedium' passed (0.6 seconds).
            Test Case 'SampleTests.testSlow' passed (1.2 seconds).
            """

        let result = parser.parse(input: input, slowThreshold: 0.5)

        XCTAssertEqual(result.slowTests.count, 2)
        XCTAssertTrue(result.slowTests.contains { $0.test == "SampleTests.testMedium" })
        XCTAssertTrue(result.slowTests.contains { $0.test == "SampleTests.testSlow" })
        XCTAssertFalse(result.slowTests.contains { $0.test == "SampleTests.testFast" })
    }

    /// `swift test` output (Swift 6.4) for three tests that fail after 0.7 s and one that fails at
    /// once. Each framework writes the issue before the result line that has the duration.
    func testSlowFailingTestsWithTheIssueBeforeTheDuration() {
        let input = """
            Test Case '-[LibTests.SlowXCTests testFastFail]' started.
            /p/Tests/LibTests/SlowFailTests.swift:13: error: -[LibTests.SlowXCTests testFastFail] : XCTAssertTrue failed
            Test Case '-[LibTests.SlowXCTests testFastFail]' failed (0.001 seconds).
            Test Case '-[LibTests.SlowXCTests testSlowFail]' started.
            /p/Tests/LibTests/SlowFailTests.swift:8: error: -[LibTests.SlowXCTests testSlowFail] : XCTAssertEqual failed: ("1") is not equal to ("2")
            Test Case '-[LibTests.SlowXCTests testSlowFail]' failed (0.833 seconds).
            ◇ Test run started.
            ◇ Test "Slow fail named" started.
            ◇ Test slowFailUnnamed() started.
            ✘ Test "Slow fail named" recorded an issue at SlowFailTests.swift:14:5: Expectation failed: 1 == 2
            ✘ Test slowFailUnnamed() recorded an issue at SlowFailTests.swift:19:5: Expectation failed: 1 == 2
            ✘ Test "Slow fail named" failed after 0.737 seconds with 1 issue.
            ✘ Test slowFailUnnamed() failed after 0.737 seconds with 1 issue.
            ✘ Test run with 2 tests in 0 suites failed after 0.738 seconds with 2 issues.
            """

        let result = OutputParser().parse(input: input, slowThreshold: 0.5)

        XCTAssertEqual(result.failedTests.count, 4)
        XCTAssertEqual(
            Dictionary(result.slowTests.map { ($0.test, $0.duration) }, uniquingKeysWith: max),
            [
                "LibTests.SlowXCTests testSlowFail": 0.833,
                "Slow fail named": 0.737,
                "slowFailUnnamed()": 0.737,
            ]
        )
        XCTAssertEqual(result.summary.slowTests, 3)
        XCTAssertTrue(result.flakyTests.isEmpty)
    }

    /// A retried test that fails twice is slow with its longest duration, not with its last one.
    func testSlowFailingTestKeepsItsLongestDuration() {
        for durations in [["1.5", "0.3"], ["0.3", "1.5"]] {
            let input = durations.map { "Test Case 'SampleTests.testRetried' failed (\($0) seconds)." }
                .joined(separator: "\n")

            let result = OutputParser().parse(input: input, slowThreshold: 1.0)

            XCTAssertEqual(result.slowTests.map(\.test), ["SampleTests.testRetried"], "\(durations)")
            XCTAssertEqual(result.slowTests.first?.duration, 1.5, "\(durations)")
        }
    }

    /// A flaky test failed in 5 s and passed in 1.2 s. A higher threshold gave a longer duration.
    func testSlowFlakyTestHasTheSameDurationForEachThreshold() {
        let input = """
            /p/SampleTests.swift:3: error: -[SampleTests testFlaky] : XCTAssertTrue failed
            Test Case '-[SampleTests testFlaky]' failed (5.000 seconds).
            Test Case '-[SampleTests testFlaky]' passed (1.200 seconds).
            """

        for threshold in [1.0, 2.0] {
            let result = OutputParser().parse(input: input, slowThreshold: threshold)

            XCTAssertEqual(result.slowTests.map(\.duration), [5.0], "threshold \(threshold)")
            XCTAssertEqual(result.flakyTests, ["SampleTests testFlaky"])
        }
    }

    // MARK: - Flaky Test Detection

    func testFlakyTestDetection() {
        let parser = OutputParser()
        // Simulate a test that both passed and failed in the same run (flaky)
        let input = """
            Test Case 'SampleTests.testFlakyTest' passed (0.1 seconds).
            Test Case 'SampleTests.testFlakyTest' failed (0.2 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.flakyTests.count, 1)
        XCTAssertTrue(result.flakyTests.contains("SampleTests.testFlakyTest"))
        XCTAssertEqual(result.summary.flakyTests, 1)
    }

    func testNoFlakyTestsWhenAllPass() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testA' passed (0.1 seconds).
            Test Case 'SampleTests.testB' passed (0.2 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertTrue(result.flakyTests.isEmpty)
        XCTAssertNil(result.summary.flakyTests)
    }

    func testNoFlakyTestsWhenDifferentTestsFail() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testA' passed (0.1 seconds).
            Test Case 'SampleTests.testB' failed (0.2 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertTrue(result.flakyTests.isEmpty)
        XCTAssertNil(result.summary.flakyTests)
    }

    // MARK: - XCTExpectFailure

    // Lines as `swift test` and `xcodebuild test` print them on Xcode 27.1 (issue #102).
    func testExpectedFailureIsNotAFailure() {
        let parser = OutputParser()
        let input = """
            Test Case '-[P.T testX]' started.
            XCTExpectFailure: matcher accepted Assertion Failure at T.swift:22: XCTAssertTrue failed - card never surfaced
            T.swift:22: Expected failure in -[P.T testX]: XCTAssertTrue failed - card never surfacedReason: (known defect)
            Test Case '-[P.T testX]' passed (0.001 seconds).
            ** TEST SUCCEEDED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.failedTests, 0)
        XCTAssertEqual(result.summary.passedTests, 1)
        XCTAssertTrue(result.failedTests.isEmpty)
        XCTAssertTrue(result.flakyTests.isEmpty)
        XCTAssertEqual(result.summary.errors, 0)
    }

    func testExpectedFailuresOfEveryAssertionKind() {
        let parser = OutputParser()
        let input = """
            Test Case '-[PTests.T testAssertTrueExpected]' started.
            XCTExpectFailure: matcher accepted Assertion Failure at T.swift:7: XCTAssertTrue failed - card never surfaced
            T.swift:7: Expected failure in -[PTests.T testAssertTrueExpected]: XCTAssertTrue failed - card never surfacedReason: (known defect)
            Test Case '-[PTests.T testAssertTrueExpected]' passed (0.103 seconds).
            Test Case '-[PTests.T testEqualExpected]' started.
            XCTExpectFailure: matcher accepted Assertion Failure at T.swift:20: XCTAssertEqual failed: ("42") is not equal to ("41")
            T.swift:20: Expected failure in -[PTests.T testEqualExpected]: XCTAssertEqual failed: ("42") is not equal to ("41")Reason: (known defect)
            Test Case '-[PTests.T testEqualExpected]' passed (0.000 seconds).
            Test Case '-[PTests.T testFailExpected]' started.
            XCTExpectFailure: matcher accepted Assertion Failure at T.swift:13: failed - expected
            T.swift:13: Expected failure in -[PTests.T testFailExpected]: failed - expectedReason: (known defect)
            Test Case '-[PTests.T testFailExpected]' passed (0.000 seconds).
            Test Suite 'PTests.xctest' passed at 2026-10-29 00:37:30.578.
            \t Executed 3 tests, with 0 failures (0 unexpected) in 0.050 (0.051) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.failedTests, 0)
        XCTAssertEqual(result.summary.passedTests, 3)
        XCTAssertTrue(result.flakyTests.isEmpty)
    }

    // A strict expectation that nothing met is a real failure, and so is an ordinary one beside it.
    func testExpectedFailureLeavesRealFailuresReported() {
        let parser = OutputParser()
        let input = """
            Test Case '-[PTests.T testAssertTrueExpected]' started.
            XCTExpectFailure: matcher accepted Assertion Failure at T.swift:7: XCTAssertTrue failed - card never surfaced
            T.swift:7: Expected failure in -[PTests.T testAssertTrueExpected]: XCTAssertTrue failed - card never surfacedReason: (known defect)
            Test Case '-[PTests.T testAssertTrueExpected]' passed (0.103 seconds).
            Test Case '-[PTests.T testRealFailure]' started.
            /repo/Tests/PTests/T.swift:30: error: -[PTests.T testRealFailure] : XCTAssertTrue failed - really broken
            Test Case '-[PTests.T testRealFailure]' failed (0.000 seconds).
            Test Case '-[PTests.T testStrictNoFailure]' started.
            XCTExpectFailure: ignoring unmatched expected failure issue
            /repo/Tests/PTests/T.swift:25: error: -[PTests.T testStrictNoFailure] : Expected failure 'should fail but does not' but none recorded
            Test Case '-[PTests.T testStrictNoFailure]' failed (0.000 seconds).
            Test Suite 'PTests.xctest' failed at 2026-10-29 00:37:20.520.
            \t Executed 3 tests, with 2 failures (1 unexpected) in 0.105 (0.105) seconds
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.failedTests, 2)
        XCTAssertEqual(result.summary.passedTests, 1)
        XCTAssertFalse(result.failedTests.contains { $0.test.contains("testAssertTrueExpected") })
        XCTAssertTrue(result.failedTests.contains { $0.test.contains("testRealFailure") })
        let strict = result.failedTests.first { $0.test.contains("testStrictNoFailure") }
        XCTAssertEqual(strict?.line, 25)
        XCTAssertEqual(strict?.message, "Expected failure 'should fail but does not' but none recorded")
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertTrue(result.flakyTests.isEmpty)
    }

    // MARK: - XCTest failures without an XCTAssert keyword

    // Lines as `xcodebuild test` prints them on Xcode 27.1. Each failure used to be an error plus a
    // test named `-[PTests.U testXCTFail]` with no message.
    func testEveryXCTestFailureIsAFailedTest() {
        let parser = OutputParser()
        let input = """
            Test Case '-[PTests.U testThrows]' started.
            /repo/Tests/PTests/T.swift:50: error: -[PTests.U testThrows] : failed: caught error: "Oops()"
            Test Case '-[PTests.U testThrows]' failed (0.001 seconds).
            Test Case '-[PTests.U testUnwrap]' started.
            /repo/Tests/PTests/T.swift:45: error: -[PTests.U testUnwrap] : XCTUnwrap failed: expected non-nil value of type "Int"
            Test Case '-[PTests.U testUnwrap]' failed (0.001 seconds).
            Test Case '-[PTests.U testXCTFail]' started.
            /repo/Tests/PTests/T.swift:40: error: -[PTests.U testXCTFail] : failed - boom
            Test Case '-[PTests.U testXCTFail]' failed (0.002 seconds).
            Test Suite 'PTests.xctest' failed at 2026-10-29 08:24:16.064.
            \t Executed 3 tests, with 3 failures (1 unexpected) in 0.004 (0.005) seconds
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertEqual(result.summary.failedTests, 3)
        XCTAssertEqual(
            result.failedTests.map(\.test),
            ["PTests.U testThrows", "PTests.U testUnwrap", "PTests.U testXCTFail"]
        )
        XCTAssertEqual(
            result.failedTests.map(\.message),
            [
                "failed: caught error: \"Oops()\"", "XCTUnwrap failed: expected non-nil value of type \"Int\"",
                "failed - boom",
            ]
        )
        XCTAssertEqual(result.failedTests.map(\.file), Array(repeating: "/repo/Tests/PTests/T.swift", count: 3))
        XCTAssertEqual(result.failedTests.map(\.line), [50, 45, 40])
        XCTAssertEqual(result.failedTests.map(\.duration), [0.001, 0.001, 0.002])
    }

    // `Executed N tests, with M failures` counts assertions, and one test can fail several.
    func testXCTestWithSeveralFailuresCountsAsOneFailedTest() {
        let parser = OutputParser()
        let input = """
            Test Case '-[PTests.U testPasses]' started.
            Test Case '-[PTests.U testPasses]' passed (0.001 seconds).
            Test Case '-[PTests.U testThreeFailures]' started.
            /repo/Tests/PTests/T.swift:40: error: -[PTests.U testThreeFailures] : failed - one
            /repo/Tests/PTests/T.swift:41: error: -[PTests.U testThreeFailures] : failed - two
            /repo/Tests/PTests/T.swift:42: error: -[PTests.U testThreeFailures] : failed - three
            Test Case '-[PTests.U testThreeFailures]' failed (0.002 seconds).
            Test Suite 'U' failed at 2026-10-29 08:24:16.064.
            \t Executed 2 tests, with 3 failures (0 unexpected) in 0.003 (0.004) seconds
            Test Suite 'PTests.xctest' failed at 2026-10-29 08:24:16.064.
            \t Executed 2 tests, with 3 failures (0 unexpected) in 0.003 (0.004) seconds
            Test Suite 'All tests' failed at 2026-10-29 08:24:16.064.
            \t Executed 2 tests, with 3 failures (0 unexpected) in 0.003 (0.005) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.failedTests, 1)
        XCTAssertEqual(result.summary.passedTests, 1)
        XCTAssertEqual(result.failedTests.map(\.test), ["PTests.U testThreeFailures"])
    }

    // With `-retry-tests-on-failure`, XCTest counts every attempt as an executed test.
    func testRetriedXCTestCountsEveryAttempt() {
        let parser = OutputParser()
        let attempt = """
            /repo/Tests/PTests/T.swift:40: error: -[PTests.U testFlaky] : failed - one
            /repo/Tests/PTests/T.swift:41: error: -[PTests.U testFlaky] : failed - two
            Test Case '-[PTests.U testFlaky]' failed (0.002 seconds).
            """
        let input = """
            \(attempt)
            \(attempt)
            Test Case '-[PTests.U testFlaky]' passed (0.001 seconds).
            Test Suite 'PTests.xctest' failed at 2026-10-29 08:24:16.064.
            \t Executed 3 tests, with 4 failures (0 unexpected) in 0.005 (0.006) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.failedTests, 2)
        XCTAssertEqual(result.summary.passedTests, 1)
    }

    func testFailedXCTestsAreCountedPerBundle() {
        let parser = OutputParser()
        let input = """
            Test Case '-[ATests.A testFails]' started.
            /repo/Tests/ATests/A.swift:10: error: -[ATests.A testFails] : failed - one
            /repo/Tests/ATests/A.swift:11: error: -[ATests.A testFails] : failed - two
            Test Case '-[ATests.A testFails]' failed (0.002 seconds).
            Test Suite 'ATests.xctest' failed at 2026-10-29 08:24:16.064.
            \t Executed 3 tests, with 2 failures (0 unexpected) in 0.003 (0.004) seconds
            Test Case '-[BTests.B testFails]' started.
            /repo/Tests/BTests/B.swift:10: error: -[BTests.B testFails] : failed - one
            Test Case '-[BTests.B testFails]' failed (0.002 seconds).
            Test Suite 'BTests.xctest' failed at 2026-10-29 08:24:17.064.
            \t Executed 2 tests, with 1 failure (0 unexpected) in 0.003 (0.004) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.failedTests, 2)
        XCTAssertEqual(result.summary.passedTests, 3)
    }

    // Xcode's console transcript indents every line, prints the result lines once before the bundle
    // starts, and repeats the whole block under `Summary:`.
    func testIndentedXCTestWithSeveralFailuresCountsAsOneFailedTest() {
        let parser = OutputParser()
        let testLines = """
                Test Case '-[PTests.U testPasses]' passed (0.001 seconds).
                /repo/Tests/PTests/T.swift:40: error: -[PTests.U testThreeFailures] : failed - one
                /repo/Tests/PTests/T.swift:41: error: -[PTests.U testThreeFailures] : failed - two
                /repo/Tests/PTests/T.swift:42: error: -[PTests.U testThreeFailures] : failed - three
                Test Case '-[PTests.U testThreeFailures]' failed (0.002 seconds).
            """
        let block = """
                Test Suite 'All tests' started at 2026-10-29 08:24:16.060.
                Test Suite 'PTests.xctest' started at 2026-10-29 08:24:16.060.
                Test Suite 'U' started at 2026-10-29 08:24:16.060.
            \(testLines)
                Test Suite 'U' failed at 2026-10-29 08:24:16.064.
                \t Executed 2 tests, with 3 failures (0 unexpected) in 0.003 (0.004) seconds
                Test Suite 'PTests.xctest' failed at 2026-10-29 08:24:16.064.
                \t Executed 2 tests, with 3 failures (0 unexpected) in 0.003 (0.004) seconds
                Test Suite 'All tests' failed at 2026-10-29 08:24:16.064.
                \t Executed 2 tests, with 3 failures (0 unexpected) in 0.003 (0.005) seconds
            """

        let result = parser.parse(input: [testLines, block, block].joined(separator: "\n"))

        XCTAssertEqual(result.summary.failedTests, 1)
        XCTAssertEqual(result.summary.passedTests, 1)
    }

    // Xcode's console log repeats completions. A repeat must not drop the failures of the next bundle.
    func testRepeatedBundleCompletionKeepsTheFailedTestsOfTheNextBundle() {
        let parser = OutputParser()
        let completionOfA = """
            Test Suite 'ATests.xctest' passed at 2026-10-29 08:24:16.064.
            \t Executed 1 test, with 0 failures (0 unexpected) in 0.003 (0.004) seconds
            """
        let failedAttempt = "Test Case '-[BTests.B testFlaky]' failed (0.002 seconds)."
        let input = """
            \(completionOfA)
            \(failedAttempt)
            \(failedAttempt)
            \(completionOfA)
            \(failedAttempt)
            Test Suite 'BTests.xctest' failed at 2026-10-29 08:24:17.064.
            \t Executed 3 tests, with 3 failures (0 unexpected) in 0.003 (0.004) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.failedTests, 3)
        XCTAssertEqual(result.summary.passedTests, 1)
    }

    // Xcode's console transcript indents the failure under its task.
    func testIndentedXCTFailIsAFailedTest() {
        let parser = OutputParser()
        let input = """
                /repo/Tests/PTests/T.swift:40: error: -[PTests.U testXCTFail] : failed - boom
            Test Case '-[PTests.U testXCTFail]' failed (0.002 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertTrue(result.errors.isEmpty)
        XCTAssertEqual(result.failedTests.map(\.test), ["PTests.U testXCTFail"])
        XCTAssertEqual(result.failedTests.map(\.file), ["/repo/Tests/PTests/T.swift"])
    }

    // MARK: - XCTSkip

    // XCTest counts a skipped test as executed. It did not pass.
    func testSkippedXCTestIsNotPassed() {
        let parser = OutputParser()
        let input = """
            Test Suite 'PTests.xctest' started at 2026-10-29 08:24:15.281.
            Test Case '-[P.T a]' passed (0.001 seconds).
            Test Case '-[P.T b]' skipped (0.001 seconds).
            Test Suite 'PTests.xctest' passed at 2026-10-29 08:24:16.064.
            \t Executed 2 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.780 (0.783) seconds
            ** TEST SUCCEEDED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.passedTests, 1)
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    // Summaries as `xcodebuild test` prints them on Xcode 27.1: per suite, per bundle, and again
    // for `All tests`.
    func testSkippedXCTestsInAMixedRun() {
        let parser = OutputParser()
        let input = """
            Test Suite 'U' failed at 2026-10-29 08:24:16.059.
            \t Executed 4 tests, with 1 test skipped and 3 failures (1 unexpected) in 0.004 (0.005) seconds
            Test Suite 'PTests.xctest' failed at 2026-10-29 08:24:16.064.
            \t Executed 10 tests, with 2 tests skipped and 5 failures (2 unexpected) in 0.780 (0.783) seconds
            Test Suite 'All tests' failed at 2026-10-29 08:24:16.064.
            \t Executed 10 tests, with 2 tests skipped and 5 failures (2 unexpected) in 0.780 (0.784) seconds
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.failedTests, 5)
        XCTAssertEqual(result.summary.passedTests, 3)
    }

    // A compiler diagnostic has a column, and its message does not start with `-[`.
    func testCompilerErrorsStayErrors() {
        let parser = OutputParser()
        let input = """
            /repo/Sources/Foo.m:12:3: error: no visible @interface for 'Foo' declares the selector 'bar'
            /repo/Sources/Foo.swift:3:5: error: cannot find 'x' in scope
            ** BUILD FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.errors.map(\.line), [12, 3])
        XCTAssertTrue(result.failedTests.isEmpty)
    }

    // Xcode's console transcript indents test output under the task that emitted it.
    func testIndentedExpectedFailureIsNotAFailure() {
        let parser = OutputParser()
        let input = """
            Test Case '-[P.T testX]' started.
                XCTExpectFailure: matcher accepted Assertion Failure at T.swift:22: XCTAssertTrue failed - card never surfaced
                T.swift:22: Expected failure in -[P.T testX]: XCTAssertTrue failed - card never surfacedReason: (known defect)
            Test Case '-[P.T testX]' passed (0.001 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertTrue(result.failedTests.isEmpty)
        XCTAssertTrue(result.flakyTests.isEmpty)
    }

    func testDurationInFailedTestStruct() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testWithDuration' failed (1.234 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertEqual(result.failedTests[0].test, "SampleTests.testWithDuration")
        XCTAssertEqual(result.failedTests[0].duration, 1.234)
    }

    func testSlowAndFlakyTestsCombined() {
        let parser = OutputParser()
        let input = """
            Test Case 'SampleTests.testFast' passed (0.1 seconds).
            Test Case 'SampleTests.testSlow' passed (5.0 seconds).
            Test Case 'SampleTests.testFlakyAndSlow' passed (3.0 seconds).
            Test Case 'SampleTests.testFlakyAndSlow' failed (2.5 seconds).
            """

        let result = parser.parse(input: input, slowThreshold: 1.0)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.slowTests.count, 2)
        XCTAssertTrue(result.slowTests.contains { $0.test == "SampleTests.testSlow" })
        XCTAssertTrue(result.slowTests.contains { $0.test == "SampleTests.testFlakyAndSlow" })
        XCTAssertEqual(result.flakyTests.count, 1)
        XCTAssertTrue(result.flakyTests.contains("SampleTests.testFlakyAndSlow"))
        XCTAssertEqual(result.summary.slowTests, 2)
        XCTAssertEqual(result.summary.flakyTests, 1)
    }

    // MARK: - Executable Parsing Tests

    func testParseExecutable() {
        let parser = OutputParser()
        let input = """
            RegisterWithLaunchServices /Users/gustavoambrozio/Library/Developer/Xcode/DerivedData/ClaudeSettings-adehczsnoaxfyihgllrkwplhsetn/Build/Products/Debug/ClaudeSettings.app (in target 'ClaudeSettings' from project 'ClaudeSettings')
            ** BUILD SUCCEEDED **
            """

        let result = parser.parse(input: input, printExecutables: true)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.executables.count, 1)
        XCTAssertEqual(
            result.executables[0].path,
            "/Users/gustavoambrozio/Library/Developer/Xcode/DerivedData/ClaudeSettings-adehczsnoaxfyihgllrkwplhsetn/Build/Products/Debug/ClaudeSettings.app"
        )
        XCTAssertEqual(result.executables[0].name, "ClaudeSettings.app")
        XCTAssertEqual(result.executables[0].target, "ClaudeSettings")
        XCTAssertEqual(result.summary.executables, 1)
    }

    func testParseMultipleExecutables() {
        let parser = OutputParser()
        let input = """
            RegisterWithLaunchServices /path/to/App1.app (in target 'App1' from project 'MyProject')
            Building for debugging...
            RegisterWithLaunchServices /path/to/App2.app (in target 'App2' from project 'MyProject')
            ** BUILD SUCCEEDED **
            """

        let result = parser.parse(input: input, printExecutables: true)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.executables.count, 2)
        XCTAssertEqual(result.executables[0].name, "App1.app")
        XCTAssertEqual(result.executables[0].target, "App1")
        XCTAssertEqual(result.executables[1].name, "App2.app")
        XCTAssertEqual(result.executables[1].target, "App2")
        XCTAssertEqual(result.summary.executables, 2)
    }

    func testExecutablesNotIncludedWhenFlagFalse() {
        let parser = OutputParser()
        let input = """
            RegisterWithLaunchServices /path/to/App.app (in target 'App' from project 'MyProject')
            """

        let result = parser.parse(input: input, printExecutables: false)

        // Executables are still parsed but not included in output
        XCTAssertEqual(result.executables.count, 1)
        XCTAssertEqual(result.printExecutables, false)
        XCTAssertNil(result.summary.executables)

        // Encode to JSON and verify executables are not included
        let encoder = JSONEncoder()
        let jsonData = try! encoder.encode(result)
        let jsonString = String(data: jsonData, encoding: .utf8)!

        XCTAssertFalse(jsonString.contains("\"executables\":["))
    }

    func testExecutablesIncludedInJSONWhenFlagTrue() {
        let parser = OutputParser()
        let input = """
            RegisterWithLaunchServices /path/to/App.app (in target 'App' from project 'MyProject')
            """

        let result = parser.parse(input: input, printExecutables: true)

        XCTAssertEqual(result.executables.count, 1)
        XCTAssertEqual(result.printExecutables, true)

        // Encode to JSON and verify executables are included
        let encoder = JSONEncoder()
        let jsonData = try! encoder.encode(result)
        let jsonString = String(data: jsonData, encoding: .utf8)!

        XCTAssertTrue(jsonString.contains("\"executables\":["))
        XCTAssertTrue(jsonString.contains("App.app"))
    }

    func testNoExecutablesInOutput() {
        let parser = OutputParser()
        let input = """
            Building for debugging...
            Build complete!
            """

        let result = parser.parse(input: input, printExecutables: true)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.executables.count, 0)
        XCTAssertNil(result.summary.executables)
    }

    func testExecutableDeduplicationByPath() {
        let parser = OutputParser()
        // Same app registered multiple times (can happen in incremental builds)
        let input = """
            RegisterWithLaunchServices /Users/dev/DerivedData/MyApp/Build/Products/Debug/MyApp.app (in target 'MyApp' from project 'MyApp')
            RegisterWithLaunchServices /Users/dev/DerivedData/MyApp/Build/Products/Debug/MyApp.app (in target 'MyApp' from project 'MyApp')
            RegisterWithLaunchServices /Users/dev/DerivedData/MyApp/Build/Products/Debug/MyApp.app (in target 'MyApp' from project 'MyApp')
            """

        let result = parser.parse(input: input, printExecutables: true)

        XCTAssertEqual(result.executables.count, 1, "Duplicate executables should be deduplicated by path")
        XCTAssertEqual(result.executables[0].name, "MyApp.app")
        XCTAssertEqual(result.summary.executables, 1)
    }

    func testParseExecutableFromValidateLine() {
        let parser = OutputParser()
        let input = """
            Validate /path/to/MyiOSApp.app (in target 'MyiOSApp' from project 'MyProject')
            ** BUILD SUCCEEDED **
            """

        let result = parser.parse(input: input, printExecutables: true)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.executables.count, 1)
        XCTAssertEqual(result.executables[0].path, "/path/to/MyiOSApp.app")
        XCTAssertEqual(result.executables[0].name, "MyiOSApp.app")
        XCTAssertEqual(result.executables[0].target, "MyiOSApp")
        XCTAssertEqual(result.summary.executables, 1)
    }

    func testValidateLineOnlyCapturesAppBundles() {
        let parser = OutputParser()
        // Validate is used for many artifact types, but we only want .app bundles
        let input = """
            Validate /path/to/MyFramework.framework (in target 'MyFramework' from project 'MyProject')
            Validate /path/to/MyApp.app (in target 'MyApp' from project 'MyProject')
            Validate /path/to/resource.bundle (in target 'Resources' from project 'MyProject')
            """

        let result = parser.parse(input: input, printExecutables: true)

        XCTAssertEqual(result.executables.count, 1, "Only .app bundles should be captured from Validate lines")
        XCTAssertEqual(result.executables[0].name, "MyApp.app")
        XCTAssertEqual(result.executables[0].target, "MyApp")
    }

    func testMixedRegisterAndValidateExecutables() {
        let parser = OutputParser()
        let input = """
            RegisterWithLaunchServices /path/to/MacApp.app (in target 'MacApp' from project 'MyProject')
            Validate /path/to/iOSApp.app (in target 'iOSApp' from project 'MyProject')
            """

        let result = parser.parse(input: input, printExecutables: true)

        XCTAssertEqual(result.executables.count, 2)
        XCTAssertEqual(result.executables[0].name, "MacApp.app")
        XCTAssertEqual(result.executables[1].name, "iOSApp.app")
        XCTAssertEqual(result.summary.executables, 2)
    }

    // MARK: - TEST FAILED Parsing Tests

    func testParseTestFailed() {
        let parser = OutputParser()
        let input = """
            Test Suite 'All tests' started at 2026-01-15 12:23:33.095.
            Test Suite 'TestProjectTests.xctest' started at 2026-01-15 12:23:33.097.
            Test Suite 'TestProjectTests' started at 2026-01-15 12:23:33.097.
            Test Case '-[TestProjectTests.TestProjectTests testExample]' started.
            TestProjectTests/TestProjectTests.swift:5: Fatal error
            Restarting after unexpected exit, crash, or test timeout
            Test Suite 'Selected tests' started at 2026-01-15 12:23:54.815.
            Test Suite 'TestProjectTests' passed at 2026-01-15 12:23:54.816.
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
    }

    func testParseTestFailedWithNoIndividualFailures() {
        let parser = OutputParser()
        let input = """
            Building for testing...
            Build complete!
            Testing started
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failedTests.count, 0)
    }

    func testParseTestSucceeded() {
        let parser = OutputParser()
        let input = """
            Test Suite 'All tests' started at 2026-01-15 12:23:33.095.
            Test Case 'MyTests.testExample' passed (0.001 seconds).
            Executed 1 test, with 0 failures in 0.001 seconds
            ** TEST SUCCEEDED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
    }

    func testParseTestFailedWithPassedTests() {
        // Issue #52: -skipMacroValidation can cause "** TEST FAILED **" even when tests pass
        let parser = OutputParser()
        let input = """
            Building for testing...
            Build complete!
            Testing started
            Test Suite 'MyTests.xctest' started at 2026-01-15 12:23:33.095.
            Test Case 'MyTests.testExample' passed (0.001 seconds).
            Test Case 'MyTests.testAnother' passed (0.002 seconds).
            Executed 2 tests, with 0 failures in 0.003 seconds
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        // Should be success because tests actually passed
        XCTAssertEqual(result.status, "success", "Status should be success when tests pass despite TEST FAILED flag")
        XCTAssertEqual(result.failedTests.count, 0, "Should have no failed tests")
        XCTAssertEqual(result.summary.passedTests, 2, "Should have 2 passed tests")
        XCTAssertEqual(result.errors.count, 0, "Should have no errors")
    }

    func testParseSkipMacroValidationScenario() {
        // Issue #52: -skipMacroValidation scenario with passed tests but TEST FAILED flag
        let parser = OutputParser()
        let input = """
            Build complete!
            Test Suite 'ListeningPostTests.xctest' started at 2026-01-21 10:15:23.456
            Test Case '-[ListeningPostTests.ModelTests testDataParsing]' passed (0.123 seconds).
            Test Case '-[ListeningPostTests.ViewTests testLayout]' passed (0.045 seconds).
            Test Case '-[ListeningPostTests.ControllerTests testActions]' passed (0.078 seconds).
            Executed 3 tests, with 0 failures (0 unexpected) in 0.246 (0.250) seconds
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        // Should be success because all tests passed
        XCTAssertEqual(result.status, "success", "Status should be success for -skipMacroValidation with passed tests")
        XCTAssertEqual(result.failedTests.count, 0, "Should have no failed tests")
        XCTAssertEqual(result.summary.passedTests, 3, "Should have 3 passed tests")
        XCTAssertEqual(result.errors.count, 0, "Should have no errors")
        XCTAssertEqual(result.warnings.count, 0, "Should have no warnings")
    }

    // MARK: - Fatal Error Parsing Tests

    func testParseFatalErrorWithoutMessage() {
        let parser = OutputParser()
        let input = "TestProjectTests/TestProjectTests.swift:5: Fatal error"

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].file, "TestProjectTests/TestProjectTests.swift")
        XCTAssertEqual(result.errors[0].line, 5)
        XCTAssertEqual(result.errors[0].message, "Fatal error")
    }

    func testParseFatalErrorWithAbsolutePath() {
        let parser = OutputParser()
        let input = "/Users/dev/Project/Tests/MyTests.swift:42: Fatal error"

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].file, "/Users/dev/Project/Tests/MyTests.swift")
        XCTAssertEqual(result.errors[0].line, 42)
        XCTAssertEqual(result.errors[0].message, "Fatal error")
    }

    /// `swift build` prints no other `error:` line when clang cannot find a header.
    func testParseClangFatalError() {
        let parser = OutputParser()
        let input = """
            In file included from /src/App/Sources/Legacy/legacy.c:1:
            /src/App/Sources/Legacy/include/legacy.h:2:10: fatal error: 'missing.h' file not found
                2 | #include "missing.h"
                  |          ^~~~~~~~~~~
            1 error generated.
            [2/7] Compiling Legacy legacy.c
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors.first?.file, "/src/App/Sources/Legacy/include/legacy.h")
        XCTAssertEqual(result.errors.first?.line, 2)
        XCTAssertEqual(result.errors.first?.column, 10)
        XCTAssertEqual(result.errors.first?.message, "'missing.h' file not found")
        XCTAssertEqual(result.failedTests.count, 0)
    }

    func testParseClangFatalErrorWithoutLocation() {
        let parser = OutputParser()
        let input = "fatal error: too many errors emitted, stopping now [-ferror-limit=]"

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertNil(result.errors.first?.file)
        XCTAssertEqual(
            result.errors.first?.message,
            "too many errors emitted, stopping now [-ferror-limit=]"
        )
    }

    func testParseFatalErrorSkipsXctestLogLine() {
        let parser = OutputParser()
        let input =
            "2026-01-15 12:23:33.104297+0500 xctest[84150:24837354] TestProjectTests/TestProjectTests.swift:5: Fatal error"

        let result = parser.parse(input: input)

        XCTAssertEqual(result.errors.count, 0)
    }

    func testParseFatalErrorInTestCrash() {
        let parser = OutputParser()
        let input = """
            Test Case '-[TestProjectTests.TestProjectTests testExample]' started.
            TestProjectTests/TestProjectTests.swift:5: Fatal error
            Restarting after unexpected exit, crash, or test timeout
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].file, "TestProjectTests/TestProjectTests.swift")
        XCTAssertEqual(result.errors[0].line, 5)
        XCTAssertEqual(result.errors[0].message, "Fatal error")
        // Crash should also be associated with the last started test
        XCTAssertEqual(result.failedTests.count, 1)
        guard result.failedTests.count == 1 else { return }
        XCTAssertTrue(result.failedTests[0].test.contains("testExample"))
    }

    // MARK: - Crash Association Tests

    func testCrashSignalAssociatedWithLastStartedTest() {
        let parser = OutputParser()
        let input = """
            Test Case '-[MyTests.CrashTests testDivideByZero]' started.
            Exited with unexpected signal code 5
            Restarting after unexpected exit, crash, or test timeout
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failedTests.count, 1)
        guard result.failedTests.count == 1 else { return }
        XCTAssertTrue(result.failedTests[0].test.contains("testDivideByZero"))
        XCTAssertTrue(result.failedTests[0].message.contains("signal 5"))
    }

    func testCrashSignalWithoutUnexpected() {
        let parser = OutputParser()
        let input = """
            Test Case '-[MyTests.CrashTests testAbort]' started.
            Exited with signal code 6
            Restarting after unexpected exit, crash, or test timeout
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.failedTests.count, 1)
        guard result.failedTests.count == 1 else { return }
        XCTAssertTrue(result.failedTests[0].test.contains("testAbort"))
        XCTAssertTrue(result.failedTests[0].message.contains("signal 6"))
    }

    func testFatalErrorAssociatedWithLastStartedTest() {
        let parser = OutputParser()
        let input = """
            Test Case '-[MyTests.CrashTests testPrecondition]' started.
            /path/to/MyTests.swift:42: Fatal error: Precondition failed
            Restarting after unexpected exit, crash, or test timeout
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        // Fatal error should be in errors (parser strips "Fatal error: " prefix)
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].message, "Precondition failed")
        // AND also in failedTests (associated with the started test)
        XCTAssertEqual(result.failedTests.count, 1)
        guard result.failedTests.count == 1 else { return }
        XCTAssertTrue(result.failedTests[0].test.contains("testPrecondition"))
    }

    func testCrashWithNoStartedTestProducesNoFailedTest() {
        let parser = OutputParser()
        let input = """
            Exited with unexpected signal code 5
            Restarting after unexpected exit, crash, or test timeout
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        // No "started" line → no test to associate with
        XCTAssertEqual(result.failedTests.count, 0)
    }

    func testStartedTestClearsAfterPass() {
        let parser = OutputParser()
        let input = """
            Test Case '-[MyTests.OKTests testPass]' started.
            Test Case '-[MyTests.OKTests testPass]' passed (0.001 seconds).
            Test Case '-[MyTests.CrashTests testCrash]' started.
            Exited with unexpected signal code 5
            Restarting after unexpected exit, crash, or test timeout
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        // Only testCrash should be in failedTests, not testPass
        XCTAssertEqual(result.failedTests.count, 1)
        guard result.failedTests.count == 1 else { return }
        XCTAssertTrue(result.failedTests[0].test.contains("testCrash"))
        XCTAssertFalse(result.failedTests[0].test.contains("testPass"))
    }

    func testSwiftTestingStartedFormat() {
        let parser = OutputParser()
        let input = """
            ◇ Test "shouldCrash()" started.
            Exited with unexpected signal code 5
            Restarting after unexpected exit, crash, or test timeout
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.failedTests.count, 1)
        guard result.failedTests.count == 1 else { return }
        XCTAssertTrue(result.failedTests[0].test.contains("shouldCrash"))
    }

    func testCrashInFullTestSuiteOutput() {
        let parser = OutputParser()
        let input = """
            Test Suite 'All tests' started at 2024-01-15 10:00:00.000.
            Test Suite 'MyTests.xctest' started at 2024-01-15 10:00:00.000.
            Test Suite 'CrashTests' started at 2024-01-15 10:00:00.000.
            Test Case '-[MyTests.CrashTests testAssertCrash]' started.
            Exited with unexpected signal code 5
            Restarting after unexpected exit, crash, or test timeout
            Test Suite 'CrashTests' failed at 2024-01-15 10:00:01.000.
            Executed 1 test, with 1 failure in 0.500 seconds
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failedTests.count, 1)
        guard result.failedTests.count == 1 else { return }
        XCTAssertTrue(result.failedTests[0].test.contains("testAssertCrash"))
    }

    func testEndOfParseSafetyNet() {
        let parser = OutputParser()
        // "started" but NO "Restarting" line — safety net should catch it
        let input = """
            Test Case '-[MyTests.CrashTests testHang]' started.
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failedTests.count, 1)
        guard result.failedTests.count == 1 else { return }
        XCTAssertTrue(result.failedTests[0].test.contains("testHang"))
    }

    // MARK: - Parallel Testing Format Tests

    func testParseParallelTestingPassedFormat() {
        let parser = OutputParser()
        let input = """
            Test case 'MenuBarFeatureTests.testExample()' passed on 'My Mac - App (Dev) (51424)' (0.565 seconds)
            Test case 'FilesChannelTests.testAnother()' passed on 'My Mac - App (Dev) (52255)' (0.002 seconds)
            Executed 2 tests, with 0 failures in 0.567 seconds
            ** TEST SUCCEEDED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.passedTests, 2)
        XCTAssertEqual(result.failedTests.count, 0)
    }

    func testParseParallelTestingFailedFormat() {
        let parser = OutputParser()
        let input = """
            Test case 'PublishingServiceTests.testProcessEntry()' failed on 'My Mac - App (Dev) (51424)' (0.070 seconds)
            Executed 1 test, with 1 failure in 0.070 seconds
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertEqual(result.failedTests[0].test, "PublishingServiceTests.testProcessEntry()")
        XCTAssertEqual(result.failedTests[0].duration, 0.070)
    }

    func testParseParallelTestingMixedResults() {
        let parser = OutputParser()
        let input = """
            Test case 'Tests.testPassing()' passed on 'My Mac' (0.001 seconds)
            Test case 'Tests.testFailing()' failed on 'My Mac' (0.002 seconds)
            Executed 2 tests, with 1 failure in 0.003 seconds
            ** TEST FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.passedTests, 1)
        XCTAssertEqual(result.failedTests.count, 1)
    }

    func testParseParallelTestingDurationExtraction() {
        let parser = OutputParser()
        // Test with a complex device name containing parentheses
        let input = """
            Test case 'MyTests.testSomething()' passed on 'iPhone 15 Pro (iOS 17.0) (ABC123)' (1.234 seconds)
            Executed 1 test, with 0 failures in 1.234 seconds
            ** TEST SUCCEEDED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.passedTests, 1)
    }

    // MARK: - Swift Testing Custom Comment (#61)

    func testSwiftTestingCustomComment() {
        let parser = OutputParser()
        let input = """
            􀢄  Test "Domain stays free" recorded an issue at File.swift:16:17: Expectation failed: !(forbiddenImports.contains(import.name))
            􀄵  Domain must not import SwiftData
            􀢄  Test "Domain stays free" failed after 0.986 seconds with 1 issue.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertTrue(
            result.failedTests[0].message.contains("Domain must not import SwiftData"),
            "Expected message to contain the custom comment, got: \(result.failedTests[0].message)"
        )
        XCTAssertEqual(result.failedTests[0].file, "File.swift")
        XCTAssertEqual(result.failedTests[0].line, 16)
    }

    func testSwiftTestingCustomCommentLinuxFallback() {
        let parser = OutputParser()
        let input = """
            ✘ Test "Domain stays free" recorded an issue at File.swift:16:17: Expectation failed: !(forbiddenImports.contains(import.name))
            ↳ Domain must not import SwiftData
            ✘ Test "Domain stays free" failed after 0.986 seconds with 1 issue.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertTrue(
            result.failedTests[0].message.contains("Domain must not import SwiftData"),
            "Expected message to contain the custom comment, got: \(result.failedTests[0].message)"
        )
    }

    func testSwiftTestingNoComment() {
        let parser = OutputParser()
        let input = """
            􀢄  Test shouldFail() recorded an issue at File.swift:9:5: Expectation failed: Bool(false)
            􀢄  Test shouldFail() failed after 0.001 seconds with 1 issue.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.failedTests.count, 1)
        XCTAssertEqual(result.failedTests[0].message, "Expectation failed: Bool(false)")
    }

    func testSwiftTestingMultipleIssuesWithComments() {
        let parser = OutputParser()
        let input = """
            􀢄  Test "test A" recorded an issue at File.swift:10:5: Expectation failed: A
            􀄵  Comment A
            􀢄  Test "test B" recorded an issue at File.swift:20:5: Expectation failed: B
            􀄵  Comment B
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.failedTests.count, 2)
        XCTAssertTrue(
            result.failedTests[0].message.contains("Comment A"),
            "First message should contain Comment A, got: \(result.failedTests[0].message)"
        )
        XCTAssertTrue(
            result.failedTests[1].message.contains("Comment B"),
            "Second message should contain Comment B, got: \(result.failedTests[1].message)"
        )
    }

    func testCoreDataOsLogErrorIsNoise() {
        // os_log runtime line embedding `CoreData: error:` must not count as a build error.
        let parser = OutputParser()
        let input = """
            2026-06-09 18:30:32.546476+0300 MyApp[97437:3561389] [error] CoreData: error: addPersistentStoreWithType:configuration:URL:options:error: returned error NSCocoaErrorDomain (134100)
            Test Case 'MyTests.testExample' passed (0.001 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.errors.count, 0)
        XCTAssertEqual(result.status, "success")
    }

    func testBareCoreDataErrorIsNoise() {
        // Bare CoreData runtime output (no timestamp) must not count as a build error.
        let parser = OutputParser()
        let input = """
            CoreData: error: reason : The model used to open the store is incompatible
            Test Case 'MyTests.testExample' passed (0.001 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.errors.count, 0)
        XCTAssertEqual(result.status, "success")
    }

    func testOsLogWarningIsNoise() {
        // os_log runtime line embedding `: warning:` must not count as a compiler warning.
        let parser = OutputParser()
        let input = """
            2026-06-09 18:30:32.546476+0300 MyApp[97437:3561389] [warning] SomeSubsystem: warning: something happened
            Test Case 'MyTests.testExample' passed (0.001 seconds).
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.summary.warnings, 0)
        XCTAssertEqual(result.status, "success")
    }

    func testRealErrorStillParsedAlongsideCoreDataNoise() {
        // A genuine compiler error must survive even when CoreData noise is present.
        let parser = OutputParser()
        let input = """
            2026-06-09 18:30:32.546476+0300 MyApp[97437:3561389] [error] CoreData: error: returned error NSCocoaErrorDomain (134100)
            main.swift:15:5: error: use of undeclared identifier 'unknown'
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].file, "main.swift")
        XCTAssertEqual(result.errors[0].line, 15)
        XCTAssertEqual(result.status, "failed")
    }

    // MARK: - Status / Terminal Marker Tests

    func testIncompleteOnTruncatedTestStream() {
        // xcodebuild Killed: 9 mid-run — test launched, no terminal marker, no results.
        let parser = OutputParser()
        let input = """
            Test Suite 'All tests' started at 2026-06-09 10:00:00.000.
            Test Suite 'KIFUITests.xctest' started at 2026-06-09 10:00:00.000.
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "incomplete")
        XCTAssertEqual(result.summary.failedTests, 0)
    }

    func testTerminalSuccessMarkersForEveryPhase() {
        for marker in [
            "** BUILD SUCCEEDED **",
            "** ARCHIVE SUCCEEDED **",
            "** EXPORT SUCCEEDED **",
            "** CLEAN SUCCEEDED **",
            "** TEST EXECUTE SUCCEEDED **",
        ] {
            let parser = OutputParser()
            let result = parser.parse(input: marker)
            XCTAssertEqual(result.status, "success", marker)
        }
    }

    func testTerminalFailureMarkersForEveryPhase() {
        for marker in ["** BUILD FAILED **", "** ARCHIVE FAILED **", "** EXPORT FAILED **"] {
            let parser = OutputParser()
            let result = parser.parse(input: marker)
            XCTAssertEqual(result.status, "failed", marker)
        }
    }

    func testArchiveSuccessMarkerKeepsBuildTime() {
        let parser = OutputParser()
        let result = parser.parse(input: "** ARCHIVE SUCCEEDED ** [12.345 sec]")

        XCTAssertEqual(result.status, "success")
        XCTAssertEqual(result.summary.buildTime, "12.345 sec")
    }

    func testArchiveFailedMarkerOutranksPassedTests() {
        // Only `** TEST FAILED **` is unreliable (issue #52). Every other phase marker is
        // authoritative, so earlier passed tests must not turn the run green.
        let parser = OutputParser()
        let input = """
            Test Case 'MyTests.testExample' passed (0.001 seconds).
            Executed 1 test, with 0 failures in 0.001 seconds
            ** ARCHIVE FAILED **
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
    }

    func testIncompleteOnMarkerlessStream() {
        let parser = OutputParser()
        let input = """
            Build settings from command line:
                FOO = bar
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "incomplete")
    }

    func testStatusFailedWhenOnlyAggregateFailureCount() {
        // Failure reported only in the suite summary line, no individual "Test Case … failed"
        // line and no ** TEST FAILED ** — status must still reconcile with the count.
        let parser = OutputParser()
        let input = """
            Test Suite 'KIFUITests.xctest' started at 2026-06-09 10:00:00.000.
            Test Suite 'KIFUITests.xctest' failed at 2026-06-09 10:00:30.000.
            \t Executed 10 tests, with 1 failure (0 unexpected) in 25.000 (25.100) seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.summary.failedTests, 1)
        XCTAssertEqual(result.summary.passedTests, 9)
    }

    func testBuildSucceededMarkerIsSuccess() {
        let parser = OutputParser()
        let result = parser.parse(input: "** BUILD SUCCEEDED ** [12.3 seconds]")

        XCTAssertEqual(result.status, "success")
    }

    func testBuildFailedMarkerWithoutErrorsIsFailed() {
        // ** BUILD FAILED ** with no attributable error must not read as success.
        let parser = OutputParser()
        let result = parser.parse(input: "Some output\n** BUILD FAILED **")

        XCTAssertEqual(result.status, "failed")
    }

    func testPassedTestsWithoutTerminalMarkerIsSuccess() {
        // Passed tests are positive evidence even without a ** TEST SUCCEEDED ** marker.
        let parser = OutputParser()
        let input = """
            Test Case 'MyTests.testExample' passed (0.001 seconds).
            Executed 1 test, with 0 failures in 0.001 seconds
            """

        let result = parser.parse(input: input)

        XCTAssertEqual(result.status, "success")
    }
}
