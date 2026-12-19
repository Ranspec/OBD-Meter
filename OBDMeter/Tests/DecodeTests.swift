import Foundation

// MARK: - 1. OBDb fixtures (real responses from the 2GR-FE reference cars)

struct FixSignal: Decodable { let bix: Int; let len: Int; let mul: Double; let div: Double; let add: Double; let sign: Bool; let expected: Double; let id: String }
struct FixGeneric: Decodable { let car: String; let hdr: String; let rax: String; let ext: String?; let svc: String; let pid: String; let lines: [String]; let signals: [FixSignal] }
struct FixDash: Decodable { let car: String; let rax: String; let cmd: String; let lines: [String]; let expect: [String: Double] }
struct Fixtures: Decodable { let generic: [FixGeneric]; let dashboard: [FixDash] }

func decodeTests() async {
    section("OBDb raw data decoding")
    let fx = try! JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: URL(fileURLWithPath: FixturePath.value)))
    var sigOK = 0
    var sigTotal = 0
    for g in fx.generic {
        let parsed = ELMParser.parse(g.lines.joined(separator: "\r"))
        let req = Hex.bytes(g.svc + g.pid)!
        let o = Interpret.outcome(parsed, rx: UInt16(g.rax, radix: 16), ext: g.ext.flatMap { UInt8($0, radix: 16) }, request: req)
        guard case .positive(let m) = o else {
            check(false, "no positive answer: \(g.car) \(g.hdr) \(g.svc)\(g.pid) \(o)")
            continue
        }
        let data = Array(m.dropFirst(req.count))
        for s in g.signals {
            sigTotal += 1
            let v = Bits.decode(data, bix: s.bix, len: s.len, mul: s.mul, div: s.div, add: s.add, signed: s.sign)
            if let v = v, abs(v - s.expected) <= max(0.01, abs(s.expected) * 1e-4) {
                sigOK += 1
            } else {
                check(false, "\(g.car) \(g.hdr) \(g.svc)\(g.pid) \(s.id): got \(String(describing: v)) want \(s.expected)")
            }
        }
    }
    print("  \(sigOK)/\(sigTotal) signals in \(fx.generic.count) responses (incl. \(fx.generic.filter { $0.ext != nil }.count) extended-address)")

    var dashOK = 0
    for d in fx.dashboard {
        let parsed = ELMParser.parse(d.lines.joined(separator: "\r"))
        let req = Hex.bytes(d.cmd)!
        guard case .positive(let m) = Interpret.outcome(parsed, rx: UInt16(d.rax, radix: 16), ext: nil, request: req) else {
            check(false, "dash no positive \(d.car) \(d.cmd)")
            continue
        }
        let data = Array(m.dropFirst(2))
        var ok = true
        for (k, want) in d.expect {
            var got: Double?
            switch k {
            case "atfTemp": got = Dash.atfTemp(data)
            case "gear": got = Dash.gear(data).map(Double.init)
            case "lockup": got = Dash.lockup(data).map { $0 ? 1 : 0 }
            case "fuelLitres": got = Dash.fuelLitres(data)
            case "shiftP": got = Dash.shiftBit(data, "P").map { $0 ? 1 : 0 }
            case "shiftR": got = Dash.shiftBit(data, "R").map { $0 ? 1 : 0 }
            case "shiftN": got = Dash.shiftBit(data, "N").map { $0 ? 1 : 0 }
            case "shiftD": got = Dash.shiftBit(data, "D").map { $0 ? 1 : 0 }
            default: continue
            }
            let tol = k == "fuelLitres" ? 0.06 : 0.01
            if got == nil || abs(got! - want) > tol {
                ok = false
                check(false, "dash \(d.car) \(d.cmd) \(k): got \(String(describing: got)) want \(want)")
            }
        }
        if ok { dashOK += 1 }
    }
    print("  dashboard decoding: \(dashOK)/\(fx.dashboard.count) reference-car answers all agree")

    // MARK: - 2. Parsers

    section("Parsers")
    let p1 = ELMParser.parse("7E806410C0A580D00\r\r")
    check(p1.status == .data && p1.frames.count == 1, "single frame parse")
    if case .positive(let m) = Interpret.outcome(p1, rx: 0x7E8, ext: nil, request: [0x01, 0x0C, 0x0D]) {
        let v = Mode01.parse(m)
        check(Dash.rpm(v[0x0C]!) == 662 && Dash.speed(v[0x0D]!) == 0, "rpm/speed decode")
    } else { check(false, "multi-pid positive") }
    check(ELMParser.parse("NO DATA\r\r").status == .noData, "NO DATA")
    check(ELMParser.parse("?\r\r").status == .error("?"), "? error")
    check(ELMParser.parse("7E8 06 41 0C 0A 58 0D 00\r").frames.first?.data == [0x06, 0x41, 0x0C, 0x0A, 0x58, 0x0D, 0x00], "spaces tolerated")
    let neg = ELMParser.parse("7E8037F2112\r")
    check(Interpret.outcome(neg, rx: 0x7E8, ext: nil, request: [0x21, 0x99]) == .negative(0x12), "negative response")
    let big = [UInt8](0..<40)
    let frames = ELMEmulator.isotpFrames([0x61, 0x51] + big, ext: nil).map { CANFrame(id: 0x7E8, data: $0) }
    check(ISOTP.messages(frames, from: 0x7E8) == [[0x61, 0x51] + big], "ISO-TP reassembly 42 bytes")
    let eframes = ELMEmulator.isotpFrames([0x61, 0x30] + big, ext: 0x2A).map { CANFrame(id: 0x758, data: $0) }
    check(ISOTP.messages(eframes, from: 0x758, ext: 0x2A) == [[0x61, 0x30] + big], "ISO-TP extended addressing")
    check(Mode01.supported(base: 0, bitmap: [0xBE, 0x3F, 0xA8, 0x13]).contains(0x0C), "supported bitmap")
    do {
        // How many frames an answer needs (from the length in its first frame) and how many are there.
        func shape(_ text: String, ext: UInt8? = nil) -> String {
            let f = ELMParser.parse(text).frames
            return ISOTP.shape(f, from: f.first?.id, ext: ext).map { "\($0.needed)/\($0.got)" } ?? "nil"
        }
        let three = "7E8100E410C0F350D00\r7E82103020210024604\r7E82251000000000000"   // 14 bytes, as on the car
        check(shape(three) == "3/3", "shape: three frames, all there")
        check(shape("7E8100E410C0F350D00") == "3/1" && shape("7E8100E410C0F350D00\r7E82103020210024604") == "3/2", "shape: cut short")
        check(shape("7E81008613C0E3A0999\r7E82180800000000000") == "2/2", "shape: 8 bytes need two frames")
        check(shape("7E805612801E426") == "1/1", "shape: single frame")
        check(shape("7C8101A61C1C0C0C013\r7C8211200E195C0C440\r7C822110900E31AC092\r7C823A8110900E42300") == "4/4", "shape: 26 bytes need four frames")
        check(shape("7E8037F2112") == "nil", "shape: a negative response is not an answer to count")
        check(shape("7E8037F2178\r7E8100E410C0F350D00\r7E82103020210024604\r7E82251000000000000") == "3/3", "shape: response-pending first, then the answer")
        check(shape("7E82103020210024604\r7E8100E410C0F350D00\r7E82103020210024604\r7E82251000000000000") == "3/3", "shape: a stray frame of an earlier answer in front does not count")
        check(shape("7582A100B6130AABBCC\r7582A21DDEEFF001122", ext: 0x2A) == "2/2", "shape: extended addressing (5 + 6 bytes a frame)")
    }
    check(Mode01.groups([0x04, 0x11, 0x49], max: 3) == [[0x04, 0x11, 0x49]], "pid groups")
}
