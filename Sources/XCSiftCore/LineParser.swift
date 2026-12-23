import Foundation
import RegexBuilder

// MARK: - Public API

/// An event emitted by ``LineParser`` when a line of build output is recognized.
///
/// Switch over it with a `default:` case: cases are added as the parser learns new shapes of
/// build output.
public enum ParseEvent: Codable, Sendable {
    // Compile / link
    /// A compiler or tool error was detected.
    case error(BuildError)
    /// A compiler warning was detected.
    case warning(BuildWarning)
    /// A linker error was detected (undefined symbol, duplicate symbol, or missing framework/library).
    case linkerError(LinkerError)
    /// A build command failed and its task reported no error of its own
    /// (`Command CodeSign failed with a nonzero exit code`). The message is the failure line,
    /// preceded by up to three lines the tool printed just before it.
    ///
    /// A failed compiler, whose errors were reported already, produces no event, and neither does
    /// xcodebuild's restatement of a failure under `Testing failed:`.
    /// `Command PhaseScriptExecution failed` arrives as ``error(_:)`` instead. A later success
    /// marker vouches for the failures before it; ``StreamingOutputParser`` reports only the rest.
    case commandFailed(BuildError)

    // Test lifecycle
    /// A test case began execution.
    case testStarted(name: String)
    /// A test case passed.
    case testPassed(name: String, duration: Double?)
    /// A test case failed.
    case testFailed(FailedTest)

    // Test run summaries
    /// An XCTest bundle completed; carries executed/failed totals and duration for that bundle.
    /// `executed` leaves out the tests the bundle skipped, which XCTest counts as executed.
    case testSuiteCompleted(suiteName: String, executed: Int, failed: Int, duration: Double)
    /// A Swift Testing run completed; carries aggregate totals across all suites.
    case swiftTestingCompleted(executed: Int, failed: Int, duration: Double)
    /// A parallel test slot was scheduled.
    case parallelTestScheduled(index: Int, total: Int)

    // Build timing / status
    /// The overall build duration string extracted from the build output (e.g. `"1.234 seconds"`).
    case buildTime(String)
    /// The test runner exited with a non-zero status without an explicit per-test failure line.
    case testRunFailed

    // Build info
    /// A build phase was observed for a named target.
    case buildPhase(target: String, phase: String)
    /// A target finished building and reported its duration.
    case targetCompleted(name: String, duration: String)
    /// A dependency edge was parsed from the xcodebuild dependency graph.
    case targetDependency(target: String, dependsOn: String)
    /// A target name appeared as a header in the xcodebuild dependency graph.
    case targetDiscovered(name: String)

    // Executables
    /// An executable app bundle was registered or validated during the build.
    case executable(Executable)
}

/// The outcome of feeding a single line to ``LineParser/feed(_:)``.
public enum LineResult {
    /// The line (or a previously buffered line) produced a ``ParseEvent``.
    case consumed(ParseEvent)
    /// The line is being held pending a look-ahead, or its text joined an event that is held;
    /// no event is available yet.
    case buffering
    /// The line did not match any recognized pattern and was discarded.
    case ignored
}

/// Parses raw xcodebuild/SPM output lines one at a time, emitting structured ``ParseEvent`` values.
///
/// `LineParser` is a streaming state machine. Feed lines via ``feed(_:)`` and call ``flush()``
/// after the last line to drain buffered state (look-ahead windows, in-flight crash detection).
///
/// ```swift
/// var parser = LineParser()
/// for line in lines {
///     if case .consumed(let event) = parser.feed(line) {
///         handle(event)
///     }
/// }
/// for event in parser.flush() { handle(event) }
/// ```
public struct LineParser: Sendable {

    /// Maximum UTF-8 byte length accepted for one input line. Longer lines are ignored.
    ///
    /// The budget is in bytes, so a non-ASCII diagnostic spends two to four bytes per character.
    public static let maximumLineBytes = 64 * 1024

    /// The line without its terminal escape sequences (``TextLines/withoutEscapeSequences(_:)``).
    /// An overlong line stays as it is, so the parsers ignore it. The streaming reader also ignores
    /// it before anything removes its escape sequences, so all input paths measure the same line.
    static func withoutEscapeSequences(_ line: String) -> String {
        line.utf8.count > maximumLineBytes ? line : TextLines.withoutEscapeSequences(line)
    }

    // MARK: - Multi-line linker state
    private var currentLinkerArchitecture: String?
    private var pendingLinkerSymbol: String?
    private var pendingDuplicateSymbol: String?
    private var pendingConflictingFiles: [String] = []

    // MARK: - Crash detection state
    private var lastStartedTestName: String?
    private var pendingSignalCode: Int?
    private var sawTestRunFailed: Bool = false

    // MARK: - Test suite tracking
    private var lastCompletedXCTestSuiteName: String?
    /// Suite completions already counted, keyed by suite name and timestamp. Xcode's own console
    /// log repeats each completion — inline, under `Summary:`, sometimes again — with the identical
    /// millisecond timestamp, and counting the repeats inflates the run.
    ///
    /// Two genuine completions of one suite within the same millisecond would be indistinguishable
    /// and the second would be dropped; a completion whose line carries no parseable timestamp is
    /// always counted, which is the safety valve for formats that omit one (the parallel
    /// `Test suite 'X' passed on 'Device'` form, for instance).
    private var seenXCTestSuiteCompletions: Set<String> = []

    // Swift Testing reports every test's outcome on its own line, and when the transcript carries
    // no run summary those lines are the only count of that framework's tests there is. Xcode
    // repeats whole blocks of its console log, so an outcome counts once per test name.
    private var seenSwiftTestingOutcomes: Set<String> = []
    // Run summaries include skipped tests. Deduplicate their lines within each run, not across
    // completed runs whose totals are accumulated by StreamingOutputParser.
    private var seenSwiftTestingSkippedTests: Set<String> = []
    // A failed run summary counts issues, not tests, so the run's failed tests are kept apart.
    private var swiftTestingFailedTestsInRun: Set<String> = []
    private var startedSwiftTestingTests: Set<String> = []
    // An XCTest summary counts failures, not tests, so the failed tests are kept apart too.
    // Every result line counts, because a retried test counts as executed once per attempt.
    // A suite's own count is the difference from the value at its start, because suites nest.
    private var xctestFailedTests: Int = 0
    private var xctestFailedTestsAtSuiteStart: [String: Int] = [:]
    // The start of a suite whose `started` line is not in the log.
    private var xctestFailedTestsAtLastBundleEnd: Int = 0
    private var lastCompletedXCTestSuiteKey: String?

    /// Swift Testing test cases the log reported as passing. A parameterised test reports its
    /// cases in one line (`with 4 test cases`), and each case counts as a test — which is how
    /// Xcode counts them too.
    public private(set) var swiftTestingPassedCases: Int = 0
    /// Swift Testing test cases the log reported as failing.
    public private(set) var swiftTestingFailedCases: Int = 0
    /// Observed skipped tests, included in run totals but not in passed or failed counts.
    private(set) var swiftTestingSkippedCases: Int = 0
    /// A passing run summary is completion evidence even when every test was skipped.
    private(set) var sawSwiftTestingRunSuccess: Bool = false
    /// The duration of each passing Swift Testing test without a display name, by function name.
    /// In Swift Testing's own output, such a pass is not a `.testPassed` event, because every suite
    /// that declares the function shares the name and flaky-test detection would match it to another
    /// suite's failure. Slow-test detection has no such problem. A name that two suites share keeps
    /// the longer duration. (`--xcbeautify` input still reports these passes as `.testPassed`.)
    private(set) var swiftTestingFunctionPassDurations: [String: Double] = [:]
    /// Tests Swift Testing said it started and never reported an outcome for. Xcode's console
    /// transcript drops lines under load, so a count taken from it can be short — and saying by
    /// how much is the difference between a number that is wrong and one that is qualified.
    public var swiftTestingUnreportedTests: Int {
        startedSwiftTestingTests.subtracting(seenSwiftTestingOutcomes).count
    }

    // MARK: - Dependency graph state
    private var currentDependencyTarget: String?

    // MARK: - Look-ahead / look-back state
    private var pendingRecordedIssueLine: String?

    /// An `xcodebuild: error:` that ends in `:`, held while the indented lines after it arrive.
    /// xcodebuild explains the error there: the destination it could not match, the reason, and
    /// the destinations that the scheme can use. Each line joins the message after a space,
    /// until the message reaches ``maximumLineBytes``.
    private var pendingXcodebuildError: BuildError?

    /// A processed line kept for look-back. `claimed` says a parser produced an event for it, so it
    /// is reported on its own and is not another event's context.
    private struct LookBackLine {
        let text: String
        let claimed: Bool
    }

    /// The last three non-blank lines processed, oldest first.
    private var lookBackBuffer: [LookBackLine] = []

    // MARK: - Failed build command state

    /// True once the current task reported an error or a linker error. A task begins at its header
    /// (`… (in target 'X' from project 'Y')`) and ends at its failure line, so a failed compiler
    /// is known to have said why and a CodeSign failure in the next task is not.
    private var taskReportedError = false

    /// Every `Command … failed` line seen outside a `Testing failed:` summary, explained or not.
    /// xcodebuild restates those failures in the summary, and a restatement is not a new failure.
    private var seenFailedCommands: Set<String> = []

    /// The indentation of an open `Testing failed:` summary; its entries are indented deeper.
    private var testingFailedSummaryDepth: Int?

    /// True while a compiler source-context block is open. A `file:line:col: error:/warning:/note:`
    /// header is followed by the offending source line, indented, then a caret line. Echoed source
    /// can carry `: error: ` inside a string literal or a comment, which is not a diagnostic.
    /// Tracking the block keeps indented tool output — `swiftgen: error: …` — reportable.
    private var sourceContextOpen = false

    /// The timestamp in `Test Suite 'X' passed at 2026-09-12 16:47:46.179.`, which is what tells a
    /// repeated completion from a new one. Formats without one return nil and are never deduped.
    private func parseXCTestSuiteCompletionTimestamp(_ line: String) -> String? {
        guard let atRange = line.range(of: "' passed at ") ?? line.range(of: "' failed at ") else {
            return nil
        }
        let timestamp = line[atRange.upperBound...].trimmingCharacters(in: .whitespaces)
        return timestamp.isEmpty ? nil : timestamp
    }

    // MARK: - xcbeautify
    private let shouldParseXcbeautify: Bool
    private let shouldParseBuildInfo: Bool
    private var xcbeautifyHintEmitted: Bool = false

    /// `true` if the parser wrote an xcbeautify auto-detection hint to stderr during parsing.
    ///
    /// Set when xcbeautify-formatted markers are encountered while `xcbeautify` mode is off.
    /// Useful in tests to assert that the hint was (or was not) emitted.
    public private(set) var didEmitXcbeautifyHint: Bool = false

    /// `true` if a positive terminal success marker was seen
    /// (`** <PHASE> SUCCEEDED **`, `Build complete!`, `Build succeeded in …`).
    public private(set) var sawSuccessMarker: Bool = false {
        // Each marker vouches for the failed commands before it: the step it closes succeeded,
        // so a nested tool's failure that a script tolerated did not fail it.
        didSet { if sawSuccessMarker { failedCommandsSinceSuccessMarker = 0 } }
    }

    /// The `.commandFailed` events produced since the last success marker, in order. They are the
    /// last ones delivered, so ``StreamingOutputParser`` reports that many from the end.
    private(set) var failedCommandsSinceSuccessMarker = 0

    /// `true` if an authoritative terminal failure marker was seen
    /// (`** <PHASE> FAILED **`, `Build failed after …`). This excludes `** TEST FAILED **`, which
    /// xcodebuild also prints for a run that passes; that marker arrives as `.testRunFailed`.
    public private(set) var sawFailureMarker: Bool = false

    // MARK: - Event queue (events waiting to be delivered one per feed() call)
    private var eventQueue: [ParseEvent] = []

    /// The number of events currently held in internal buffers, waiting to be delivered
    /// by future ``feed(_:)`` or ``flush()`` calls.
    ///
    /// Used by ``TrackingLineParser`` to compute exact source-line attribution without
    /// observing private state directly.
    var pendingEventCount: Int {
        // Events produced by earlier lines but not yet returned, because feed() can only
        // deliver one result per call. They will be returned on future feed() calls (Path A).
        let queued = eventQueue.count
        // A recorded-issue line held for look-ahead will produce exactly one future event.
        let bufferedLookAhead = pendingRecordedIssueLine != nil ? 1 : 0
        // So will a held xcodebuild error.
        let heldError = pendingXcodebuildError != nil ? 1 : 0
        return queued + bufferedLookAhead + heldError
    }

    /// `true` if the line most recently passed to ``feed(_:)`` had its text folded into the
    /// delivered event's content (`↳`/details comment-continuation lines), or into a held
    /// xcodebuild error (the indented lines that explain it).
    ///
    /// Used by ``TrackingLineParser`` to distinguish a true content merge (the current line's
    /// range must extend to cover the merged line) from a mere drain trigger (an unrelated line
    /// that only caused an already-buffered event to be delivered, and must not be folded into
    /// that event's range).
    private(set) var didMergeCurrentLine: Bool = false

    /// `true` if the buffered ``pendingRecordedIssueLine`` resolved this call without producing
    /// any event (its text didn't match ``parseFailedTest``'s expected format).
    ///
    /// Used by ``TrackingLineParser`` to discard the guaranteed-future-event slot it reserved
    /// when the line first started buffering — that slot will never be delivered, so leaving it
    /// in the pending queue would misattribute a later, unrelated event to the dead line.
    private(set) var droppedDeadBufferedLine: Bool = false

    /// Creates a new `LineParser`.
    ///
    /// - Parameter xcbeautify: Pass `true` when the input was pre-processed by xcbeautify or Tuist.
    ///   Enables parsing of `[x]`/`❌` error markers, `[!]`/`⚠️` warning markers, and `✔`/`✖` test markers.
    public init(xcbeautify: Bool = false) {
        self.init(xcbeautify: xcbeautify, parseBuildInfo: true)
    }

    /// Internal feature gate used by aggregate parsers that omit build information.
    init(xcbeautify: Bool = false, parseBuildInfo: Bool) {
        self.shouldParseXcbeautify = xcbeautify
        self.shouldParseBuildInfo = parseBuildInfo
    }

    // MARK: - Public interface

    /// Feeds one line of build output to the parser and returns the result.
    ///
    /// Most callers process each line in a loop:
    /// ```swift
    /// if case .consumed(let event) = parser.feed(line) { ... }
    /// ```
    ///
    /// The method may return `.buffering` when look-ahead is needed (e.g. Swift Testing
    /// `#expect` comments that span two consecutive lines, or an `xcodebuild: error:` that
    /// continues on the indented lines after it). Call ``flush()`` after the final line to
    /// retrieve any events still in the buffer.
    ///
    /// - Parameter line: A single line of raw build output (no trailing newline required).
    ///   Terminal escape sequences, such as colour codes, are removed before the line is parsed.
    /// - Returns: `.consumed(event)` when a ``ParseEvent`` was produced, `.buffering` when
    ///   the line was held for look-ahead or joined a held event, or `.ignored` when no pattern
    ///   matched.
    public mutating func feed(_ line: String) -> LineResult {
        let line = Self.withoutEscapeSequences(line)
        didMergeCurrentLine = false
        droppedDeadBufferedLine = false
        if let result = continueXcodebuildError(line) { return result }
        if !eventQueue.isEmpty {
            // Drain one queued event; schedule current line for next call.
            let queued = eventQueue.removeFirst()
            enqueueFromLine(line)
            return .consumed(queued)
        }
        if pendingRecordedIssueLine != nil { return flushRecordedIssue(currentLine: line) }
        return normalFeed(line)
    }

    // Called when a queued event is being returned; current line must still be processed.
    private mutating func enqueueFromLine(_ line: String) {
        let candidates = Self.relevantCandidates(in: line)
        if candidates.contains(.recordedIssue), line.contains(XcodebuildSymbols.recordedIssue) {
            pendingRecordedIssueLine = line
        } else if let event = processLine(line, candidates: candidates), !holdsXcodebuildError(event, line: line) {
            eventQueue.append(event)
        }
    }

    /// Holds `event` when it is an `xcodebuild: error:` that ends in `:`, because the lines that
    /// explain it come next. Returns `false` for any other event, which the caller delivers.
    private mutating func holdsXcodebuildError(_ event: ParseEvent, line: String) -> Bool {
        guard case .error(let error) = event, line.hasPrefix(XcodebuildSymbols.xcodebuildErrorPrefix) else {
            return false
        }
        let message = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard message.hasSuffix(":") else { return false }
        pendingXcodebuildError = BuildError(file: error.file, line: error.line, message: message, column: error.column)
        return true
    }

    /// Path D: an xcodebuild error is held. An indented or blank line that no parser claims adds
    /// its text to the message. Any other line ends the explanation, and the error is delivered
    /// before that line's own event. Returns nil when `feed` continues with the line.
    private mutating func continueXcodebuildError(_ line: String) -> LineResult? {
        guard var error = pendingXcodebuildError else { return nil }
        pendingXcodebuildError = nil  // so the message below is appended in place

        let candidates = Self.relevantCandidates(in: line)
        guard Self.indentationWidth(of: line) > 0 || Self.isBlank(line), !candidates.contains(.recordedIssue) else {
            eventQueue.append(.error(error))
            return nil
        }

        let queuedBefore = eventQueue.count
        if let event = processLine(line, candidates: candidates) {
            eventQueue.insert(.error(error), at: queuedBefore)
            eventQueue.append(event)
            return .consumed(eventQueue.removeFirst())
        }

        // The message stops when it reaches the limit of one line. An overlong line is never
        // parsed, so its text is not read either.
        if error.message.utf8.count < Self.maximumLineBytes, line.utf8.count <= Self.maximumLineBytes {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { error.message += " " + text }
        }
        // The line is part of the error now, so it is not the context of a later failure.
        // `processLine` keeps a blank or overlong line out of the look-back buffer.
        if !Self.isBlank(line), line.utf8.count <= Self.maximumLineBytes, let last = lookBackBuffer.indices.last {
            lookBackBuffer[last] = LookBackLine(text: lookBackBuffer[last].text, claimed: true)
        }
        pendingXcodebuildError = error
        didMergeCurrentLine = true
        return .buffering
    }

    // Path B: holding a buffered recordedIssue line — flush it, possibly amending with comment.
    private mutating func flushRecordedIssue(currentLine line: String) -> LineResult {
        let pending = pendingRecordedIssueLine!
        let buffered = processLine(pending)
        pendingRecordedIssueLine = nil

        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDetail =
            trimmed.hasPrefix(XcodebuildSymbols.swiftTestingDetailsPrefix)
            || trimmed.hasPrefix(XcodebuildSymbols.swiftTestingDetailsPrefixFallback)
        if isDetail {
            // An expectation's comments come first, then the expansion of its expression
            // (`a == b → false`). The message already states the expression, so only a comment joins it.
            if let event = buffered, case .testFailed(let failed) = event,
                !(failed.message.hasPrefix(XcodebuildSymbols.swiftTestingExpectationFailed)
                    && trimmed.contains(XcodebuildSymbols.swiftTestingExpansionArrow))
            {
                didMergeCurrentLine = true
                let comment = String(
                    trimmed.drop(while: { $0 != " " }).drop(while: { $0 == " " })
                )
                var amended = FailedTest(
                    test: failed.test,
                    message: comment.isEmpty ? failed.message : failed.message + ": " + comment,
                    file: failed.file,
                    line: failed.line,
                    duration: failed.duration
                )
                amended.arguments = failed.arguments
                return .consumed(.testFailed(amended))
            }
            if buffered == nil { droppedDeadBufferedLine = true }
            return buffered.map { .consumed($0) } ?? .ignored
        } else {
            // Current line is unrelated — enqueue its result, emit buffered now.
            if let overflow = processLine(line), !holdsXcodebuildError(overflow, line: line) {
                eventQueue.append(overflow)
            }
            if buffered == nil { droppedDeadBufferedLine = true }
            return buffered.map { .consumed($0) } ?? .ignored
        }
    }

    // Path C: normal processing.
    private mutating func normalFeed(_ line: String) -> LineResult {
        let candidates = Self.relevantCandidates(in: line)
        if candidates.contains(.recordedIssue), line.contains(XcodebuildSymbols.recordedIssue) {
            pendingRecordedIssueLine = line
            return .buffering
        }

        let event = processLine(line, candidates: candidates)
        if let event, holdsXcodebuildError(event, line: line) { return .buffering }
        return event.map { .consumed($0) } ?? .ignored
    }

    /// Flushes all buffered state and returns any remaining events.
    ///
    /// Call this once after ``feed(_:)`` has been called for every line. The method drains:
    /// - The internal event queue
    /// - Any look-ahead–buffered line that hasn't been emitted yet
    /// - A synthetic `testFailed` crash event when a test was in flight at process exit
    ///
    /// - Returns: Zero or more ``ParseEvent`` values representing buffered output.
    public mutating func flush() -> [ParseEvent] {
        var result: [ParseEvent] = eventQueue
        eventQueue = []
        if let error = pendingXcodebuildError {
            result.append(.error(error))
            pendingXcodebuildError = nil
        }
        if let pending = pendingRecordedIssueLine {
            if let event = processLine(pending) { result.append(event) }
            pendingRecordedIssueLine = nil
        }
        // If a test was in-flight when the run ended without a crash-confirmation line,
        // emit a synthetic testFailed so callers don't need to read internal state.
        if sawTestRunFailed, let testName = lastStartedTestName {
            let message =
                pendingSignalCode.map { "Crashed (signal \($0)): last test started before crash" }
                ?? "Test did not complete (possible crash or timeout)"
            result.append(
                .testFailed(
                    FailedTest(
                        test: testName,
                        message: message,
                        file: nil,
                        line: nil
                    )
                )
            )
            lastStartedTestName = nil
        }
        return result
    }

    // MARK: - Look-back buffer

    // Blank lines carry no context, and an overlong line is never parsed, so neither takes a slot.
    private mutating func updateLookBackBuffer(_ line: String, claimed: Bool) {
        if line.utf8.count > Self.maximumLineBytes || Self.isBlank(line) { return }
        lookBackBuffer.append(LookBackLine(text: line, claimed: claimed))
        if lookBackBuffer.count > 3 {
            lookBackBuffer.removeFirst()
        }
    }

    // MARK: - Failed build commands

    /// A `Command PhaseScriptExecution failed` error, carrying the script's preceding output.
    private func withScriptContext(_ line: String) -> BuildError {
        var contextLines: [String] = []
        // A line that another parser claimed is reported on its own, as in `failedCommand`.
        for contextLine in lookBackBuffer where !contextLine.claimed {
            let trimmed = contextLine.text.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Warning:") || trimmed.hasPrefix("Run script build phase") {
                continue
            }
            if trimmed.contains(": warning:") && !trimmed.contains("error:") {
                continue
            }
            contextLines.append(trimmed)
        }
        let message = contextLines.isEmpty ? line : contextLines.joined(separator: " ") + " " + line
        return BuildError(file: nil, line: nil, message: message, column: nil)
    }

    /// Opens a `Testing failed:` summary on its header and closes it on the next non-blank line
    /// indented no deeper. Byte checks only: this runs for every line.
    private mutating func trackTestingFailedSummary(_ line: String) {
        let depth = Self.indentationWidth(of: line)
        let content = line.utf8.dropFirst(depth)
        guard let first = content.first, first != UInt8(ascii: "\r") else { return }
        if let open = testingFailedSummaryDepth, depth <= open { testingFailedSummaryDepth = nil }
        if first == UInt8(ascii: "T"), content.starts(with: Self.testingFailedHeaderBytes),
            content.dropFirst(Self.testingFailedHeaderBytes.count).allSatisfy(Self.isWhitespaceByte)
        {
            testingFailedSummaryDepth = depth
        }
    }

    /// A task that reported an error explains its own failure; its header starts the next one.
    private mutating func trackTask(_ event: ParseEvent?, candidates: LineCandidates) {
        switch event {
        case .error?, .linkerError?:
            taskReportedError = true
        case nil, .buildPhase?:
            if candidates.contains(.taskHeader) { taskReportedError = false }
        default:
            break
        }
    }

    /// The `.commandFailed` event for a failure line, or nil when its task already said why.
    ///
    /// The reason is what the tool printed just before the failure, which Xcode writes at the
    /// failure line's own indentation, so the search walks back over lines at that depth only.
    /// A deeper line is the invocation Xcode echoes under the task header; a shallower one is a
    /// heading the failure is listed under. A task header, a terminal marker or an earlier failure
    /// belongs to another step. Lines another parser claimed are reported on their own, and
    /// neither xcodebuild's log lines nor a crash backtrace's frames say why the command failed.
    private mutating func failedCommand(_ line: String, failure: String) -> ParseEvent? {
        if taskReportedError { return nil }

        let depth = Self.indentationWidth(of: line)
        var output: [String] = []
        for previous in lookBackBuffer.reversed() {
            let text = previous.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.indentationWidth(of: previous.text) != depth
                || text.contains(XcodebuildSymbols.inTarget)
                || Self.isTerminalMarker(text) || Self.isFailedCommand(text)
            {
                break
            }
            if previous.claimed || isRuntimeLogNoise(text) || text.firstMatch(of: Self.stackFrameRegex) != nil {
                continue
            }
            output.append(text)
        }
        failedCommandsSinceSuccessMarker += 1
        let message = (output.reversed() + [failure]).joined(separator: " ")
        return .commandFailed(BuildError(file: nil, line: nil, message: message, column: nil))
    }

    /// The trimmed text of a `Command <Name> failed with a nonzero exit code` line, or nil.
    /// The byte checks reject nearly every line before anything is allocated.
    private static func failedCommandText(_ line: String) -> String? {
        let bytes = line.utf8
        guard bytes.count <= maximumLineBytes,
            bytes.drop(while: isIndentationByte).first == UInt8(ascii: "C"),
            bytes.reversed().drop(while: isWhitespaceByte).starts(with: failedCommandSuffixBytes.reversed())
        else { return nil }
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return isFailedCommand(text) ? text : nil
    }

    /// `text` is trimmed. The command's name is Xcode's rule name, one or more capitalised words
    /// (`CodeSign`, `SwiftDriver Compilation Requirements`), so prose that merely starts with
    /// "Command " and ends like the failure line does not match.
    private static func isFailedCommand(_ text: String) -> Bool {
        guard text.hasPrefix(XcodebuildSymbols.commandPrefix),
            text.hasSuffix(XcodebuildSymbols.commandFailedSuffix)
        else { return false }
        let name = text.dropFirst(XcodebuildSymbols.commandPrefix.count)
            .dropLast(XcodebuildSymbols.commandFailedSuffix.count)
        return name.split(separator: " ", omittingEmptySubsequences: false).allSatisfy { word in
            guard let first = word.unicodeScalars.first else { return false }
            return first.properties.isUppercase && first.isASCII
        }
    }

    /// `** BUILD SUCCEEDED **`, `** ARCHIVE FAILED ** [12.3 sec]`, …
    private static func isTerminalMarker(_ text: String) -> Bool {
        text.hasPrefix("** ")
            && (text.contains(XcodebuildSymbols.succeededMarkerSuffix)
                || text.contains(XcodebuildSymbols.failedMarkerSuffix))
    }

    /// `0  swift-frontend  0x0000000104c8e3e8 llvm::sys::PrintStackTrace(…) + 56`
    private nonisolated(unsafe) static let stackFrameRegex = Regex {
        Anchor.startOfSubject
        OneOrMore(.digit)
        OneOrMore(.whitespace)
        OneOrMore(.whitespace.inverted)
        OneOrMore(.whitespace)
        "0x"
        OneOrMore(.hexDigit)
    }

    private static let failedCommandSuffixBytes = Array(XcodebuildSymbols.commandFailedSuffix.utf8)
    private static let testingFailedHeaderBytes = Array(XcodebuildSymbols.testingFailedHeader.utf8)

    private static func isIndentationByte(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t")
    }

    private static func isWhitespaceByte(_ byte: UInt8) -> Bool {
        isIndentationByte(byte) || byte == UInt8(ascii: "\r")
    }

    private static func indentationWidth(of line: String) -> Int {
        line.utf8.prefix(while: isIndentationByte).count
    }

    /// A line of CRLF input arrives with its `\r`. The parsers read the line without it, so that
    /// no message ends in `\r` and every check for the end of a line works. The `\r` is not part
    /// of a marker, so the candidates of the line do not change. A program that writes `\r\n`
    /// through a terminal gives `\r\r\n`, so every trailing `\r` goes.
    static func withoutCarriageReturns(_ line: String) -> String {
        guard line.utf8.last == UInt8(ascii: "\r") else { return line }
        var text = Substring(line)
        // `dropLast(1)` takes constant time. `dropLast()` counts every character of the line.
        while text.utf8.last == UInt8(ascii: "\r") { text = text.dropLast(1) }
        return String(text)
    }

    private static func isBlank(_ line: String) -> Bool {
        line.utf8.allSatisfy(isWhitespaceByte)
    }

    // MARK: - Core dispatch

    private struct LineCandidates: OptionSet, Sendable {
        let rawValue: UInt16

        static let error = LineCandidates(rawValue: 1 << 0)
        static let warning = LineCandidates(rawValue: 1 << 1)
        static let test = LineCandidates(rawValue: 1 << 2)
        static let status = LineCandidates(rawValue: 1 << 3)
        static let buildInfo = LineCandidates(rawValue: 1 << 4)
        static let executable = LineCandidates(rawValue: 1 << 5)
        static let recordedIssue = LineCandidates(rawValue: 1 << 6)
        static let jsonSyntax = LineCandidates(rawValue: 1 << 7)
        /// `note:` opens a source-context block but is not itself a reported diagnostic, so the
        /// bit stays out of ``parserCategories``.
        static let diagnosticNote = LineCandidates(rawValue: 1 << 8)
        /// `(in target '`: a task header, which starts a new task for failed-command tracking.
        /// Not a parser category either.
        static let taskHeader = LineCandidates(rawValue: 1 << 9)
        /// A failure that `XCTExpectFailure` absorbed. Not a parser category: it vetoes the others.
        static let expectedFailure = LineCandidates(rawValue: 1 << 10)
        static let parserCategories: LineCandidates = [
            .error, .warning, .test, .status, .buildInfo, .executable,
        ]
        static let all = parserCategories.union([.jsonSyntax, .taskHeader, .expectedFailure])
    }

    private struct UTF8Marker: Sendable {
        let bytes: [UInt8]
        let candidates: LineCandidates
    }

    /// Existing relevance markers grouped by their first UTF-8 byte. Scanning the line once avoids
    /// asking Foundation to perform a separate Unicode-aware search for every marker.
    private static let markerBuckets: [[UTF8Marker]] = {
        var buckets = Array(repeating: [UTF8Marker](), count: 256)

        func add(_ marker: String, candidates: LineCandidates) {
            let bytes = Array(marker.utf8)
            precondition(!bytes.isEmpty)
            buckets[Int(bytes[0])].append(UTF8Marker(bytes: bytes, candidates: candidates))
        }

        add(XcodebuildSymbols.warningKeyword, candidates: .warning)
        add(XcodebuildSymbols.errorKeyword, candidates: .error)
        add(XcodebuildSymbols.noteKeyword, candidates: .diagnosticNote)
        add(XcodebuildSymbols.failedKeyword, candidates: [.error, .test, .status])
        add(XcodebuildSymbols.passedKeyword, candidates: .test)
        add(XcodebuildSymbols.skippedKeyword, candidates: .test)

        for marker in [
            "Build succeeded",
            XcodebuildSymbols.succeededKeyword,
            XcodebuildSymbols.failedUppercaseKeyword,
            XcodebuildSymbols.buildComplete,
        ] {
            add(marker, candidates: .status)
        }

        for marker in [
            "Executed",
            "] Testing ",
            XcodebuildSymbols.startedSuffix,
            "\" started",
            XcodebuildSymbols.signalCode,
            "Test run with ",
        ] {
            add(marker, candidates: .test)
        }

        add(XcodebuildSymbols.fatalErrorKeyword, candidates: .error)
        add(XcodebuildSymbols.swiftFilePattern, candidates: .warning)
        add(XcodebuildSymbols.recordedIssue, candidates: [.test, .recordedIssue])
        add(XcodebuildSymbols.swiftTestingPass, candidates: .test)
        add(XcodebuildSymbols.swiftTestingPassHeavy, candidates: .test)
        add(XcodebuildSymbols.swiftTestingFail, candidates: .test)
        add(XcodebuildSymbols.swiftTestingStartedPrefix, candidates: .test)
        add(XcodebuildSymbols.emojiError, candidates: [.error, .test])
        // Not every failure message says `failed` (`Expected failure '…' but none recorded`).
        add(XcodebuildSymbols.xctestFailureFormat, candidates: .test)
        add(XcodebuildSymbols.expectFailureLogPrefix, candidates: .expectedFailure)
        add(XcodebuildSymbols.expectedFailureMarker, candidates: .expectedFailure)

        for marker in ["{", "[", "}", "]", "\"", "\\"] {
            add(marker, candidates: .jsonSyntax)
        }

        for marker in [
            XcodebuildSymbols.targetPrefix,
            XcodebuildSymbols.dependencyOnTarget,
            XcodebuildSymbols.spmCompiling,
            XcodebuildSymbols.spmLinking,
            "SwiftDriver",
        ] {
            add(marker, candidates: .buildInfo)
        }

        add(XcodebuildSymbols.inTarget, candidates: .taskHeader)

        return buckets
    }()

    private static func relevantCandidates(in line: String) -> LineCandidates {
        guard
            let candidates = line.utf8.withContiguousStorageIfAvailable({ bytes in
                var candidates: LineCandidates = []

                for index in bytes.indices {
                    let byte = bytes[index]
                    for marker in markerBuckets[Int(byte)] {
                        if marker.bytes.count > bytes.count - index { continue }

                        var matches = true
                        for offset in marker.bytes.indices
                        where bytes[index + offset] != marker.bytes[offset] {
                            matches = false
                            break
                        }
                        if matches {
                            candidates.formUnion(marker.candidates)
                        }
                    }
                }

                return candidates
            })
        else {
            // Preserve parser behavior for an unusual non-contiguous UTF-8 view.
            var candidates = LineCandidates.all
            if line.contains(XcodebuildSymbols.recordedIssue) {
                candidates.insert(.recordedIssue)
            }
            return candidates
        }
        return candidates
    }

    /// Returns at most one ParseEvent for a line, and records the line for look-back. Every line
    /// the parser reads comes through here exactly once, in order, so the look-back buffer holds
    /// the lines *before* the one being classified, whichever feed path delivered it.
    private mutating func processLine(
        _ line: String,
        candidates preclassifiedCandidates: LineCandidates? = nil
    ) -> ParseEvent? {
        let line = Self.withoutCarriageReturns(line)
        let candidates = preclassifiedCandidates ?? Self.relevantCandidates(in: line)
        trackTestingFailedSummary(line)

        var event: ParseEvent?
        if let failure = Self.failedCommandText(line) {
            if testingFailedSummaryDepth == nil {
                seenFailedCommands.insert(failure)
            } else if seenFailedCommands.contains(failure) {
                // xcodebuild restating, under `Testing failed:`, a failure it reported above.
                updateLookBackBuffer(line, claimed: true)
                return nil
            }
            event = classifyLine(line, candidates: candidates)
            if case .error(let error) = event, error.message == line {
                event = .error(withScriptContext(line))  // `Command PhaseScriptExecution failed`
            } else if event == nil {
                event = failedCommand(line, failure: failure)
            }
            taskReportedError = false  // a failure line ends its task
        } else {
            event = classifyLine(line, candidates: candidates)
            trackTask(event, candidates: candidates)
        }

        updateLookBackBuffer(line, claimed: event != nil)
        return event
    }

    /// Returns at most one ParseEvent for a line. Uses if/else if so only one branch fires.
    private mutating func classifyLine(
        _ line: String,
        candidates preclassifiedCandidates: LineCandidates? = nil
    ) -> ParseEvent? {
        if line.isEmpty || line.utf8.count > Self.maximumLineBytes { return nil }

        // Linker (multi-line state machine)
        if let event = parseLinkerLine(line) { return event }

        // xcbeautify auto-detection hint
        if !shouldParseXcbeautify && !xcbeautifyHintEmitted,
            let firstByte = line.utf8.first,
            firstByte == 0x5B || firstByte == 0xE2 || firstByte == 0x3A
        {
            if line.hasPrefix(XCBeautifySymbols.asciiError + " ")
                || line.hasPrefix(XCBeautifySymbols.asciiWarning + " ")
                || line.hasPrefix(XCBeautifySymbols.error + " ")
                || line.hasPrefix(XCBeautifySymbols.warning + " ")
                || line.hasPrefix(XCBeautifySymbols.workflowError + " ")
                || line.hasPrefix(XCBeautifySymbols.workflowWarning + " ")
            {
                xcbeautifyHintEmitted = true
                didEmitXcbeautifyHint = true
                FileHandle.standardError.write(
                    Data(
                        "hint: Detected xcbeautify-formatted input. Use --xcbeautify flag for proper parsing.\n"
                            .utf8
                    )
                )
            }
        }

        // xcbeautify rewrites the terminal `** … SUCCEEDED **` markers to title-case status lines.
        // The suffix test is a cheap gate; the phase test then rejects run-script output.
        if shouldParseXcbeautify, line.contains(XCBeautifySymbols.succeededSuffix),
            XCBeautifySymbols.succeededMarkers.contains(where: { line.contains($0) })
        {
            sawSuccessMarker = true
        }

        // xcbeautify parsing
        if shouldParseXcbeautify, let event = parseXcbeautifyLine(line) {
            return recordingXcbeautifySwiftTestingResult(event)
        }

        // Fast-path filter
        var candidates = preclassifiedCandidates ?? Self.relevantCandidates(in: line)
        if line.hasPrefix(XcodebuildSymbols.registerWithLaunchServices)
            || line.hasPrefix(XcodebuildSymbols.validate)
        {
            candidates.insert(.executable)
        }
        if line.hasPrefix(XcodebuildSymbols.restartingAfter) {
            candidates.insert(.test)
        }
        if shouldParseBuildInfo
            && (Self.phasePatterns.contains(where: { line.hasPrefix($0.prefix) })
                || line.hasPrefix("Build target ")
                || line.hasPrefix("Build target '"))
        {
            candidates.insert(.buildInfo)
        }
        if !shouldParseBuildInfo {
            candidates.remove(.buildInfo)
        }

        // Source-context echo tracking (state only, no event emitted)
        let firstByte = line.utf8.first
        let isIndented = firstByte == UInt8(ascii: " ") || firstByte == UInt8(ascii: "\t")
        let insideSourceContext = isIndented && sourceContextOpen
        if insideSourceContext {
            if Self.isCaretLine(line) { sourceContextOpen = false }
        } else if !isIndented {
            // A `note:` header opens a block too, and no other parser reads those lines. An
            // `error:`/`warning:` header sets the flag from its own parse result below, so the
            // hot path never scans the same line twice.
            sourceContextOpen =
                candidates.contains(.diagnosticNote) && isLocatedHeader(line, Self.noteFormatNeedle)
        }

        if candidates.intersection(.parserCategories).isEmpty { return nil }

        // XCTest reports a failure that `XCTExpectFailure` absorbed, then reports the test as
        // passed. The absorbed assertion still reads like a failure (`XCTAssertTrue failed`).
        if candidates.contains(.expectedFailure), isExpectedFailureReport(line) { return nil }

        if candidates.contains(.test) { tallyXCTestFailedTests(line) }

        // Suite name tracking (state only, no event emitted)
        if candidates.contains(.test), let suiteName = parseCompletedXCTestSuiteName(line) {
            lastCompletedXCTestSuiteName = suiteName
            lastCompletedXCTestSuiteKey = parseXCTestSuiteCompletionTimestamp(line).map { "\(suiteName)|\($0)" }
        }

        // Swift Testing outcome tallying (state only): the event a line produces says nothing
        // about which framework reported it, and the totals have to be kept apart — an XCTest
        // bundle reports its own count, and Swift Testing tests inside one are counted as zero.
        if candidates.contains(.test), tallySwiftTestingOutcome(line) == .skipped {
            // A skip reason can mention a failure without reporting one.
            return nil
        }

        // One case of a parameterized Swift Testing test: it starts, and with `swift test --verbose`
        // it also passes or fails, on a line of its own. The line of the whole test reports the
        // result, so a case line is no event. Its arguments can read like a diagnostic.
        if candidates.contains(.test), Self.isSwiftTestingCaseLine(line) { return nil }

        // Crash detection
        if candidates.contains(.test), let event = parseCrashLine(line) { return event }

        // Parallel test scheduling
        if candidates.contains(.test), line.contains("] Testing "),
            let match = line.firstMatch(of: Self.parallelTestSchedulingRegex)
        {
            if let index = Int(match.1), let total = Int(match.2) {
                return .parallelTestScheduled(index: index, total: total)
            }
        }

        // Executables
        if candidates.contains(.executable), let exec = parseExecutable(line) {
            return .executable(exec)
        }

        // Failed test
        if candidates.contains(.test), let failed = parseFailedTest(line) {
            if lastStartedTestName == failed.test { lastStartedTestName = nil }
            return .testFailed(failed)
        }

        // Error
        if candidates.contains(.error), !insideSourceContext,
            let error = parseError(line, checkJSON: candidates.contains(.jsonSyntax))
        {
            // A located diagnostic header opens a source-context block.
            if !isIndented, error.line != nil { sourceContextOpen = true }
            // Fatal error + lastStartedTestName → also emit a synthetic testFailed (matches original)
            if line.contains("Fatal error"), let testName = lastStartedTestName {
                lastStartedTestName = nil
                eventQueue.append(
                    .testFailed(
                        FailedTest(
                            test: testName,
                            message: "Crashed (Fatal error): last test started before crash",
                            file: error.file,
                            line: error.line
                        )
                    )
                )
            }
            return .error(error)
        }

        // Warning
        if candidates.contains(.warning), !insideSourceContext {
            if let warning = parseWarning(line, checkJSON: candidates.contains(.jsonSyntax)) {
                if !isIndented, warning.line != nil { sourceContextOpen = true }
                return .warning(warning)
            }
            if let warning = parseRuntimeWarning(line) { return .warning(warning) }
        }

        // Passed test
        if candidates.contains(.test), let (name, duration) = parsePassedTest(line) {
            if lastStartedTestName == name { lastStartedTestName = nil }
            return .testPassed(name: name, duration: duration)
        }

        // Build / test time, XCTest summaries, Swift Testing summaries
        if candidates.contains(.status) || candidates.contains(.test) {
            if let event = parseBuildAndTestTime(line) {
                if case .swiftTestingCompleted = event {
                    seenSwiftTestingSkippedTests.removeAll(keepingCapacity: true)
                    swiftTestingFailedTestsInRun.removeAll(keepingCapacity: true)
                }
                return event
            }
        }

        if candidates.contains(.buildInfo) {
            // Build phases
            if let (phase, target) = parseBuildPhase(line) {
                return .buildPhase(target: target, phase: phase)
            }
            if let (phase, target) = parseSPMPhase(line) {
                return .buildPhase(target: target, phase: phase)
            }

            // Target timing
            if let (name, duration) = parseTargetTiming(line) {
                return .targetCompleted(name: name, duration: duration)
            }

            // Dependency graph
            if let event = parseDependencyGraph(line) { return event }
        }

        return nil
    }

    // MARK: - Static Regex Patterns

    private nonisolated(unsafe) static let swiftTestingIssueRegex = Regex {
        " "
        XcodebuildSymbols.recordedIssue
        Optionally {
            XcodebuildSymbols.swiftTestingArgumentsPrefix
            OneOrMore(.digit)
            XcodebuildSymbols.swiftTestingArgument
            Optionally { "s" }
            " "
            Capture(OneOrMore(.any))
        }
        XcodebuildSymbols.swiftTestingSourceLocationPrefix
        // The message can quote another location (`… at config.yml:3:14: …`), and the arguments
        // above are greedy, so only a Swift file ends the issue's own location.
        Capture {
            OneOrMore(.any, .reluctant)
            ".swift"
        }
        ":"
        Capture(OneOrMore(.digit))
        ":"
        OneOrMore(.digit)
        ": "
        Capture(ZeroOrMore(.any))
        Anchor.endOfSubject
    }

    private nonisolated(unsafe) static let parallelTestSchedulingRegex = Regex {
        "["
        Capture(OneOrMore(.digit))
        "/"
        Capture(OneOrMore(.digit))
        "] Testing "
        Capture(OneOrMore(.any, .reluctant))
        Anchor.endOfSubject
    }

    // os_log/NSLog runtime line: `YYYY-MM-DD HH:MM:SS… Process[pid:tid]…`
    private nonisolated(unsafe) static let osLogLineRegex = Regex {
        Anchor.startOfSubject
        Repeat(count: 4) { One(.digit) }
        "-"
        Repeat(count: 2) { One(.digit) }
        "-"
        Repeat(count: 2) { One(.digit) }
        " "
        Repeat(count: 2) { One(.digit) }
        ":"
        Repeat(count: 2) { One(.digit) }
        ":"
        Repeat(count: 2) { One(.digit) }
        OneOrMore(.any, .reluctant)
        "["
        OneOrMore(.digit)
        ":"
        OneOrMore(.digit)
        "]"
    }

    /// App runtime logging (e.g. `2026-… App[pid:tid] [error] CoreData: error: …` or bare
    /// `CoreData: error: …`) embeds `: error:`/`: warning:` substrings but is not a compiler
    /// diagnostic. Skip so runtime noise never inflates error/warning counts.
    private func isRuntimeLogNoise(_ line: String) -> Bool {
        if line.hasPrefix(XcodebuildSymbols.coreDataLogPrefix) { return true }
        return line.firstMatch(of: Self.osLogLineRegex) != nil
    }

    /// `true` for the two lines XCTest writes about a failure that `XCTExpectFailure` absorbed.
    /// Xcode's console transcript indents them under their task.
    private func isExpectedFailureReport(_ line: String) -> Bool {
        withoutIndentation(Substring(line)).hasPrefix(XcodebuildSymbols.expectFailureLogPrefix)
            || line.contains(XcodebuildSymbols.expectedFailureMarker)
    }

    // MARK: - Linker Parsing

    private mutating func parseLinkerLine(_ line: String) -> ParseEvent? {
        let hasPendingContext = pendingLinkerSymbol != nil || pendingDuplicateSymbol != nil
        guard hasPendingContext || hasPotentialLinkerPrefix(line) else {
            return nil
        }
        let leadingTrimmed = line.drop { $0 == " " || $0 == "\t" }
        guard
            let lastNonWhitespace = leadingTrimmed.lastIndex(where: {
                $0 != " " && $0 != "\t"
            })
        else {
            return nil
        }
        let trimmed = leadingTrimmed[...lastNonWhitespace]

        if trimmed.hasPrefix(XcodebuildSymbols.undefinedSymbols) {
            let afterPrefix = trimmed.dropFirst(XcodebuildSymbols.undefinedSymbols.count)
            if let colonIndex = afterPrefix.firstIndex(of: ":") {
                currentLinkerArchitecture = String(afterPrefix[..<colonIndex])
            }
            return nil
        }

        if trimmed.hasPrefix("\"") && trimmed.contains(XcodebuildSymbols.referencedFrom) {
            if let endQuote = trimmed.range(of: XcodebuildSymbols.referencedFrom) {
                let symbol = String(trimmed[trimmed.index(after: trimmed.startIndex) ..< endQuote.lowerBound])
                pendingLinkerSymbol = symbol
            }
            return nil
        }

        if let symbol = pendingLinkerSymbol, let arch = currentLinkerArchitecture,
            trimmed.contains(" in ") && (trimmed.hasSuffix(".o") || trimmed.hasSuffix(".a"))
        {
            if let inRange = trimmed.range(of: " in ") {
                let referencedFrom = String(trimmed[inRange.upperBound...])
                pendingLinkerSymbol = nil
                return .linkerError(
                    LinkerError(symbol: symbol, architecture: arch, referencedFrom: referencedFrom)
                )
            }
            return nil
        }

        if trimmed.hasPrefix(XcodebuildSymbols.frameworkNotFound) {
            let framework = String(trimmed.dropFirst(XcodebuildSymbols.frameworkNotFound.count))
            return .linkerError(LinkerError(message: "framework not found \(framework)"))
        }

        if trimmed.hasPrefix(XcodebuildSymbols.libraryNotFound) {
            let library = String(trimmed.dropFirst(XcodebuildSymbols.libraryNotFound.count))
            return .linkerError(LinkerError(message: "library not found for \(library)"))
        }

        if trimmed.hasPrefix(XcodebuildSymbols.duplicateSymbolSingle)
            || trimmed.hasPrefix(XcodebuildSymbols.duplicateSymbolDouble)
        {
            let quoteChar: Character =
                trimmed.hasPrefix(XcodebuildSymbols.duplicateSymbolSingle) ? "'" : "\""
            let afterPrefix =
                trimmed.hasPrefix(XcodebuildSymbols.duplicateSymbolSingle)
                ? trimmed.dropFirst(XcodebuildSymbols.duplicateSymbolSingle.count)
                : trimmed.dropFirst(XcodebuildSymbols.duplicateSymbolDouble.count)
            if let endQuote = afterPrefix.firstIndex(of: quoteChar) {
                pendingDuplicateSymbol = String(afterPrefix[..<endQuote])
                pendingConflictingFiles = []
            }
            return nil
        }

        if pendingDuplicateSymbol != nil && (trimmed.hasSuffix(".o") || trimmed.hasSuffix(".a"))
            && (line.hasPrefix("    ") || line.hasPrefix("\t"))
        {
            pendingConflictingFiles.append(String(trimmed))
            return nil
        }

        if trimmed.hasPrefix("ld: building for ") && trimmed.contains("but linking") {
            return .linkerError(LinkerError(message: String(trimmed)))
        }

        if trimmed.hasPrefix("ld: ") && trimmed.contains("duplicate symbol") {
            if let symbol = pendingDuplicateSymbol {
                var arch = ""
                if let archRange = trimmed.range(of: "for architecture ") {
                    arch = String(trimmed[archRange.upperBound...])
                }
                let files = pendingConflictingFiles
                pendingDuplicateSymbol = nil
                pendingConflictingFiles = []
                return .linkerError(
                    LinkerError(symbol: symbol, architecture: arch, conflictingFiles: files)
                )
            }
            return nil
        }

        if trimmed.hasPrefix("ld: symbol(s) not found for architecture ") {
            return nil
        }

        return nil
    }

    private func hasPotentialLinkerPrefix(_ line: String) -> Bool {
        for byte in line.utf8 {
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\t"):
                continue
            // First byte of `"symbol"`, `Undefined symbols`, `duplicate symbol`, `ld:`.
            case UInt8(ascii: "\""), UInt8(ascii: "U"), UInt8(ascii: "d"), UInt8(ascii: "l"):
                return true
            default:
                return false
            }
        }
        return false
    }

    // MARK: - Crash Detection

    private mutating func parseCrashLine(_ line: String) -> ParseEvent? {
        // Track "Test Case '...' started." for crash association
        if let name = parseStartedTestName(line) {
            lastStartedTestName = name
            return .testStarted(name: name)
        }

        // Signal code: "Exited with [unexpected] signal code N"
        if line.contains(XcodebuildSymbols.signalCode) {
            if let lastSpace = line.lastIndex(of: " ") {
                let codeStr = String(line[line.index(after: lastSpace)...])
                pendingSignalCode = Int(codeStr)
            }
            return nil
        }

        // Crash confirmation
        if line.hasPrefix(XcodebuildSymbols.restartingAfter) {
            defer {
                lastStartedTestName = nil
                pendingSignalCode = nil
            }
            if let testName = lastStartedTestName {
                let message: String
                if let code = pendingSignalCode {
                    message = "Crashed (signal \(code)): last test started before crash"
                } else {
                    message = "Crashed: last test started before crash"
                }
                return .testFailed(FailedTest(test: testName, message: message, file: nil, line: nil))
            }
            return nil
        }

        return nil
    }

    private func parseStartedTestName(_ line: String) -> String? {
        if (line.hasPrefix(XcodebuildSymbols.testCasePrefix)
            || line.hasPrefix(XcodebuildSymbols.testCaseLowerPrefix))
            && line.contains(XcodebuildSymbols.startedSuffix)
        {
            let prefixLength = XcodebuildSymbols.testCasePrefix.count
            let startIndex = line.index(line.startIndex, offsetBy: prefixLength)
            if let endQuote = line.range(
                of: XcodebuildSymbols.startedSuffix,
                range: startIndex ..< line.endIndex
            ) {
                return String(line[startIndex ..< endQuote.lowerBound])
            }
        }

        if line.hasPrefix(XcodebuildSymbols.swiftTestingStartedPrefix) {
            let lineWithoutCarriageReturn = line.last == "\r" ? line.dropLast() : line[...]
            if lineWithoutCarriageReturn == XcodebuildSymbols.swiftTestingRunStarted {
                return nil
            }
            let afterPrefix = line.index(
                line.startIndex,
                offsetBy: XcodebuildSymbols.swiftTestingStartedPrefix.count
            )
            // One case of a parameterized test. Its test started on a line of its own and ends on
            // one, which clears it; a case never ends on a line, so tracking it left a phantom crash.
            if line[afterPrefix...].hasPrefix(XcodebuildSymbols.swiftTestingCasePrefix) {
                return nil
            }
            if let result = extractSwiftTestingName(from: line, after: afterPrefix) {
                let afterName = line[result.endIndex...]
                if afterName.hasPrefix(" started") {
                    return result.name
                }
            }
        }
        return nil
    }

    // MARK: - XCTest suite name tracking

    /// Counts the `Test Case '…' failed (` lines, and records the count at the start of each suite.
    /// Xcode's console log indents these lines, and prints the results once before the bundle starts.
    private mutating func tallyXCTestFailedTests(_ line: String) {
        let content = withoutIndentation(Substring(line))
        if content.hasPrefix(XcodebuildSymbols.testCasePrefix) {
            if content.contains(XcodebuildSymbols.testFailedSuffix) { xctestFailedTests += 1 }
        } else if let prefix = content.range(of: XcodebuildSymbols.testSuitePrefix),
            let suffix = content.range(
                of: XcodebuildSymbols.testSuiteStartedSuffix,
                range: prefix.upperBound ..< content.endIndex
            )
        {
            xctestFailedTestsAtSuiteStart[String(content[prefix.upperBound ..< suffix.lowerBound])] =
                xctestFailedTests
        }
    }

    private func parseCompletedXCTestSuiteName(_ line: String) -> String? {
        guard
            line.contains(XcodebuildSymbols.testSuitePassedMarker)
                || line.contains(XcodebuildSymbols.testSuiteFailedMarker)
        else { return nil }

        for prefix in [XcodebuildSymbols.testSuitePrefix, XcodebuildSymbols.testSuiteLowerPrefix] {
            guard let prefixRange = line.range(of: prefix) else { continue }
            let suiteStart = prefixRange.upperBound
            if let suiteEnd = line[suiteStart...].firstIndex(of: "'") {
                return String(line[suiteStart ..< suiteEnd])
            }
        }
        return nil
    }

    // MARK: - xcbeautify

    private func parseXcbeautifyLine(_ line: String) -> ParseEvent? {
        if line.hasPrefix(XCBeautifySymbols.workflowMessageSeparator) {
            return parseXcbeautifyWorkflowCommand(line)
        }

        let errorPrefix = XCBeautifySymbols.asciiError + " "
        let emojiErrorPrefix = XCBeautifySymbols.error + " "
        if line.hasPrefix(errorPrefix) {
            return .error(parseXcbeautifyDiagnosticAsError(String(line.dropFirst(errorPrefix.count))))
        }
        if line.hasPrefix(emojiErrorPrefix) {
            return .error(
                parseXcbeautifyDiagnosticAsError(String(line.dropFirst(emojiErrorPrefix.count)))
            )
        }

        let warningPrefix = XCBeautifySymbols.asciiWarning + " "
        let emojiWarningPrefix = XCBeautifySymbols.warning + " "
        if line.hasPrefix(warningPrefix) {
            return .warning(
                parseXcbeautifyDiagnosticAsWarning(String(line.dropFirst(warningPrefix.count)))
            )
        }
        if line.hasPrefix(emojiWarningPrefix) {
            return .warning(
                parseXcbeautifyDiagnosticAsWarning(String(line.dropFirst(emojiWarningPrefix.count)))
            )
        }

        // xcbeautify indents test results. Diagnostics stay at the start of the line: an indented
        // `[!]` is a Swift Testing issue, which the Swift Testing parser reads.
        let result = line.drop(while: { $0 == " " })
        let passPrefix = XCBeautifySymbols.pass + " "
        if result.hasPrefix(passPrefix) {
            guard let (name, duration) = parseXcbeautifyPassedTest(result.dropFirst(passPrefix.count)) else {
                return nil
            }
            return .testPassed(name: name, duration: duration)
        }

        let failPrefix = XCBeautifySymbols.fail + " "
        if result.hasPrefix(failPrefix) {
            return parseXcbeautifyFailedTest(result.dropFirst(failPrefix.count)).map { .testFailed($0) }
        }

        return nil
    }

    private func parseXcbeautifyDiagnostic(_ content: String) -> (
        file: String?, line: Int?, column: Int?, message: String
    ) {
        // xcbeautify writes a compile warning with two spaces after its marker (`[!]  <path>`),
        // and every other diagnostic with one.
        let content = String(content.drop(while: { $0 == " " }))
        let components = content.split(
            separator: ":",
            maxSplits: .max,
            omittingEmptySubsequences: false
        )

        if components.count >= 4 {
            for i in stride(from: components.count - 2, through: 1, by: -1) {
                let trimmedCol = components[i].trimmingCharacters(in: .whitespaces)
                let trimmedLine = components[i - 1].trimmingCharacters(in: .whitespaces)
                if let colNum = Int(trimmedCol), let lineNum = Int(trimmedLine) {
                    let file = components[0 ..< (i - 1)].joined(separator: ":")
                    if !file.isEmpty && (file.contains("/") || file.contains(".")) {
                        let message = components[(i + 1)...].joined(separator: ":").trimmingCharacters(
                            in: .whitespaces
                        )
                        return (file: file, line: lineNum, column: colNum, message: message)
                    }
                }
            }
        }

        if components.count >= 3 {
            for i in stride(from: components.count - 1, through: 1, by: -1) {
                let trimmedLine = components[i - 1].trimmingCharacters(in: .whitespaces)
                if let lineNum = Int(trimmedLine) {
                    let file = components[0 ..< (i - 1)].joined(separator: ":")
                    if !file.isEmpty && (file.contains("/") || file.contains(".")) {
                        let message = components[i...].joined(separator: ":").trimmingCharacters(
                            in: .whitespaces
                        )
                        return (file: file, line: lineNum, column: nil, message: message)
                    }
                }
            }
        }

        return (file: nil, line: nil, column: nil, message: content)
    }

    private func parseXcbeautifyDiagnosticAsError(_ content: String) -> BuildError {
        let (file, line, column, message) = parseXcbeautifyDiagnostic(content)
        return BuildError(file: file, line: line, message: message, column: column)
    }

    private func parseXcbeautifyDiagnosticAsWarning(_ content: String) -> BuildWarning {
        let (file, line, _, message) = parseXcbeautifyDiagnostic(content)
        return BuildWarning(file: file, line: line, message: message)
    }

    /// Parses `::error …::<message>` and `::warning …::<message>` from xcbeautify's GitHub Actions
    /// renderer. Other workflow commands (`::notice`, `::group::`) are not diagnostics.
    private func parseXcbeautifyWorkflowCommand(_ line: String) -> ParseEvent? {
        let isError: Bool
        let command: Substring
        if line.hasPrefix(XCBeautifySymbols.workflowError) {
            isError = true
            command = line.dropFirst(XCBeautifySymbols.workflowError.count)
        } else if line.hasPrefix(XCBeautifySymbols.workflowWarning) {
            isError = false
            command = line.dropFirst(XCBeautifySymbols.workflowWarning.count)
        } else {
            return nil
        }

        // xcbeautify writes `::error ::…` without a location, and GitHub documents `::error::…`.
        guard command.first == " " || command.hasPrefix(XCBeautifySymbols.workflowMessageSeparator),
            let separator = command.range(of: XCBeautifySymbols.workflowMessageSeparator)
        else { return nil }

        let location = Self.workflowCommandLocation(command[..<separator.lowerBound].drop(while: { $0 == " " }))
        let rawMessage = command[separator.upperBound...]
        let message = rawMessage.trimmingCharacters(in: .whitespaces)

        // The renderer writes a failing test as an error too. It indents an XCTest failure as the
        // terminal renderer does, and ends a Swift Testing failure with its issue count.
        if isError,
            rawMessage.hasPrefix(XCBeautifySymbols.indent) || rawMessage.hasSuffix(XCBeautifySymbols.issuesSuffix),
            let failure = parseXcbeautifyFailedTest(Substring(message))
        {
            return .testFailed(
                FailedTest(
                    test: failure.test,
                    message: failure.message,
                    file: failure.file ?? location.file,
                    line: failure.line ?? location.line,
                    duration: failure.duration
                )
            )
        }

        if isError {
            return .error(
                BuildError(file: location.file, line: location.line, message: message, column: location.column)
            )
        }
        return .warning(BuildWarning(file: location.file, line: location.line, message: message))
    }

    /// Reads `file=<path>,line=<n>,col=<n>`, where `line` and `col` are optional. xcbeautify does not
    /// escape the path, so the numbers are read from the end and a comma in the path stays in it.
    private static func workflowCommandLocation(_ properties: Substring) -> (
        file: String?, line: Int?, column: Int?
    ) {
        guard properties.hasPrefix(XCBeautifySymbols.workflowFileKey) else { return (nil, nil, nil) }
        var path = properties.dropFirst(XCBeautifySymbols.workflowFileKey.count)

        var column: Int?
        if let key = path.range(of: XCBeautifySymbols.workflowColumnKey, options: .backwards),
            let value = Int(path[key.upperBound...])
        {
            column = value
            path = path[..<key.lowerBound]
        }

        var line: Int?
        if let key = path.range(of: XCBeautifySymbols.workflowLineKey, options: .backwards),
            let value = Int(path[key.upperBound...])
        {
            line = value
            path = path[..<key.lowerBound]
        }

        return (path.isEmpty ? nil : String(path), line, column)
    }

    /// Reads what follows `✔ `. A pass always carries its duration, so Tuist's `✔ Success` at the
    /// end of a command is not a test, and a raw Swift Testing line goes to the Swift Testing parser.
    private func parseXcbeautifyPassedTest(_ content: Substring) -> (name: String, duration: Double?)? {
        guard let (head, duration) = Self.xcbeautifyDuration(in: content) else { return nil }
        let name = Self.xcbeautifyTestName(head, dropping: XCBeautifySymbols.passedSuffix)
        return name.isEmpty ? nil : (name, duration)
    }

    /// Reads what follows `✖ `: `<test>, <reason>` (an XCTest assertion), `<file>:<line>, <reason>`
    /// (a UI test), or a name with a duration (Swift Testing, parallel testing). Tuist's own
    /// `✖ Error` is none of them.
    private func parseXcbeautifyFailedTest(_ content: Substring) -> FailedTest? {
        if content.hasPrefix(XcodebuildSymbols.restartingAfter) { return nil }

        if let (head, duration) = Self.xcbeautifyDuration(in: content) {
            let name = Self.xcbeautifyTestName(head, dropping: XCBeautifySymbols.failedSuffix)
            if name.isEmpty { return nil }
            return FailedTest(test: name, message: "Test failed", file: nil, line: nil, duration: duration)
        }

        // A test's name is one word, and a reason is free text.
        guard let separator = content.range(of: XCBeautifySymbols.reasonSeparator) else { return nil }
        let subject = content[..<separator.lowerBound]
        let reason = String(content[separator.upperBound...])
        guard !subject.isEmpty, !subject.contains(" ") else { return nil }

        if subject.contains("/"), let colon = subject.lastIndex(of: ":"),
            let line = Int(subject[subject.index(after: colon)...])
        {
            let file = String(subject[..<colon])
            return FailedTest(test: XcodebuildSymbols.unnamedTestFailure, message: reason, file: file, line: line)
        }
        return FailedTest(test: String(subject), message: reason, file: nil, line: nil)
    }

    /// Splits `<head> (<t> seconds)`, and Swift Testing's `<head> (<t> seconds) <n> issue(s)`, into
    /// the head and the duration. Returns `nil` for any other shape.
    private static func xcbeautifyDuration(in content: Substring) -> (head: Substring, duration: Double?)? {
        var body = content
        if body.hasSuffix(XCBeautifySymbols.issuesSuffix) {
            body = body.dropLast(XCBeautifySymbols.issuesSuffix.count)
            let count = body.reversed().prefix(while: \.isNumber).count
            guard count > 0 else { return nil }
            body = body.dropLast(count)
            guard body.last == " " else { return nil }
            body = body.dropLast()
        }

        guard body.hasSuffix(XCBeautifySymbols.durationClose),
            let open = body.range(of: XCBeautifySymbols.durationOpen, options: .backwards),
            let seconds = Double(body[open.upperBound...].dropLast(XCBeautifySymbols.durationClose.count))
        else { return nil }
        return (body[..<open.lowerBound], finiteDuration(seconds))
    }

    /// `[<Suite>] <test> on '<device>'` becomes `<Suite>.<test>`. `suffix` is the ` passed` or
    /// ` failed` of the older `<test> passed (<t> seconds)` shape.
    private static func xcbeautifyTestName(_ head: Substring, dropping suffix: String) -> String {
        var name = head
        if name.hasSuffix(suffix) { name = name.dropLast(suffix.count) }
        if name.hasSuffix("'"), let device = name.range(of: XCBeautifySymbols.deviceInfix, options: .backwards) {
            name = name[..<device.lowerBound]
        }
        if name.hasPrefix(XCBeautifySymbols.suiteOpen), let close = name.range(of: XCBeautifySymbols.suiteClose) {
            return name[name.index(after: name.startIndex) ..< close.lowerBound] + "." + name[close.upperBound...]
        }
        return String(name)
    }

    // MARK: - Error / Warning Parsing

    /// A literal marker kept in both forms so the search never re-encodes it per line.
    struct UTF8Needle: Sendable {
        let bytes: [UInt8]
        let text: String

        init(_ text: String) {
            self.bytes = Array(text.utf8)
            self.text = text
        }
    }

    static let warningFormatNeedle = UTF8Needle(XcodebuildSymbols.warningFormat)
    static let errorFormatNeedle = UTF8Needle(XcodebuildSymbols.errorFormat)
    static let compilerFatalErrorFormatNeedle = UTF8Needle(XcodebuildSymbols.compilerFatalErrorFormat)
    static let noteFormatNeedle = UTF8Needle(XcodebuildSymbols.noteFormat)
    static let xctestBundleNeedle = UTF8Needle(".xctest")

    /// Byte-exact substring search. `String.range(of:)` is Unicode-aware and dominates the
    /// profile when every line of a large log runs several searches.
    static func range(of needle: UTF8Needle, in line: String) -> Range<String.Index>? {
        let marker = needle.bytes
        if let byteOffset = line.utf8.withContiguousStorageIfAvailable({ bytes in
            guard bytes.count >= marker.count else { return -1 }

            for start in 0 ... (bytes.count - marker.count) where bytes[start] == marker[0] {
                var offset = 1
                while offset < marker.count, bytes[start + offset] == marker[offset] {
                    offset += 1
                }
                if offset == marker.count { return start }
            }
            return -1
        }) {
            guard byteOffset >= 0 else { return nil }
            let utf8 = line.utf8
            let lowerBound = utf8.index(utf8.startIndex, offsetBy: byteOffset)
            let upperBound = utf8.index(lowerBound, offsetBy: marker.count)
            return lowerBound ..< upperBound
        }

        return line.range(of: needle.text, options: .literal)
    }

    static func contains(_ needle: UTF8Needle, in line: String) -> Bool {
        range(of: needle, in: line) != nil
    }

    /// Splits the `file:line` prefix that precedes a diagnostic marker.
    private func parseFileAndLine(_ prefix: Substring) -> (file: Substring, line: Int?) {
        guard let finalColon = prefix.lastIndex(of: ":"),
            let number = Int(prefix[prefix.index(after: finalColon)...])
        else {
            return (withoutIndentation(prefix), nil)
        }
        return (withoutIndentation(prefix[..<finalColon]), number)
    }

    /// Rejects a duration that is not a finite number. `Double("inf")` and `Double("nan")` both
    /// parse, and a non-finite value cannot be encoded as JSON — it would turn the whole result
    /// into an encoding error at the very end of a build.
    private static func finiteDuration(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    /// Drops the indentation in front of a diagnostic's path. Xcode's own build logs nest each
    /// diagnostic under the task that emitted it, and that leading whitespace is not part of the
    /// file path — keeping it would hand callers a path nothing can open.
    private func withoutIndentation(_ file: Substring) -> Substring {
        var result = file
        while let first = result.first, first == " " || first == "\t" {
            result = result.dropFirst()
        }
        return result
    }

    /// Splits the `file:line:column` prefix that precedes a diagnostic marker.
    private func parseLocation(_ prefix: Substring) -> (file: Substring, line: Int?, column: Int?) {
        let (withoutFinal, finalNumber) = parseFileAndLine(prefix)
        guard let column = finalNumber else { return (withoutIndentation(prefix), nil, nil) }

        let (file, lineNumber) = parseFileAndLine(withoutFinal)
        guard let lineNumber else { return (withoutIndentation(withoutFinal), column, nil) }
        return (file, lineNumber, column)
    }

    private func isJSONLikeLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") || trimmed.hasPrefix("}")
            || trimmed.hasPrefix("]")
        {
            return true
        }
        if trimmed.hasPrefix("\"") && trimmed.contains("\" :") { return true }
        if line.contains("\\\"") && line.contains("\"") && line.contains(":") { return true }
        if line.hasPrefix(" ") || line.hasPrefix("\t") {
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("}") || trimmed.hasPrefix("[")
                || trimmed.hasPrefix("]")
            {
                return true
            }
            if trimmed.hasPrefix("\"") && trimmed.contains("\" :") { return true }
        }
        if line.contains("error:") {
            if trimmed.hasPrefix("\"") && trimmed.contains(":") { return true }
            if (line.hasPrefix(" ") || line.hasPrefix("\t")) && trimmed.hasPrefix("\"") { return true }
            if !trimmed.hasPrefix("error:") {
                let hasQuotedStrings = line.contains("\"") && line.contains(":")
                let hasEscapedContent = line.contains("\\") && line.contains("\"")
                if hasEscapedContent && hasQuotedStrings && !line.contains("file:")
                    && !line.contains(".swift:") && !line.contains(".m:") && !line.contains(".h:")
                {
                    return true
                }
            }
        }
        return false
    }

    /// True for a `file:line:col: <marker>` header. The location test rejects tool output such as
    /// `swiftgen: error: …`, which never echoes source.
    private func isLocatedHeader(_ line: String, _ needle: UTF8Needle) -> Bool {
        guard let range = Self.range(of: needle, in: line) else { return false }
        return parseLocation(line[..<range.lowerBound]).line != nil
    }

    /// True for the `      ^~~~~` line that closes a source-context block. The last byte is a
    /// cheap gate: every indented log line reaches this test.
    private static func isCaretLine(_ line: String) -> Bool {
        guard let last = line.utf8.last,
            last == UInt8(ascii: "^") || last == UInt8(ascii: "~")
        else { return false }

        var sawCaret = false
        for byte in line.utf8 {
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "~"):
                continue
            case UInt8(ascii: "^"):
                sawCaret = true
            default:
                return false
            }
        }
        return sawCaret
    }

    private func parseError(_ line: String, checkJSON: Bool) -> BuildError? {
        if checkJSON && isJSONLikeLine(line) { return nil }
        if isRuntimeLogNoise(line) { return nil }
        if line.hasPrefix(" "), line.contains("|") || line.contains("`") { return nil }

        if let errorRange = Self.range(of: Self.errorFormatNeedle, in: line)
            ?? Self.range(of: Self.compilerFatalErrorFormatNeedle, in: line)
        {
            let location = parseLocation(line[..<errorRange.lowerBound])
            return BuildError(
                file: String(location.file),
                line: location.line,
                message: String(line[errorRange.upperBound...]),
                column: location.column
            )
        }

        if let fatalRange = line.range(of: XcodebuildSymbols.fatalErrorFormat) {
            let (file, lineNumber) = parseFileAndLine(line[..<fatalRange.lowerBound])
            return BuildError(
                file: String(file),
                line: lineNumber,
                message: String(line[fatalRange.upperBound...]),
                column: nil
            )
        }

        if line.hasSuffix(XcodebuildSymbols.fatalErrorSuffix), !line.contains(" xctest[") {
            let beforeFatal = line.dropLast(XcodebuildSymbols.fatalErrorSuffix.count)
            let (file, lineNumber) = parseFileAndLine(beforeFatal)
            if let lineNumber {
                return BuildError(
                    file: String(file),
                    line: lineNumber,
                    message: "Fatal error",
                    column: nil
                )
            }
        }

        if line.hasPrefix(XcodebuildSymbols.emojiError + " ") {
            return BuildError(file: nil, line: nil, message: String(line.dropFirst(2)), column: nil)
        }

        if line.hasPrefix("error: ") {
            return BuildError(file: nil, line: nil, message: String(line.dropFirst(7)), column: nil)
        }

        if line.hasPrefix("fatal error: ") {
            return BuildError(file: nil, line: nil, message: String(line.dropFirst(13)), column: nil)
        }

        if line.contains("Command PhaseScriptExecution failed with a nonzero exit") {
            return BuildError(file: nil, line: nil, message: line, column: nil)
        }

        return nil
    }

    private func parseWarning(_ line: String, checkJSON: Bool) -> BuildWarning? {
        if checkJSON && isJSONLikeLine(line) { return nil }
        if isRuntimeLogNoise(line) { return nil }
        if line.hasPrefix(" "), line.contains("|") || line.contains("`") { return nil }

        if let warningRange = Self.range(of: Self.warningFormatNeedle, in: line) {
            let location = parseLocation(line[..<warningRange.lowerBound])
            return BuildWarning(
                file: String(location.file),
                line: location.line,
                message: String(line[warningRange.upperBound...]),
                column: location.column
            )
        }

        if line.hasPrefix("warning: ") {
            return BuildWarning(file: nil, line: nil, message: String(line.dropFirst(9)))
        }

        return nil
    }

    private func parseRuntimeWarning(_ line: String) -> BuildWarning? {
        if line.contains(": warning:") || line.contains(": error:") { return nil }
        guard line.hasPrefix("/"), line.contains(XcodebuildSymbols.swiftFilePattern) else { return nil }
        if line.contains("|") || line.contains("`-") { return nil }

        guard let swiftColonRange = line.range(of: ".swift:") else { return nil }
        let afterColon = line[swiftColonRange.upperBound...]

        var lineNumEnd = afterColon.startIndex
        while lineNumEnd < afterColon.endIndex, afterColon[lineNumEnd].isNumber {
            lineNumEnd = afterColon.index(after: lineNumEnd)
        }

        guard lineNumEnd > afterColon.startIndex, lineNumEnd < afterColon.endIndex,
            afterColon[lineNumEnd] == " "
        else { return nil }

        guard let lineNum = Int(String(afterColon[..<lineNumEnd])) else { return nil }

        let file = String(line[..<swiftColonRange.lowerBound]) + ".swift"
        let message = String(afterColon[afterColon.index(after: lineNumEnd)...])
        guard !message.isEmpty else { return nil }

        return BuildWarning(
            file: file,
            line: lineNum,
            message: message,
            type: detectRuntimeWarningType(message: message)
        )
    }

    private func detectRuntimeWarningType(message: String) -> WarningType {
        let swiftuiKeywords = [
            "Accessing Environment",
            "Accessing StateObject",
            "StateObject's wrappedValue",
            "Publishing changes from background",
            "Publishing changes from within view",
            "Modifying state during view update",
            "will always read the default value",
        ]
        return swiftuiKeywords.contains(where: { message.contains($0) }) ? .swiftui : .runtime
    }

    // MARK: - Test Parsing

    private func parsePassedTest(_ line: String) -> (name: String, duration: Double?)? {
        let isStandardPassed =
            line.hasPrefix(XcodebuildSymbols.testCasePrefix)
            && line.contains(XcodebuildSymbols.testPassedSuffix)
        let isParallelPassed =
            line.hasPrefix(XcodebuildSymbols.testCaseLowerPrefix)
            && line.contains(XcodebuildSymbols.testPassedOnSuffix)

        if isStandardPassed || isParallelPassed {
            let prefixLength = XcodebuildSymbols.testCasePrefix.count
            let startIndex = line.index(line.startIndex, offsetBy: prefixLength)
            let passedPattern =
                isParallelPassed
                ? XcodebuildSymbols.testPassedOnSuffix : XcodebuildSymbols.testPassedSuffix
            guard let endQuote = line.range(of: passedPattern) else { return nil }
            let testName = String(line[startIndex ..< endQuote.lowerBound])

            var duration: Double?
            if let lastParen = line.range(of: "(", options: .backwards),
                let secondsEnd = line.range(of: XcodebuildSymbols.secondsKeyword, options: .backwards),
                lastParen.upperBound <= secondsEnd.lowerBound
            {
                duration = Self.finiteDuration(Double(String(line[lastParen.upperBound ..< secondsEnd.lowerBound])))
            }
            return (testName, duration)
        }

        // A function name is shared by every suite that declares it, so a pass reported under one
        // would meet another suite's failure under the same name and report a flaky test.
        if let report = Self.parseSwiftTestingReport(line), report.outcome == .passed, !report.isFunctionName {
            return (report.name, report.duration)
        }

        return nil
    }

    // MARK: - Swift Testing per-test reports

    enum SwiftTestingOutcome {
        case started
        case passed
        case failed
        case skipped
    }

    struct SwiftTestingReport {
        let name: String
        let outcome: SwiftTestingOutcome
        /// How many tests the line accounts for. One, unless the test is parameterised.
        let cases: Int
        let duration: Double?
        /// The test has no display name, so the line names its function (`roundTrip()`) without
        /// the suite that declares it.
        let isFunctionName: Bool
    }

    /// Reads one of Swift Testing's per-test lines:
    ///
    /// ```text
    ///   ◇ Test "Addition operation" started.
    ///   ✔ Test "Addition operation" with 4 test cases passed after 0.012 seconds.
    ///   ✘ Test "Intentional failure" failed after 0.011 seconds with 1 issue.
    ///   ➜ Test requiresService() skipped: "Requires an external service."
    /// ```
    ///
    /// The leading glyph varies by platform and Xcode indents the line under the task that emitted
    /// it, so the shape of the line is matched rather than a prefix. Nothing before `Test "` may
    /// carry a letter, which keeps prose that quotes such a line from being read as one.
    /// `◇ Test case passing 1 argument n → 1 (Swift.Int) to param(n:) started.`, with any glyph,
    /// and `passed after …` or `failed after …` in place of `started.` The line has the shape of a
    /// report: nothing before `Test ` carries a letter.
    static func isSwiftTestingCaseLine(_ line: String) -> Bool {
        guard let testRange = line.range(of: "Test ") else { return false }
        return line[testRange.upperBound...].hasPrefix(XcodebuildSymbols.swiftTestingCasePrefix)
            && !line[..<testRange.lowerBound].contains(where: { $0.isLetter })
    }

    static func parseSwiftTestingReport(_ line: String) -> SwiftTestingReport? {
        guard let testRange = line.range(of: "Test ") else { return nil }
        guard !line[..<testRange.lowerBound].contains(where: { $0.isLetter }) else { return nil }

        let remainder = line[testRange.upperBound...]
        // `Test run with …` is the run summary, `Test Case '…'` is XCTest, and
        // `Test case passing … to "X" started.` reports one case of a parameterised test — whose
        // function-level line is counted instead, so counting both would double it.
        guard !remainder.hasPrefix("run with "), !remainder.lowercased().hasPrefix("case ") else {
            return nil
        }
        guard let (name, tail, isFunctionName) = swiftTestingName(in: remainder) else { return nil }

        if tail.hasPrefix(XcodebuildSymbols.skippedKeyword + ".")
            || tail.hasPrefix(XcodebuildSymbols.skippedKeyword + ":")
        {
            return SwiftTestingReport(
                name: name,
                outcome: .skipped,
                cases: 1,
                duration: nil,
                isFunctionName: isFunctionName
            )
        }
        let cases = parameterisedCaseCount(in: tail) ?? 1
        if tail.contains(" started.") {
            return SwiftTestingReport(
                name: name,
                outcome: .started,
                cases: cases,
                duration: nil,
                isFunctionName: isFunctionName
            )
        }
        if let passed = tail.range(of: " passed after ") {
            return SwiftTestingReport(
                name: name,
                outcome: .passed,
                cases: cases,
                duration: seconds(in: tail[passed.upperBound...]),
                isFunctionName: isFunctionName
            )
        }
        if let failed = tail.range(of: " failed after ") {
            return SwiftTestingReport(
                name: name,
                outcome: .failed,
                cases: cases,
                duration: seconds(in: tail[failed.upperBound...]),
                isFunctionName: isFunctionName
            )
        }
        // `recorded an issue at …` is how a failing test is first reported; the `failed after`
        // line follows, and counting by name makes the pair one failure.
        if tail.contains(XcodebuildSymbols.recordedIssue) {
            return SwiftTestingReport(
                name: name,
                outcome: .failed,
                cases: cases,
                duration: nil,
                isFunctionName: isFunctionName
            )
        }

        return nil
    }

    /// Reads the test's name at the start of `remainder`: `"Display name"` without its quotes, or a
    /// function name followed by a space (`roundTrip() `). The tail starts after the name and after
    /// any `(aka 'function()')`.
    private static func swiftTestingName(
        in remainder: Substring
    ) -> (name: String, tail: String, isFunctionName: Bool)? {
        let name: String
        var tail: Substring
        let isFunctionName = !remainder.hasPrefix("\"")
        if remainder.hasPrefix("\"") {
            let nameStart = remainder.index(after: remainder.startIndex)
            guard let quoteEnd = remainder[nameStart...].firstIndex(of: "\"") else { return nil }
            name = String(remainder[nameStart ..< quoteEnd])
            tail = remainder[remainder.index(after: quoteEnd)...]
        } else if let nameEnd = remainder.range(of: XcodebuildSymbols.swiftTestingFunctionNameSuffix) {
            let endIndex = remainder.index(after: nameEnd.lowerBound)
            name = String(remainder[..<endIndex])
            tail = remainder[endIndex...]
        } else {
            return nil
        }
        guard !name.isEmpty else { return nil }

        if tail.hasPrefix(XcodebuildSymbols.swiftTestingAliasPrefix) {
            guard let aliasEnd = tail.range(of: XcodebuildSymbols.swiftTestingAliasSuffix) else { return nil }
            tail = tail[aliasEnd.upperBound...]
        }
        return (name, String(tail), isFunctionName)
    }

    /// `with 4 test cases passed after …` → 4.
    private static func parameterisedCaseCount(in tail: String) -> Int? {
        guard let with = tail.range(of: " with "), let cases = tail.range(of: " test case") else {
            return nil
        }
        guard with.upperBound <= cases.lowerBound else { return nil }
        return Int(tail[with.upperBound ..< cases.lowerBound].trimmingCharacters(in: .whitespaces))
    }

    private static func seconds(in text: Substring) -> Double? {
        guard let secondsRange = text.range(of: " seconds") else { return nil }
        return Self.finiteDuration(Double(text[..<secondsRange.lowerBound].trimmingCharacters(in: .whitespaces)))
    }

    private mutating func tallySwiftTestingOutcome(_ line: String) -> SwiftTestingOutcome? {
        guard let report = Self.parseSwiftTestingReport(line) else { return nil }
        tally(report)
        return report.outcome
    }

    private mutating func tally(_ report: SwiftTestingReport) {
        switch report.outcome {
        case .started:
            startedSwiftTestingTests.insert(report.name)
        case .passed:
            if lastStartedTestName == report.name { lastStartedTestName = nil }
            if report.isFunctionName, let duration = report.duration {
                swiftTestingFunctionPassDurations[report.name] = max(
                    swiftTestingFunctionPassDurations[report.name] ?? 0,
                    duration
                )
            }
            guard seenSwiftTestingOutcomes.insert(report.name).inserted else { return }
            swiftTestingPassedCases += report.cases
        case .failed:
            if lastStartedTestName == report.name { lastStartedTestName = nil }
            swiftTestingFailedTestsInRun.insert(report.name)
            guard seenSwiftTestingOutcomes.insert(report.name).inserted else { return }
            swiftTestingFailedCases += report.cases
        case .skipped:
            seenSwiftTestingOutcomes.insert(report.name)
            guard seenSwiftTestingSkippedTests.insert(report.name).inserted else { return }
            swiftTestingSkippedCases += report.cases
            if lastStartedTestName == report.name { lastStartedTestName = nil }
        }
    }

    /// xcbeautify writes a Swift Testing result without the word `Test` (`✔ passes() (0.001 seconds)`,
    /// `✖ "Display name" (0.001 seconds) 1 issue(s)`), so the Swift Testing parser never reads it.
    /// Count it as that parser would, and name it as that parser names the test's issue, so the two
    /// merge. An XCTest name has no parenthesis or quote (`testLogin`, `LoginTests.testLogin`).
    private mutating func recordingXcbeautifySwiftTestingResult(_ event: ParseEvent) -> ParseEvent {
        let rendered: String
        let outcome: SwiftTestingOutcome
        switch event {
        case .testPassed(let name, _):
            (rendered, outcome) = (name, .passed)
        case .testFailed(let failure):
            (rendered, outcome) = (failure.test, .failed)
        default:
            return event
        }
        // The function-name rule needs the space that follows the name in Swift Testing's own lines.
        guard let (name, tail, isFunctionName) = Self.swiftTestingName(in: Substring(rendered + " ")) else {
            return event
        }

        let cases = Self.parameterisedCaseCount(in: tail) ?? 1
        tally(
            SwiftTestingReport(
                name: name,
                outcome: outcome,
                cases: cases,
                duration: nil,
                isFunctionName: isFunctionName
            )
        )

        switch event {
        case .testPassed(_, let duration):
            return .testPassed(name: name, duration: duration)
        case .testFailed(let failure):
            return .testFailed(
                FailedTest(
                    test: name,
                    message: failure.message,
                    file: failure.file,
                    line: failure.line,
                    duration: failure.duration
                )
            )
        default:
            return event
        }
    }

    private func parseFailedTest(_ line: String) -> FailedTest? {
        if let errorRange = line.range(of: XcodebuildSymbols.xctestFailureFormat),
            let bracketEnd = line.range(
                of: XcodebuildSymbols.xctestFailureMessageSeparator,
                range: errorRange.upperBound ..< line.endIndex
            )
        {
            let beforeError = String(line[..<errorRange.lowerBound])
            let testName = String(line[errorRange.upperBound ..< bracketEnd.lowerBound])
            let message = String(line[bracketEnd.upperBound...])
            let components = beforeError.split(separator: ":", omittingEmptySubsequences: false)
            if components.count >= 2, let lineNum = Int(components[components.count - 1]) {
                let file = components[0 ..< (components.count - 1)].joined(separator: ":")
                return FailedTest(
                    test: testName,
                    message: message,
                    file: String(withoutIndentation(Substring(file))),
                    line: lineNum
                )
            }
        }

        if line.contains("XCTAssertEqual failed") || line.contains("XCTAssertTrue failed")
            || line.contains("XCTAssertFalse failed")
        {
            if let bracketStart = line.range(of: "-["),
                let bracketEnd = line.range(of: "]", range: bracketStart.upperBound ..< line.endIndex)
            {
                let testName = String(line[bracketStart.upperBound ..< bracketEnd.lowerBound])
                return FailedTest(
                    test: testName,
                    message: line.trimmingCharacters(in: .whitespaces),
                    file: nil,
                    line: nil
                )
            }
            // `<file>:test failure:<message>` — Xcode restating a failure it reports in full
            // elsewhere in the transcript. Parsed rather than swallowed: when it is the only
            // rendering present, its file and message are all there is.
            if let marker = line.range(of: XcodebuildSymbols.testFailureRestatement) {
                let file = String(withoutIndentation(line[..<marker.lowerBound]))
                return FailedTest(
                    test: XcodebuildSymbols.unnamedTestFailure,
                    message: String(line[marker.upperBound...]).trimmingCharacters(in: .whitespaces),
                    file: file.isEmpty ? nil : file,
                    line: nil
                )
            }

            return FailedTest(
                test: XcodebuildSymbols.unnamedTestFailure,
                message: line.trimmingCharacters(in: .whitespaces),
                file: nil,
                line: nil
            )
        }

        let isStandardFailed =
            line.hasPrefix(XcodebuildSymbols.testCasePrefix)
            && line.contains(XcodebuildSymbols.testFailedSuffix)
        let isParallelFailed =
            line.hasPrefix(XcodebuildSymbols.testCaseLowerPrefix)
            && line.contains(XcodebuildSymbols.testFailedOnSuffix)

        if isStandardFailed || isParallelFailed {
            let prefixLength = XcodebuildSymbols.testCasePrefix.count
            let startIndex = line.index(line.startIndex, offsetBy: prefixLength)
            let failedPattern =
                isParallelFailed
                ? XcodebuildSymbols.testFailedOnSuffix : XcodebuildSymbols.testFailedSuffix
            guard let endQuote = line.range(of: failedPattern) else { return nil }
            let test = String(line[startIndex ..< endQuote.lowerBound])

            var duration: Double?
            if let lastParen = line.range(of: "(", options: .backwards),
                let secondsEnd = line.range(of: XcodebuildSymbols.secondsKeyword, options: .backwards),
                lastParen.upperBound <= secondsEnd.lowerBound
            {
                duration = Self.finiteDuration(Double(String(line[lastParen.upperBound ..< secondsEnd.lowerBound])))
            }

            let message = duration.map { String(format: "%.3f seconds", $0) } ?? "failed"
            return FailedTest(test: test, message: message, file: nil, line: nil, duration: duration)
        }

        if let testStart = line.range(of: "Test ") {
            let afterTestStr = line[testStart.upperBound...]
            if !afterTestStr.hasPrefix("run with ") && !afterTestStr.hasPrefix("Case ") {
                if let (testName, nameEnd) = extractSwiftTestingName(
                    from: line,
                    after: testStart.upperBound
                ) {
                    let afterName = line[nameEnd...]

                    if let issue = afterName.firstMatch(of: Self.swiftTestingIssueRegex),
                        let lineNum = Int(issue.3)
                    {
                        var failure = FailedTest(
                            test: testName,
                            message: issue.4.trimmingCharacters(in: .whitespacesAndNewlines),
                            file: String(withoutIndentation(issue.2)),
                            line: lineNum
                        )
                        if let arguments = issue.1 { failure.arguments = [String(arguments)] }
                        return failure
                    }

                    if let failedAfter = afterName.range(of: " failed after ") {
                        var duration: Double?
                        let afterFailed = line[failedAfter.upperBound...]
                        if let secondsRange = afterFailed.range(of: " seconds") {
                            duration = Self.finiteDuration(Double(String(afterFailed[..<secondsRange.lowerBound])))
                        }
                        return FailedTest(
                            test: testName,
                            message: "Test failed",
                            file: nil,
                            line: nil,
                            duration: duration
                        )
                    }
                }
            }
        }

        if line.hasPrefix("❌ "), let parenStart = line.range(of: " ("),
            let parenEnd = line.range(of: ")", options: .backwards)
        {
            let startIndex = line.index(line.startIndex, offsetBy: 2)
            let test = String(line[startIndex ..< parenStart.lowerBound])
            let message = String(line[parenStart.upperBound ..< parenEnd.lowerBound])
            return FailedTest(test: test, message: message, file: nil, line: nil)
        }

        if line.hasSuffix(") failed") || line.hasSuffix(") failed."),
            let parenStart = line.range(of: " ("),
            let parenEnd = line.range(of: ") failed", options: .backwards)
        {
            let test = String(line[..<parenStart.lowerBound])
            let message = String(line[parenStart.upperBound ..< parenEnd.lowerBound])
            return FailedTest(test: test, message: message, file: nil, line: nil)
        }

        return nil
    }

    // MARK: - Swift Testing name extraction

    private func extractSwiftTestingName(
        from line: String,
        after startIndex: String.Index
    ) -> (name: String, endIndex: String.Index)? {
        let afterTest = line[startIndex...]

        if afterTest.hasPrefix("\"") {
            let nameStart = line.index(after: startIndex)
            if let quoteEnd = line[nameStart...].firstIndex(of: "\"") {
                return (String(line[nameStart ..< quoteEnd]), line.index(after: quoteEnd))
            }
        }

        if let nameEnd = afterTest.range(of: XcodebuildSymbols.swiftTestingFunctionNameSuffix) {
            let endIndex = afterTest.index(after: nameEnd.lowerBound)
            return (String(afterTest[..<endIndex]), endIndex)
        }

        let endMarkers = [" recorded", " failed", " passed", " started"]
        for marker in endMarkers {
            if let markerRange = afterTest.range(of: marker) {
                let name = String(line[startIndex ..< markerRange.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                return (name, markerRange.lowerBound)
            }
        }

        return nil
    }

    // MARK: - Build / Test Time

    private func bracketedTime(_ line: String) -> ParseEvent? {
        if let bracketStart = line.range(of: "[", options: .backwards),
            let bracketEnd = line.range(of: "]", options: .backwards),
            bracketStart.lowerBound < bracketEnd.lowerBound
        {
            return .buildTime(String(line[bracketStart.upperBound ..< bracketEnd.lowerBound]))
        }
        return nil
    }

    private mutating func parseBuildAndTestTime(_ line: String) -> ParseEvent? {
        if line.contains(XcodebuildSymbols.testFailed) {
            sawTestRunFailed = true
            return .testRunFailed
        }

        if line.contains(XcodebuildSymbols.succeededMarkerSuffix) {
            sawSuccessMarker = true
            return bracketedTime(line)
        }

        if line.contains(XcodebuildSymbols.failedMarkerSuffix) {
            sawFailureMarker = true
            // A dead test executor also ends the test that was still in flight.
            if line.contains(XcodebuildSymbols.testExecuteFailed) { sawTestRunFailed = true }
            return bracketedTime(line)
        }

        if line.hasPrefix(XcodebuildSymbols.buildComplete) {
            sawSuccessMarker = true
            if let parenStart = line.range(of: "("),
                let parenEnd = line.range(of: ")"),
                parenStart.lowerBound < parenEnd.lowerBound
            {
                return .buildTime(String(line[parenStart.upperBound ..< parenEnd.lowerBound]))
            }
            return nil
        }

        if line.hasPrefix(XcodebuildSymbols.buildSucceededInPrefix) {
            sawSuccessMarker = true
            return .buildTime(String(line.dropFirst(XcodebuildSymbols.buildSucceededInPrefix.count)))
        }

        if line.hasPrefix(XcodebuildSymbols.buildFailedAfterPrefix) {
            sawFailureMarker = true
            return .buildTime(String(line.dropFirst(XcodebuildSymbols.buildFailedAfterPrefix.count)))
        }

        // XCTest "Executed N tests" summary
        let trimmedLine = line.trimmingCharacters(in: .whitespaces)
        if trimmedLine.hasPrefix("Executed "), let withRange = trimmedLine.range(of: ", with ") {
            var executedCount: Int?
            let afterExecuted = trimmedLine[
                trimmedLine.index(trimmedLine.startIndex, offsetBy: 9) ..< withRange.lowerBound
            ]
            if let countStr = afterExecuted.split(separator: " ").first,
                let total = Int(countStr)
            {
                executedCount = total
            }

            // XCTest counts a skipped test as executed (`Executed 10 tests, with 1 test skipped and
            // 5 failures`). It neither passed nor failed, so it is not in the count.
            let afterWith = String(trimmedLine[withRange.upperBound...])
            if let skippedRange = afterWith.range(of: XcodebuildSymbols.skippedKeyword) {
                let words = afterWith[..<skippedRange.lowerBound].split(separator: " ")
                if words.count >= 2, let skipped = Int(words[words.count - 2]), let executed = executedCount {
                    executedCount = max(executed - skipped, 0)
                }
            }

            var failureCount: Int = 0
            if let failureRange = afterWith.range(of: " failure") {
                let beforeFailure = afterWith[..<failureRange.lowerBound]
                if let lastWord = beforeFailure.split(separator: " ").last,
                    let failures = Int(lastWord)
                {
                    failureCount = failures
                }
            }

            var duration: Double = 0
            if let inRange = trimmedLine.range(
                of: " in ",
                range: withRange.upperBound ..< trimmedLine.endIndex
            ) {
                let afterIn = trimmedLine[inRange.upperBound...]
                let durationStr: String
                if let parenStart = afterIn.range(of: " (") {
                    durationStr = String(afterIn[..<parenStart.lowerBound])
                } else if let secondsRange = afterIn.range(of: " seconds", options: .backwards) {
                    durationStr = String(afterIn[..<secondsRange.lowerBound])
                } else {
                    durationStr = String(afterIn)
                }
                duration =
                    Self.finiteDuration(
                        Double(durationStr.trimmingCharacters(in: CharacterSet(charactersIn: ". \t")))
                    ) ?? 0
            }

            let suiteName = lastCompletedXCTestSuiteName ?? ""
            let completionKey = lastCompletedXCTestSuiteKey
            lastCompletedXCTestSuiteName = nil
            lastCompletedXCTestSuiteKey = nil

            // A repeat of a completion already counted carries no new tests.
            if let completionKey, !seenXCTestSuiteCompletions.insert(completionKey).inserted {
                return nil
            }

            // `with M failures` counts failures, and one test can record several. The tests that the
            // suite reported as failed are the count; the failures stand in only when no test line came.
            let failedTests =
                xctestFailedTests
                - (xctestFailedTestsAtSuiteStart[suiteName] ?? xctestFailedTestsAtLastBundleEnd)
            let failedCount = failedTests == 0 ? failureCount : min(failedTests, failureCount)
            if suiteName.hasSuffix(".xctest") { xctestFailedTestsAtLastBundleEnd = xctestFailedTests }

            if let executed = executedCount {
                return .testSuiteCompleted(
                    suiteName: suiteName,
                    executed: executed,
                    failed: failedCount,
                    duration: duration
                )
            }
            return nil
        }

        // Swift Testing failure summary: "Test run with N test(s) failed, N test(s) passed after X seconds."
        if let testRunRange = line.range(of: "Test run with "),
            let failedRange = line.range(of: " failed, ", range: testRunRange.upperBound ..< line.endIndex),
            let passedRange = line.range(of: " passed after ", range: failedRange.upperBound ..< line.endIndex)
        {
            let beforeFailed = line[testRunRange.upperBound ..< failedRange.lowerBound]
            let failedCount = Int(beforeFailed.split(separator: " ").first ?? "") ?? 0

            let beforePassed = line[failedRange.upperBound ..< passedRange.lowerBound]
            let passedCount = Int(beforePassed.split(separator: " ").first ?? "") ?? 0

            let afterPassed = line[passedRange.upperBound...]
            let durationStr: String
            if let secondsRange = afterPassed.range(of: " seconds", options: .backwards) {
                durationStr = String(afterPassed[..<secondsRange.lowerBound])
            } else {
                durationStr = String(afterPassed)
            }
            let duration =
                Self.finiteDuration(
                    Double(durationStr.trimmingCharacters(in: CharacterSet(charactersIn: ". \t")))
                ) ?? 0

            return .swiftTestingCompleted(
                executed: passedCount + failedCount,
                failed: failedCount,
                duration: duration
            )
        }

        // Swift Testing failure summary: "Test run with N test(s) in M suite(s) failed after X seconds with Y issue(s)."
        if let testRunRange = line.range(of: "Test run with "),
            let failedAfterRange = line.range(
                of: " failed after ",
                range: testRunRange.upperBound ..< line.endIndex
            )
        {
            let beforeFailed = line[testRunRange.upperBound ..< failedAfterRange.lowerBound]
            let totalCount = Int(beforeFailed.split(separator: " ").first ?? "") ?? 0

            let afterFailed = line[failedAfterRange.upperBound...]
            var duration: Double = 0
            var issueCount: Int = 0

            if let secondsRange = afterFailed.range(of: " seconds", options: .backwards) {
                duration =
                    Double(
                        String(afterFailed[..<secondsRange.lowerBound]).trimmingCharacters(
                            in: CharacterSet(charactersIn: ". \t")
                        )
                    ) ?? 0
                let afterSeconds = afterFailed[secondsRange.upperBound...]
                if let withRange = afterSeconds.range(of: " with "),
                    let issueRange = afterSeconds.range(
                        of: " issue",
                        range: withRange.upperBound ..< afterSeconds.endIndex
                    )
                {
                    issueCount =
                        Int(
                            afterSeconds[withRange.upperBound ..< issueRange.lowerBound]
                                .trimmingCharacters(in: .whitespaces)
                        ) ?? 0
                }
            } else {
                duration =
                    Double(String(afterFailed).trimmingCharacters(in: CharacterSet(charactersIn: ". \t")))
                    ?? 0
            }

            // `with Y issues` counts issues, and one test can record several. The tests this run
            // reported as failed are the count; the issues stand in only when no test line came.
            let failedCount = swiftTestingFailedTestsInRun.isEmpty ? issueCount : swiftTestingFailedTestsInRun.count
            return .swiftTestingCompleted(
                executed: totalCount,
                failed: min(failedCount, totalCount),
                duration: duration
            )
        }

        // Swift Testing passed summary: "Test run with N tests in N suites passed after X seconds."
        if let testRunRange = line.range(of: "Test run with "),
            let passedAfter = line.range(of: " passed after ")
        {
            let afterPrefix = line[testRunRange.upperBound ..< passedAfter.lowerBound]
            if let totalCountStr = afterPrefix.split(separator: " ").first,
                let total = Int(totalCountStr)
            {
                var duration: Double = 0
                if total > 0 {
                    let afterPassed = line[passedAfter.upperBound...]
                    let durationStr: String
                    if let secondsRange = afterPassed.range(of: " seconds", options: .backwards) {
                        durationStr = String(afterPassed[..<secondsRange.lowerBound])
                    } else {
                        durationStr = String(afterPassed)
                    }
                    duration =
                        Self.finiteDuration(
                            Double(durationStr.trimmingCharacters(in: CharacterSet(charactersIn: ". \t")))
                        ) ?? 0
                }
                sawSwiftTestingRunSuccess = true
                return .swiftTestingCompleted(executed: total, failed: 0, duration: duration)
            }
        }

        return nil
    }

    // MARK: - Build Phase Parsing

    private static let phasePatterns: [(prefix: String, phaseName: String)] = [
        ("CompileSwiftSources ", "CompileSwiftSources"),
        ("CompileC ", "CompileC"),
        ("Ld ", "Link"),
        ("CopySwiftLibs ", "CopySwiftLibs"),
        ("PhaseScriptExecution ", "PhaseScriptExecution"),
        ("LinkAssetCatalog ", "LinkAssetCatalog"),
        ("ProcessInfoPlistFile ", "ProcessInfoPlistFile"),
    ]

    private func extractTarget(from line: String) -> String? {
        if let inTargetRange = line.range(of: XcodebuildSymbols.inTarget) {
            let afterTarget = line[inTargetRange.upperBound...]
            if let endQuote = afterTarget.range(of: "'") {
                return String(afterTarget[..<endQuote.lowerBound])
            }
        }
        return nil
    }

    private func parseBuildPhase(_ line: String) -> (phaseName: String, target: String)? {
        for (prefix, phaseName) in Self.phasePatterns {
            if line.hasPrefix(prefix), let target = extractTarget(from: line) {
                return (phaseName, target)
            }
        }
        if line.contains("SwiftDriver"), line.contains("Compilation"),
            let target = extractTarget(from: line)
        {
            return ("SwiftCompilation", target)
        }
        return nil
    }

    private func parseSPMPhase(_ line: String) -> (phaseName: String, target: String)? {
        if line.contains(XcodebuildSymbols.spmCompiling),
            let compilingRange = line.range(of: XcodebuildSymbols.spmCompiling)
        {
            let afterCompiling = line[compilingRange.upperBound...]
            let parts = afterCompiling.split(separator: " ", maxSplits: 1)
            if let targetName = parts.first {
                let target = String(targetName)
                if target == "plugin" { return nil }
                return ("Compiling", target)
            }
        }
        if line.contains(XcodebuildSymbols.spmLinking),
            let linkingRange = line.range(of: XcodebuildSymbols.spmLinking)
        {
            let afterLinking = line[linkingRange.upperBound...].trimmingCharacters(in: .whitespaces)
            if !afterLinking.isEmpty { return ("Linking", afterLinking) }
        }
        return nil
    }

    // MARK: - Target Timing

    private func parseTargetTiming(_ line: String) -> (name: String, duration: String)? {
        if line.hasPrefix("Build target "), line.contains(" of project ") {
            let afterBuildTarget = line.dropFirst("Build target ".count)
            if let ofProjectRange = afterBuildTarget.range(of: " of project ") {
                let targetName = String(afterBuildTarget[..<ofProjectRange.lowerBound])
                if let parenStart = line.range(of: "(", options: .backwards),
                    let parenEnd = line.range(of: ")", options: .backwards),
                    parenStart.lowerBound < parenEnd.lowerBound
                {
                    return (targetName, String(line[parenStart.upperBound ..< parenEnd.lowerBound]))
                }
            }
        }
        if line.hasPrefix("Build target '"), line.contains("' completed") {
            let afterPrefix = line.dropFirst("Build target '".count)
            if let endQuote = afterPrefix.range(of: "'") {
                let targetName = String(afterPrefix[..<endQuote.lowerBound])
                if let parenStart = line.range(of: "(", options: .backwards),
                    let parenEnd = line.range(of: ")", options: .backwards),
                    parenStart.lowerBound < parenEnd.lowerBound
                {
                    return (targetName, String(line[parenStart.upperBound ..< parenEnd.lowerBound]))
                }
            }
        }
        return nil
    }

    // MARK: - Dependency Graph

    private mutating func parseDependencyGraph(_ line: String) -> ParseEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix(XcodebuildSymbols.targetPrefix) && trimmed.contains("' in project '") {
            let afterTarget = trimmed.dropFirst(XcodebuildSymbols.targetPrefix.count)
            if let endQuote = afterTarget.range(of: "'") {
                let targetName = String(afterTarget[..<endQuote.lowerBound])
                currentDependencyTarget = targetName
                return .targetDiscovered(name: targetName)
            }
            return nil
        }

        if trimmed.contains(XcodebuildSymbols.dependencyOnTarget),
            let currentTarget = currentDependencyTarget,
            let startQuote = trimmed.range(of: XcodebuildSymbols.dependencyOnTarget)
        {
            let afterStartQuote = trimmed[startQuote.upperBound...]
            if let endQuote = afterStartQuote.range(of: "'") {
                let dependencyName = String(afterStartQuote[..<endQuote.lowerBound])
                return .targetDependency(target: currentTarget, dependsOn: dependencyName)
            }
        }

        return nil
    }

    // MARK: - Executable Parsing

    private func parseExecutable(_ line: String) -> Executable? {
        let prefixes = [
            XcodebuildSymbols.registerWithLaunchServices + " ",
            XcodebuildSymbols.validate + " ",
        ]
        guard let prefix = prefixes.first(where: { line.hasPrefix($0) }) else { return nil }
        let afterPrefix = line.dropFirst(prefix.count)

        guard let targetRange = afterPrefix.range(of: " " + XcodebuildSymbols.inTarget) else {
            return nil
        }
        let path = String(afterPrefix[..<targetRange.lowerBound])
        if !path.hasSuffix(XcodebuildSymbols.appBundleExt) { return nil }

        let name = (path as NSString).lastPathComponent
        let afterTarget = afterPrefix[targetRange.upperBound...]
        guard let targetEnd = afterTarget.range(of: "' from project") else { return nil }
        let target = String(afterTarget[..<targetEnd.lowerBound])

        return Executable(path: path, name: name, target: target)
    }
}
