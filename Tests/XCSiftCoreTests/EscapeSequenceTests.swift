import XCTest

@testable import XCSiftCore

/// `swift build` colours the compiler's diagnostics even when its output goes to a pipe.
final class EscapeSequenceTests: XCTestCase {

    /// Swift 6.4 `swift build` output for `public func broken() -> Int { return "x" }` and
    /// `public func w() -> Int { var x = 1; return 2 }`, piped. The paths and the frontend command
    /// are shortened. The warning links its documentation with OSC 8 and the `ESC \` terminator.
    private let colouredBuild = """
        Building for debugging...
        [Planning deferred tasks]
        /p/Sources/Lib/W.swift:1:30: \u{1B}[1;33mwarning: \u{1B}[1;39minitialization of variable 'x' was never used; consider replacing with assignment to '_' or removing it\u{1B}[0;0m [#\u{1B}]8;;https://docs.swift.org/compiler/documentation/diagnostics/no-usage\u{1B}\\NoUsage\u{1B}]8;;\u{1B}\\]
        \u{1B}[0;36m1 |\u{1B}[0;0m public func w() -> Int { var x = 1; return 2 }
          \u{1B}[0;36m|\u{1B}[0;0m                              `- \u{1B}[1;33mwarning: \u{1B}[1;39minitialization of variable 'x' was never used; consider replacing with assignment to '_' or removing it\u{1B}[0;0m [#\u{1B}]8;;https://docs.swift.org/compiler/documentation/diagnostics/no-usage\u{1B}\\NoUsage\u{1B}]8;;\u{1B}\\]
        \u{1B}[0;36m2 |\u{1B}[0;0m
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
        let result = OutputParser().parse(input: colouredBuild, printWarnings: true)

        XCTAssertEqual(result.status, "failed")
        let error = try XCTUnwrap(result.errors.first { $0.file == "/p/Sources/Lib/Broken.swift" })
        XCTAssertEqual(error.line, 1)
        XCTAssertEqual(error.column, 38)
        XCTAssertEqual(error.message, "cannot convert return expression of type 'String' to return type 'Int'")

        XCTAssertEqual(result.warnings.count, 1)
        let warning = try XCTUnwrap(result.warnings.first)
        XCTAssertEqual(warning.file, "/p/Sources/Lib/W.swift")
        XCTAssertEqual(warning.line, 1)
        XCTAssertEqual(
            warning.message,
            "initialization of variable 'x' was never used; consider replacing with assignment to '_' or removing it [#NoUsage]"
        )
    }

    func testColouredOutputParsesAsPlainOutput() throws {
        // The colours, and the OSC 8 links that end with `ESC \`.
        let plain = colouredBuild.replacingOccurrences(
            of: "\u{1B}\\[[0-9;]*m|\u{1B}\\]8;;[^\u{1B}]*\u{1B}\\\\",
            with: "",
            options: .regularExpression
        )
        XCTAssertFalse(plain.contains("\u{1B}"))

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let coloured = try encoder.encode(OutputParser().parse(input: colouredBuild, printWarnings: true))
        let expected = try encoder.encode(OutputParser().parse(input: plain, printWarnings: true))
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

    func testRemovesControlStrings() {
        // DCS (a tmux passthrough), then APC.
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}Ptmux;payload\u{1B}\\error: x"), "error: x")
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}_payload\u{07}error: x"), "error: x")
    }

    func testKeepsTheTextAfterAMalformedSequence() {
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}[1;✘ failed"), "✘ failed")
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}(✘ failed"), "✘ failed")
    }

    func testAnEscapeThatCutsOffASequenceStartsANewOne() {
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}[1;\u{1B}[31merror: x"), "error: x")
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}\u{1B}[31merror: x"), "error: x")
        XCTAssertEqual(TextLines.withoutEscapeSequences("\u{1B}]0;title\u{1B}[31merror: x"), "error: x")
    }

    func testAnUnterminatedControlStringRemovesTheRestOfTheLine() {
        XCTAssertEqual(TextLines.withoutEscapeSequences("text\u{1B}]8;;file:///p/A.swift A.swift"), "text")
    }

    /// The streaming reader ignores a line over the limit before it removes anything, so the
    /// parser measures the line with its escape sequences too.
    func testOverlongColouredLineIsIgnored() {
        let colour = String(repeating: "\u{1B}[0m", count: LineParser.maximumLineBytes / 4)
        let line = "/p/A.swift:1:2: \u{1B}[1;31merror: \u{1B}[1;39mmessage" + colour
        XCTAssertGreaterThan(line.utf8.count, LineParser.maximumLineBytes)
        XCTAssertLessThan(TextLines.withoutEscapeSequences(line).utf8.count, LineParser.maximumLineBytes)

        XCTAssertTrue(OutputParser().parse(input: line).errors.isEmpty)
    }
}
