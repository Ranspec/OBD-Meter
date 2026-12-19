import Foundation

/// One CAN frame as printed by an ELM327 with headers on (ATH1): 3 hex chars of ID + data bytes.
struct CANFrame: Equatable {
    let id: UInt16
    let data: [UInt8]
}

enum ELMStatus: Equatable {
    case data
    case noData
    case ok
    case text
    case error(String)
}

struct ELMParsed {
    var frames: [CANFrame] = []
    var textLines: [String] = []
    var status: ELMStatus = .noData

    /// Compact single-line form used in recordings: frames as hex, other text as-is, separated by spaces.
    var recordField: String {
        var parts: [String] = frames.map { Hex.h3($0.id) + Hex.string($0.data) }
        parts.append(contentsOf: textLines)
        return parts.joined(separator: " ")
    }
}

enum ELMParser {
    static let errorTokens = ["CAN ERROR", "BUFFER FULL", "BUS BUSY", "BUS ERROR", "DATA ERROR", "FB ERROR",
                              "LV RESET", "STOPPED", "UNABLE TO CONNECT", "ACT ALERT", "RX ERROR", "ERR"]

    static func parse(_ text: String) -> ELMParsed {
        var r = ELMParsed()
        let lines = text.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var sawNoData = false
        var sawOK = false
        var sawError: String?
        for line in lines {
            let upper = line.uppercased()
            if upper.hasPrefix("SEARCHING") { continue }
            let compact = upper.replacingOccurrences(of: " ", with: "")
            if compact.count >= 5, compact.count % 2 == 1, compact.allSatisfy({ $0.isHexDigit }),
               let id = UInt16(compact.prefix(3), radix: 16),
               let data = Hex.bytes(String(compact.dropFirst(3))) {
                r.frames.append(CANFrame(id: id, data: data))
                continue
            }
            r.textLines.append(line)
            if upper.contains("NO DATA") {
                sawNoData = true
            } else if upper == "OK" {
                sawOK = true
            } else if upper == "?" {
                sawError = "?"
            } else if let tok = errorTokens.first(where: { upper.contains($0) }) {
                sawError = tok
            }
        }
        if !r.frames.isEmpty {
            r.status = .data
        } else if let e = sawError {
            r.status = .error(e)
        } else if sawNoData || lines.isEmpty {
            r.status = .noData
        } else if sawOK {
            r.status = .ok
        } else {
            r.status = .text
        }
        return r
    }
}

/// ISO 15765-2 reassembly of frames printed by the ELM327 (PCI bytes visible because headers are on).
enum ISOTP {
    static func messages(_ frames: [CANFrame], from rx: UInt16?, ext: UInt8? = nil) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var cur: [UInt8]?
        var expected = 0
        for f in frames {
            if let rx = rx, f.id != rx { continue }
            var d = f.data
            if let ext = ext {
                guard d.first == ext else { continue }
                d.removeFirst()
            }
            guard let pci = d.first else { continue }
            switch pci >> 4 {
            case 0:
                let n = Int(pci & 0x0F)
                if n > 0 { out.append(Array(d.dropFirst().prefix(n))) }
            case 1:
                if let c = cur { out.append(Array(c.prefix(expected))) }
                guard d.count >= 2 else { cur = nil; continue }
                expected = (Int(pci & 0x0F) << 8) | Int(d[1])
                cur = Array(d.dropFirst(2))
            case 2:
                if var c = cur {
                    c.append(contentsOf: d.dropFirst())
                    if c.count >= expected {
                        out.append(Array(c.prefix(expected)))
                        cur = nil
                    } else {
                        cur = c
                    }
                }
            default:
                continue
            }
        }
        if let c = cur, !c.isEmpty { out.append(Array(c.prefix(expected))) }
        return out
    }

    /// For the first answer that starts in `frames` (negative responses left aside): how many frames it needs,
    /// from the length in its first frame, and how many of them are there. nil: no answer starts here.
    /// `messages` hands back a cut-off answer as if it were whole; this tells the two apart.
    static func shape(_ frames: [CANFrame], from rx: UInt16?, ext: UInt8? = nil) -> (needed: Int, got: Int)? {
        var needed: Int?
        var got = 0
        for f in frames {
            if let rx = rx, f.id != rx { continue }
            var d = f.data
            if let ext = ext {
                guard d.first == ext else { continue }
                d.removeFirst()
            }
            guard let pci = d.first else { continue }
            switch pci >> 4 {
            case 0:
                if let n = needed { return (n, got) }               // the next message begins
                if d.count >= 2, d[1] != 0x7F { return (1, 1) }
            case 1:
                if let n = needed { return (n, got) }
                guard d.count >= 3, d[2] != 0x7F else { continue }
                let length = (Int(pci & 0x0F) << 8) | Int(d[1])
                let first = ext == nil ? 6 : 5, each = ext == nil ? 7 : 6
                needed = 1 + max(0, length - first + each - 1) / each
                got = 1
            case 2:
                if needed != nil { got += 1 }
            default:
                continue
            }
        }
        return needed.map { ($0, got) }
    }
}

/// Result of one request, as seen by the scheduler.
enum ReplyOutcome: Equatable {
    case positive([UInt8])      // whole positive message, starting with SID+0x40
    case negative(UInt8)        // 7F <sid> <code>
    case noData
    case error(String)

    var isPositive: Bool { if case .positive = self { return true } else { return false } }
}

enum Interpret {
    /// Number of request bytes echoed after the positive SID for each service.
    static func echoLength(_ sid: UInt8) -> Int {
        switch sid {
        case 0x21, 0x06, 0x09, 0x01: return 1
        case 0x22: return 2
        default: return 0
        }
    }

    static func outcome(_ parsed: ELMParsed, rx: UInt16?, ext: UInt8?, request: [UInt8]) -> ReplyOutcome {
        switch parsed.status {
        case .data: break
        case .noData: return .noData
        case .error(let e): return .error(e)
        case .ok, .text: return .error("unexpected text")
        }
        guard let sid = request.first else { return .error("empty request") }
        let msgs = ISOTP.messages(parsed.frames, from: rx, ext: ext)
        let echo = min(echoLength(sid), request.count - 1)
        for m in msgs where m.first == sid &+ 0x40 {
            if echo == 0 || (m.count > echo && Array(m[1...echo]) == Array(request[1...echo])) {
                return .positive(m)
            }
        }
        for m in msgs where m.count >= 3 && m[0] == 0x7F && m[1] == sid && m[2] != 0x78 {
            return .negative(m[2])
        }
        if msgs.contains(where: { $0.count >= 3 && $0[0] == 0x7F && $0[2] == 0x78 }) {
            return .error("response pending")
        }
        return .noData
    }
}
