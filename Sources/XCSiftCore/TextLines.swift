/// Splits whole text into lines the way the streaming reader splits a stream: on the newline byte.
///
/// `String.split(separator: "\n")` never matches a CRLF line ending, because Swift treats `\r\n` as
/// one `Character` — a log written by a tool that emits CRLF would come back as a single line and
/// parse as nothing at all. Every entry point that takes complete text rather than a stream goes
/// through here, so the two paths agree on what a line is.
public enum TextLines {
    public static func split(_ input: String) -> [String] {
        input.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    /// Removes the terminal escape sequences from a line: colours (CSI, `ESC [ … m`), the control
    /// strings (OSC, DCS, SOS, PM and APC, such as the link `ESC ] 8 ; ; … BEL`), and the short
    /// `ESC` sequences (`ESC ( B`, `ESC 7`).
    ///
    /// `swift build` colours the compiler's diagnostics even when its output goes to a pipe. A colour
    /// code between `error:` and the message hides the diagnostic from every parser.
    ///
    /// A malformed sequence ends before the first byte that cannot continue it, and that byte stays
    /// in the line. An `ESC` there starts a new sequence. A control string without its terminator
    /// removes the rest of the line, as it does in a terminal.
    public static func withoutEscapeSequences(_ line: String) -> String {
        guard line.utf8.contains(escape) else { return line }

        let input = Array(line.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var index = 0
        while index < input.count {
            if input[index] == escape {
                index = endOfEscapeSequence(in: input, startingAt: index)
            } else {
                output.append(input[index])
                index += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// The index after the escape sequence that starts at `start`, which holds an `ESC`.
    private static func endOfEscapeSequence(in input: [UInt8], startingAt start: Int) -> Int {
        var index = start + 1
        guard index < input.count else { return index }
        let introducer = input[index]
        index += 1

        if introducer == UInt8(ascii: "[") {
            // CSI: parameter and intermediate bytes, then one final byte.
            while index < input.count, (0x20 ... 0x3F).contains(input[index]) { index += 1 }
            if index < input.count, (0x40 ... 0x7E).contains(input[index]) { index += 1 }
            return index
        }
        if controlStringIntroducers.contains(introducer) {
            // Ends at BEL or at the string terminator, `ESC \`. Another `ESC` cuts it off.
            while index < input.count {
                switch input[index] {
                case bell:
                    return index + 1
                case escape:
                    let terminated = index + 1 < input.count && input[index + 1] == UInt8(ascii: "\\")
                    return terminated ? index + 2 : index
                default:
                    index += 1
                }
            }
            return index
        }
        if (0x20 ... 0x2F).contains(introducer) {
            // Intermediate bytes, then one final byte (`ESC ( B`).
            while index < input.count, (0x20 ... 0x2F).contains(input[index]) { index += 1 }
            if index < input.count, (0x30 ... 0x7E).contains(input[index]) { index += 1 }
            return index
        }
        if (0x30 ... 0x7E).contains(introducer) {
            return index  // a two-byte sequence
        }
        return start + 1  // a lone `ESC`: the byte after it stays
    }

    /// `]` (OSC), `P` (DCS), `X` (SOS), `^` (PM) and `_` (APC).
    private static let controlStringIntroducers: Set<UInt8> = [0x5D, 0x50, 0x58, 0x5E, 0x5F]

    private static let escape: UInt8 = 0x1B
    private static let bell: UInt8 = 0x07
}
