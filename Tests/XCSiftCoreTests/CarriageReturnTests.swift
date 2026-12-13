import XCTest

@testable import XCSiftCore

/// A tool that writes CRLF line endings gives every line a trailing `\r`.
/// The result must be the same as for the same output with LF line endings.
final class CarriageReturnTests: XCTestCase {

    private let mixedOutput = """
        CompileSwiftSources normal arm64 (in target 'App' from project 'App')
        /p/A.swift:6:26: error: cannot convert value of type 'String' to specified type 'Int'
        /p/B.swift:5:9: warning: initialization of immutable value 'unused' was never used
        /p/C.swift:7: error: missing return
        /p/D.swift:42 Accessing Environment<Bool>'s value outside of being installed on a View
        /p/E.swift:10 Custom runtime issue happened
        swiftgen: error: could not parse config
        xcodebuild: error: Unable to find a device matching the provided destination specifier.
        Undefined symbols for architecture arm64:
          "_MissingClass", referenced from:
              _main in main.o
        ld: symbol(s) not found for architecture arm64
        ld: framework not found Missing
        duplicate symbol '_dup' in:
            /p/A.o
            /p/B.o
        ld: 1 duplicate symbol for architecture arm64
        Test Suite 'MyTests' started at 2026-12-13 10:00:00.000.
        Test Case '-[MyTests testOne]' started.
        /p/MyTests.swift:12: error: -[MyTests testOne] : XCTAssertEqual failed: ("1") is not equal to ("2")
        Test Case '-[MyTests testOne]' failed (0.010 seconds).
        Test Case '-[MyTests testTwo]' passed (0.020 seconds).
        ◇ Test run started.
        ✘ Test "Named" recorded an issue at T.swift:3:48: Expectation failed: 1 == 2
        ↳ the custom comment
        ✘ Test "Named" failed after 0.011 seconds with 1 issue.
        ✘ Test run with 1 test in 0 suites failed after 0.011 seconds with 1 issue.
        ** BUILD FAILED **
        """

    func testCRLFOutputParsesAsLFOutput() throws {
        let crlf = mixedOutput.replacingOccurrences(of: "\n", with: "\r\n")

        let result = OutputParser().parse(input: crlf, printWarnings: true)

        XCTAssertEqual(try encoded(result), try encoded(OutputParser().parse(input: mixedOutput, printWarnings: true)))
        XCTAssertFalse(try encoded(result).contains("\\r"), "no field may keep the carriage return")
    }

    /// The linker errors were lost: the parser of `Undefined symbols for architecture arm64:`
    /// and of `duplicate symbol` reads the end of the line.
    func testCRLFKeepsTheLinkerErrors() throws {
        let crlf = mixedOutput.replacingOccurrences(of: "\n", with: "\r\n")

        let result = OutputParser().parse(input: crlf)

        XCTAssertEqual(result.linkerErrors.map(\.symbol), ["_MissingClass", "", "_dup"])
        XCTAssertEqual(result.linkerErrors.first?.architecture, "arm64")
        XCTAssertEqual(result.linkerErrors.last?.conflictingFiles, ["/p/A.o", "/p/B.o"])
        XCTAssertEqual(result.errors.first?.message, "cannot convert value of type 'String' to specified type 'Int'")
    }

    func testCRLFLinkerFixtureParsesAsLFFixture() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "linker-error-output", withExtension: "txt"))
        let lf = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(lf.contains("\r"))

        let result = OutputParser().parse(input: lf.replacingOccurrences(of: "\n", with: "\r\n"))

        XCTAssertEqual(result.summary.linkerErrors, 2)
        XCTAssertEqual(try encoded(result), try encoded(OutputParser().parse(input: lf)))
    }

    /// A program that writes `\r\n` through a terminal gives `\r\r\n`.
    func testDoubleCarriageReturnOutputParsesAsLFOutput() throws {
        let crcrlf = mixedOutput.replacingOccurrences(of: "\n", with: "\r\r\n")

        let result = OutputParser().parse(input: crcrlf, printWarnings: true)

        XCTAssertEqual(try encoded(result), try encoded(OutputParser().parse(input: mixedOutput, printWarnings: true)))
    }

    /// The MCP proxy reads the test results of Xcode's server with `XcodeTestResults`.
    func testCRLFTestResultsParseAsLFTestResults() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "xcode-test-results-summary", withExtension: "txt"))
        let lf = try String(contentsOf: url, encoding: .utf8)

        let result = try XCTUnwrap(XcodeTestResults.parse(lf.replacingOccurrences(of: "\n", with: "\r\n")))

        XCTAssertEqual(try encoded(result), try encoded(try XCTUnwrap(XcodeTestResults.parse(lf))))
    }

    private func encoded(_ result: BuildResult) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(result), as: UTF8.self)
    }
}
