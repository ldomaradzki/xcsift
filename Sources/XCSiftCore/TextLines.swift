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

    /// Removes the terminal escape sequences from a line: colours (CSI, `ESC [ … m`), titles and
    /// links (OSC, `ESC ] … BEL`), and the other `ESC` sequences.
    ///
    /// `swift build` colours the compiler's diagnostics even when its output goes to a pipe. A colour
    /// code between `error:` and the message hides the diagnostic from every parser.
    public static func withoutEscapeSequences(_ line: String) -> String {
        guard line.utf8.contains(escape) else { return line }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(line.utf8.count)
        var iterator = line.utf8.makeIterator()
        while let byte = iterator.next() {
            guard byte == escape else {
                bytes.append(byte)
                continue
            }
            switch iterator.next() {
            case UInt8(ascii: "["):
                // Parameter and intermediate bytes, then one final byte. A byte outside these
                // ranges ends a malformed sequence and is kept.
                while let next = iterator.next() {
                    if (0x20 ... 0x3F).contains(next) { continue }
                    if !(0x40 ... 0x7E).contains(next) { bytes.append(next) }
                    break
                }
            case UInt8(ascii: "]"):
                // Ends at BEL or at the string terminator, `ESC \`.
                while let next = iterator.next(), next != bell {
                    if next == escape {
                        _ = iterator.next()
                        break
                    }
                }
            case let next? where (0x20 ... 0x2F).contains(next):
                // Intermediate bytes (`ESC ( B`), then one final byte.
                while let next = iterator.next(), (0x20 ... 0x2F).contains(next) {}
            case let next? where !(0x30 ... 0x7E).contains(next):
                bytes.append(next)
            default:
                break  // a two-byte sequence, or an `ESC` at the end of the line
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static let escape: UInt8 = 0x1B
    private static let bell: UInt8 = 0x07
}
