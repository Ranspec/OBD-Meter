import Foundation

/// Bit extraction in OBDb convention: bit index 0 is the MSB of the first data byte.
enum Bits {
    static func extract(_ data: [UInt8], bix: Int, len: Int) -> UInt64? {
        guard len > 0, len <= 64, bix >= 0, bix + len <= data.count * 8 else { return nil }
        var v: UInt64 = 0
        for i in 0..<len {
            let bit = bix + i
            let b = (data[bit / 8] >> UInt8(7 - bit % 8)) & 1
            v = (v << 1) | UInt64(b)
        }
        return v
    }

    static func decode(_ data: [UInt8], bix: Int, len: Int, mul: Double = 1, div: Double = 1,
                       add: Double = 0, signed: Bool = false) -> Double? {
        guard let raw = extract(data, bix: bix, len: len) else { return nil }
        var v = Double(raw)
        if signed && len < 64 && raw & (UInt64(1) << UInt64(len - 1)) != 0 {
            v -= Double(UInt64(1) << UInt64(len))
        }
        return v * mul / div + add
    }
}

/// SAE J1979 service $01.
enum Mode01 {
    /// Data length (bytes) per PID. Only PIDs listed here are combined into multi-PID requests.
    static let lengths: [UInt8: Int] = {
        var t: [UInt8: Int] = [:]
        let four: [UInt8] = [0x00, 0x01, 0x20, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x34, 0x35, 0x36, 0x37,
                             0x38, 0x39, 0x3A, 0x3B, 0x40, 0x41, 0x4F, 0x50, 0x60, 0x80, 0xA0, 0xC0, 0xE0]
        let two: [UInt8] = [0x02, 0x03, 0x0C, 0x10, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1F, 0x21, 0x22,
                            0x23, 0x31, 0x32, 0x3C, 0x3D, 0x3E, 0x3F, 0x42, 0x43, 0x44, 0x4D, 0x4E, 0x53, 0x54, 0x55,
                            0x56, 0x57, 0x58, 0x59, 0x5D, 0x5E]
        let one: [UInt8] = [0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0D, 0x0E, 0x0F, 0x11, 0x12, 0x13, 0x1C,
                            0x1D, 0x1E, 0x2C, 0x2D, 0x2E, 0x2F, 0x30, 0x33, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A, 0x4B,
                            0x4C, 0x51, 0x52, 0x5A, 0x5B, 0x5C, 0x5F]
        for p in four { t[p] = 4 }
        for p in two { t[p] = 2 }
        for p in one { t[p] = 1 }
        return t
    }()

    static let bitmapPIDs: Set<UInt8> = [0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0, 0xE0]

    /// Splits a positive $41 message into PID → data. Stops at the first PID of unknown length
    /// (which then takes the rest of the message).
    static func parse(_ message: [UInt8]) -> [UInt8: [UInt8]] {
        var out: [UInt8: [UInt8]] = [:]
        guard message.first == 0x41 else { return out }
        var i = 1
        while i < message.count {
            let pid = message[i]
            guard let n = lengths[pid] else {
                out[pid] = Array(message[(i + 1)...])
                break
            }
            guard i + 1 + n <= message.count else { break }
            out[pid] = Array(message[(i + 1)..<(i + 1 + n)])
            i += 1 + n
        }
        return out
    }

    /// Decodes a "supported PIDs" bitmap answer for base PID `base`.
    static func supported(base: UInt8, bitmap: [UInt8]) -> Set<UInt8> {
        var s = Set<UInt8>()
        guard bitmap.count >= 4 else { return s }
        for i in 0..<32 where (bitmap[i / 8] >> UInt8(7 - i % 8)) & 1 == 1 {
            let pid = Int(base) + i + 1
            if pid <= 0xFF { s.insert(UInt8(pid)) }
        }
        return s
    }

    /// Groups PIDs (keeping order) into requests of at most `max` PIDs; PIDs of unknown length go alone.
    static func groups(_ pids: [UInt8], max: Int = 6) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var cur: [UInt8] = []
        for p in pids {
            if lengths[p] == nil {
                out.append([p])
                continue
            }
            cur.append(p)
            if cur.count == max {
                out.append(cur)
                cur = []
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}

/// Decoders for the values the dashboard shows. Byte positions follow the OBDb definitions of the
/// 2GR-FE reference cars (Highlander 2013–2015, Lexus RX 2013/2015); see the project README.
enum Dash {
    static func rpm(_ d: [UInt8]) -> Double? { d.count >= 2 ? Double(Int(d[0]) * 256 + Int(d[1])) / 4 : nil }
    static func speed(_ d: [UInt8]) -> Double? { d.first.map { Double($0) } }
    static func temp(_ d: [UInt8]) -> Double? { d.first.map { Double($0) - 40 } }

    /// 7E1 21 82: ATF temperature, first 16 bits ÷ 256 − 40.
    static func atfTemp(_ data: [UInt8]) -> Double? { Bits.decode(data, bix: 0, len: 16, div: 256, add: -40) }
    static func odometer(_ data: [UInt8]) -> Double? { Bits.decode(data, bix: 0, len: 24) }
    /// 7C0 21 29: the meter's fuel reading (what the gauge shows), A × 0.5. The reference cars call it litres; on
    /// this car it is units of about 0.7 L (62–64 near the top). Recorded only; the tank level comes from the
    /// float / sender 7C0 21 C4 (`FuelLevel`).
    static func fuelLitres(_ data: [UInt8]) -> Double? { Bits.decode(data, bix: 0, len: 8, mul: 0.5) }
    /// 7C0 21 64: the outside temperature as the meter shows it, A ÷ 2 − 40 °C (not a fuel value).
    static func outsideTemp(_ data: [UInt8]) -> Double? { Bits.decode(data, bix: 0, len: 8, mul: 0.5, add: -40) }
    /// 7E0 21 3C: injection volume of cylinder 1 per 10 injections, first 16 bits ÷ 32000 mL.
    static func injection(_ data: [UInt8]) -> Double? { Bits.decode(data, bix: 0, len: 16, div: 32000) }
    /// 7B0 21 47: lateral and fore-aft acceleration, signed bytes ÷ 50 g (the body's tilt while standing;
    /// lateral positive = to the left, fore-aft positive = accelerating / nose up).
    static func tilt(_ data: [UInt8]) -> (lat: Double, lon: Double)? {
        guard let a = Bits.decode(data, bix: 0, len: 8, div: 50, signed: true),
              let b = Bits.decode(data, bix: 8, len: 8, div: 50, signed: true) else { return nil }
        return (a, b)
    }
    /// 7B0 21 05: the same two accelerations in finer steps (0.0146 g), first two bytes around 128. It is the
    /// upper 8 bits of what the ABS broadcasts with 10 (ID 024, 0.03589 m/s² a step).
    static func fineTilt(_ data: [UInt8]) -> (lat: Double, lon: Double)? {
        guard data.count >= 2 else { return nil }
        let g = 4 * 0.03589 / 9.80665
        return ((Double(data[0]) - 128) * g, (Double(data[1]) - 128) * g)
    }
    /// 7E1 21 81: torque-converter turbine (transmission input) speed, first byte × 50 rpm.
    static func turbineSpeed(_ data: [UInt8]) -> Double? { Bits.decode(data, bix: 0, len: 8, mul: 50) }
    /// 21 85 (7E1 on this car, 7E0 on the reference cars): current gear (first byte; this car: 01–06 seen).
    static func gear(_ data: [UInt8]) -> Int? { Bits.extract(data, bix: 0, len: 8).map { Int($0) } }
    static func gear22(_ data: [UInt8]) -> Int? {
        guard data.count >= 4, data[3] <= 5 else { return nil }
        return Int(data[3]) + 1
    }
    /// 21 85: torque-converter lock-up (top bit of the second byte; this car sets it in sixth gear above about 80 km/h).
    static func lockup(_ data: [UInt8]) -> Bool? { Bits.extract(data, bix: 8, len: 1).map { $0 == 1 } }

    static let shiftBlockLength = 9
    static func splitCombined(_ data: [UInt8]) -> (injection: [UInt8], shift: [UInt8])? {
        let n = data.count, k = n - shiftBlockLength - 1
        guard k >= 2, data[k] == 0x25 else { return nil }
        return (Array(data[0..<k]), Array(data[(k + 1)...]))
    }

    /// 7E0 21 25: shift switch bits P/R/N/D at bix 24…27, sport mode at bix 32.
    static func shift(_ data: [UInt8]) -> String? {
        guard let bits = Bits.extract(data, bix: 24, len: 4) else { return nil }
        let sport = Bits.extract(data, bix: 32, len: 1) == 1
        if bits & 0b1000 != 0 { return "P" }
        if bits & 0b0100 != 0 { return "R" }
        if bits & 0b0010 != 0 { return "N" }
        if bits & 0b0001 != 0 { return sport ? "S" : "D" }
        return nil
    }

    static func shiftBit(_ data: [UInt8], _ letter: Character) -> Bool? {
        let bix: Int
        switch letter {
        case "P": bix = 24
        case "R": bix = 25
        case "N": bix = 26
        case "D": bix = 27
        default: return nil
        }
        return Bits.extract(data, bix: bix, len: 1).map { $0 == 1 }
    }
}
