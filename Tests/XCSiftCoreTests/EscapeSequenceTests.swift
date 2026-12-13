import XCTest

@testable import XCSiftCore

/// `swift build` colours the compiler's diagnostics even when its output goes to a pipe.
final class EscapeSequenceTests: XCTestCase {

    /// Swift 6.4 `swift build` output for `public func broken() -> Int { return "x" }`, piped.
    /// The paths and the frontend command are shortened.
    private let colouredBuild = """
        Building for debugging...
        [Planning deferred tasks]
        error: SwiftCompile normal arm64 /p/Sources/Lib/Broken.swift failed with a nonzero exit code. Command line:     cd /p
            builtin-SwiftPerFileCompile Broken.swift
        /p/Sources/Lib/Broken.swift:1:38: \u{1B}[1;31merror: \u{1B}[1;39mcannot convert return expression of type 'String' to return type 'Int'\u{1B}[0;0m
        \u{1B}[0;36m1 |\u{1B}[0;0m public func broken() -> Int { return \u{1B}[4;39m"x"\u{1B}[0;0m }
          \u{1B}[0;36m|\u{1B}[0;0m                                      `- \u{1B}[1;31merror: \u{1B}[1;39mcannot convert return expression of type 'String' to return type 'Int'\u{1B}[0;0m
        \u{1B}[0;36m2 |\u{1B}[0;0m
        Failed frontend command:
        /usr/bin/swift-frontend -frontend -c -primary-file /p/Sources/Lib/Broken.swift -color-diagnostics
        error: Build failed
        """

    func testColouredCompilerErrorIsReported() throws {
        let result = OutputParser().parse(input: colouredBuild)

        XCTAssertEqual(result.status, "failed")
        let error = try XCTUnwrap(result.errors.first { $0.file == "/p/Sources/Lib/Broken.swift" })
        XCTAssertEqual(error.line, 1)
        XCTAssertEqual(error.column, 38)
        XCTAssertEqual(error.message, "cannot convert return expression of type 'String' to return type 'Int'")
    }

    func testColouredOutputParsesAsPlainOutput() throws {
        // What `perl -pe 's/\e\[[0-9;]*m//g'` does.
        let plain = colouredBuild.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        XCTAssertFalse(plain.contains("\u{1B}"))

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let coloured = try encoder.encode(OutputParser().parse(input: colouredBuild))
        let expected = try encoder.encode(OutputParser().parse(input: plain))
        XCTAssertEqual(String(decoding: coloured, as: UTF8.self), String(decoding: expected, as: UTF8.self))
    }

    func testLineWithoutEscapeIsUnchanged() {
        let line = "✘ Test \"Intentional failure\" failed after 0.011 seconds with 1 issue."
        XCTAssertEqual(TextLines.withoutEscapeSequences(line), line)
    }

    func testRemovesColourCodes() {
        XCTAssertEqual(
            TextLines.withoutEscapeSequences("\u{1B}[1;31merror: \u{1B}[1;39mmessage\u{1B}[0;0m ✔"),
            "error: message ✔"
        )
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}[mreset\u{1B}[K"), "reset")
    }

    func testRemovesHyperlinks() {
        let link = "\u{1B}]8;;file:///p/A.swift\u{07}A.swift\u{1B}]8;;\u{07}"
        XCTAssertEqual(TextLines.withoutEscapeSequences(link + ":3: error: x"), "A.swift:3: error: x")

        let terminated = "\u{1B}]8;;file:///p/A.swift\u{1B}\\A.swift\u{1B}]8;;\u{1B}\\"
        XCTAssertEqual(TextLines.withoutEscapeSequences(terminated), "A.swift")
    }

    func testRemovesOtherSequences() {
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}(Bplain\u{1B}7text\u{1B}"), "plaintext")
    }

    func testKeepsTheTextAfterAMalformedSequence() {
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}[1;✘ failed"), "✘ failed")
    }
}
