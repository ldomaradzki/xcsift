import XCTest

@testable import XCSiftCore

/// xcodebuild explains some of its own errors on the indented lines after them.
final class XcodebuildErrorTests: XCTestCase {

    /// Xcode 27.1 output for `-destination "platform=iOS Simulator,name=iPhone 99"`, with the list
    /// of destinations shortened.
    private let destinationError = """
        Resolve Package Graph

        2026-12-13 10:58:08.289 xcodebuild[21216:11917358] Writing error result bundle to /var/folders/T/ResultBundle.xcresult
        xcodebuild: error: Unable to find a device matching the provided destination specifier:
        \t\t{ platform:iOS Simulator, OS:latest, name:iPhone 99 }

        \tThe requested device could not be found because no available devices matched the request.

        \tDestinations compatible with the "App" scheme:
        \t\t{ platform:macOS, arch:arm64, variant:Designed for [iPad,iPhone], id:00006040-0014485E3E87801C, name:My Mac }
        \t\t{ platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }
        \t\t{ platform:iOS Simulator, arch:arm64, id:3EF5474B-8AF1-4052-A285-6EF50C2A54B5, OS:27.0, name:iPhone 17 }
        """

    func testDestinationErrorKeepsTheCompatibleDestinations() {
        let result = OutputParser().parse(input: destinationError)

        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors.first?.file, "xcodebuild")
        XCTAssertNil(result.errors.first?.line)
        XCTAssertEqual(
            result.errors.first?.message,
            "Unable to find a device matching the provided destination specifier:"
                + " { platform:iOS Simulator, OS:latest, name:iPhone 99 }"
                + " The requested device could not be found because no available devices matched the request."
                + " Destinations compatible with the \"App\" scheme:"
                + " { platform:macOS, arch:arm64, variant:Designed for [iPad,iPhone], id:00006040-0014485E3E87801C, name:My Mac }"
                + " { platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }"
                + " { platform:iOS Simulator, arch:arm64, id:3EF5474B-8AF1-4052-A285-6EF50C2A54B5, OS:27.0, name:iPhone 17 }"
        )
    }

    /// The message stops when it reaches the limit of one line. Then a long explanation costs
    /// no more memory, and each line of it costs constant time.
    func testLongExplanationStopsAtTheLineLimit() throws {
        let explanation = Array(repeating: "\tline of the explanation", count: 20_000)
        let input = (["xcodebuild: error: Could not resolve package dependencies:"] + explanation)
            .joined(separator: "\n")

        let result = OutputParser().parse(input: input)

        XCTAssertEqual(result.errors.count, 1)
        let message = try XCTUnwrap(result.errors.first?.message)
        XCTAssertTrue(message.hasPrefix("Could not resolve package dependencies: line of the explanation line"))
        XCTAssertLessThan(message.utf8.count, LineParser.maximumLineBytes + 64)
    }

    /// Xcode 27.1 output for a package whose local dependency does not exist.
    func testPackageResolutionErrorKeepsItsReason() {
        let input = """
            xcodebuild: error: Could not resolve package dependencies:\r
              the package at '/p/missing' cannot be accessed (/p/missing doesn't exist in file system)\r
            \r
            """

        let result = OutputParser().parse(input: input)

        XCTAssertEqual(
            result.errors.map(\.message),
            [
                "Could not resolve package dependencies:"
                    + " the package at '/p/missing' cannot be accessed (/p/missing doesn't exist in file system)"
            ]
        )
    }

    /// The explanation ends at the first line without indentation. Lines after it are not added.
    func testUnindentedLineEndsTheExplanation() {
        let input = """
            xcodebuild: error: Could not resolve package dependencies:
              the package at '/p/missing' cannot be accessed
            Resolved source packages:
              App: /p/App
            /p/A.swift:3:1: error: cannot find 'x' in scope
            """

        let result = OutputParser().parse(input: input)

        XCTAssertEqual(
            result.errors.map(\.message),
            [
                "Could not resolve package dependencies: the package at '/p/missing' cannot be accessed",
                "cannot find 'x' in scope",
            ]
        )
    }

    /// Only an error that ends in `:` continues. A one-line error keeps its message.
    func testErrorWithoutColonDoesNotTakeTheNextLines() {
        let input = """
            xcodebuild: error: The workspace named "App" does not contain a scheme named "Foo".
              not an explanation
            """

        let result = OutputParser().parse(input: input)

        XCTAssertEqual(
            result.errors.map(\.message),
            ["The workspace named \"App\" does not contain a scheme named \"Foo\"."]
        )
    }

    /// An indented line that a parser reads on its own is reported on its own, after the error.
    func testIndentedDiagnosticIsReportedOnItsOwn() {
        let input = """
            xcodebuild: error: Could not resolve package dependencies:
              the package at '/p/missing' cannot be accessed
              /p/Package.swift:3:1: error: invalid manifest
              not part of either
            """

        let result = OutputParser().parse(input: input)

        XCTAssertEqual(
            result.errors.map(\.message),
            [
                "Could not resolve package dependencies: the package at '/p/missing' cannot be accessed",
                "invalid manifest",
            ]
        )
        XCTAssertEqual(result.errors.last?.file, "/p/Package.swift")
    }

    // MARK: - Line attribution

    /// The script failure takes the lines before it as its context. The explanation is part of
    /// the xcodebuild error already, and the error line is reported on its own.
    func testScriptFailureDoesNotRepeatTheExplanation() {
        let input = """
            xcodebuild: error: Could not resolve package dependencies:
              the package at '/p/missing' cannot be accessed
            Command PhaseScriptExecution failed with a nonzero exit code
            """

        let result = OutputParser().parse(input: input)

        XCTAssertEqual(
            result.errors.map(\.message),
            [
                "Could not resolve package dependencies: the package at '/p/missing' cannot be accessed",
                "Command PhaseScriptExecution failed with a nonzero exit code",
            ]
        )
    }

    /// An unclaimed line is still the context of a script failure.
    func testScriptFailureKeepsTheOutputOfTheScript() {
        let input = """
            xcodebuild: error: Could not resolve package dependencies:
              the package at '/p/missing' cannot be accessed
            Run swiftlint
            Linting failed for 3 files
            Command PhaseScriptExecution failed with a nonzero exit code
            """

        let result = OutputParser().parse(input: input)

        XCTAssertEqual(
            result.errors.last?.message,
            "Run swiftlint Linting failed for 3 files Command PhaseScriptExecution failed with a nonzero exit code"
        )
    }

    func testHeldErrorIsAttributedToItsLines() {
        var parser = TrackingLineParser()
        let lines = [
            "xcodebuild: error: Could not resolve package dependencies:",
            "  the package at '/p/missing' cannot be accessed",
            "",
            "/p/A.swift:3:1: error: cannot find 'x' in scope",
        ]

        var delivered: [(ClosedRange<Int>, String)] = []
        for line in lines {
            if case (let range?, .consumed(.error(let error))) = parser.feed(line) {
                delivered.append((range, error.message))
            }
        }
        for (range, event) in parser.flush() {
            if case .error(let error) = event { delivered.append((range, error.message)) }
        }

        XCTAssertEqual(delivered.map(\.0), [1 ... 3, 4 ... 4])
        XCTAssertEqual(
            delivered.map(\.1),
            [
                "Could not resolve package dependencies: the package at '/p/missing' cannot be accessed",
                "cannot find 'x' in scope",
            ]
        )
    }

    func testHeldErrorAtTheEndIsAttributedToItsLines() {
        var parser = TrackingLineParser()
        XCTAssertEqual(parser.feed("xcodebuild: error: Could not resolve package dependencies:").1, .buffering)
        XCTAssertEqual(parser.feed("  the package at '/p/missing' cannot be accessed").1, .buffering)

        let flushed = parser.flush()
        XCTAssertEqual(flushed.count, 1)
        XCTAssertEqual(flushed.first?.lineRange, 1 ... 2)
    }
}
