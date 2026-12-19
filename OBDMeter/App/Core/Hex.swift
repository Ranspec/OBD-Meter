import Foundation

/// Hex helpers. All OBD traffic is handled as upper-case hex without spaces.
enum Hex {
    private static let digits: [Character] = Array("0123456789ABCDEF")

    static func string(_ bytes: [UInt8]) -> String {
        var s = ""
        s.reserveCapacity(bytes.count * 2)
        for b in bytes {
            s.append(digits[Int(b >> 4)])
            s.append(digits[Int(b & 0x0F)])
        }
        return s
    }

    static func string<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        string(Array(bytes))
    }

    static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    /// Parses an even-length hex string ("41 0C" with spaces is not accepted; strip first).
    static func bytes(_ text: String) -> [UInt8]? {
        let chars = Array(text.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }

    static func h2(_ v: UInt8) -> String { string([v]) }

    static func h3(_ v: UInt16) -> String {
        let s = String(v, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 3 - s.count)) + s
    }

    static func h4(_ v: UInt16) -> String {
        string([UInt8(v >> 8), UInt8(v & 0xFF)])
    }
}
