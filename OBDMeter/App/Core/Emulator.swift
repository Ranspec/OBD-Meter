import Foundation

final class ELMEmulator {
    struct CarState {
        var speed: Double
        var rpm: Double
        var gear: Int
        var lockup: Bool
        var shift: String
        var oil: Double
        var coolant: Double
        var atf: Double
        var fuel: Double
        var load: Double
        var throttle: Double
        var pedal: Double
        /// 01 03: 2 closed loop, 4 deceleration fuel cut (braking from speed).
        var fuelStatus: UInt8
        /// Torque-converter turbine and output shaft speed (7E1 21 81).
        var turbine: Double
        var outputShaft: Double
    }

    struct LCG: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return s
        }
    }

    var header: UInt16 = 0x7E0
    var cea: UInt8?
    var echo = true
    var headers = false
    var spaces = true
    var linefeeds = true
    var support2185 = true
    /// 7E0 21 22 (the gear as the engine computer has it): refused when false, like a car without the block.
    var support2122 = true
    /// Service 0A (permanent trouble codes): the real car does not answer it at all.
    var support0A = true
    var failRate = 0.0
    enum Combined { case answers, refused, silent, cut }
    var combined = Combined.answers
    /// Test hooks: engine off (ECUs silent, battery voltage), ignition on with the engine stopped (ECUs answer,
    /// rpm 0, the voltage a little lower), a refuel, a hung adapter, one command failing for a while.
    var engineOff: (Double) -> Bool = { _ in false }
    var engineStopped: (Double) -> Bool = { _ in false }
    /// The starter turning: the ECUs answer, 220 rpm, the voltage down at 10 V.
    var cranking: (Double) -> Bool = { _ in false }
    /// The ECUs do not answer (the engine computer still starting up) although the ignition is on.
    var silent: (Double) -> Bool = { _ in false }
    /// The engine speed right after a start, where a test wants something else than idle at once (nil: no
    /// value at this moment). `startFlare` gives the shapes seen on the car.
    var startShape: ((Double) -> Double?)?
    /// How long the car stood before the emulator's time 0 (the engine-off time 7E0 21 37 gives for a start
    /// with nothing before it).
    var offBefore = 9 * 3600.0
    /// Seconds since the engine was started (01 1F), where a test wants something else than what the hooks
    /// above give (nil).
    var runTime: ((Double) -> Double)?
    /// What the adapter reads as the battery voltage at a given moment, where a test wants something else than
    /// the level that goes with the engine's state (nil).
    var voltage: (Double) -> Double? = { _ in nil }
    /// Coolant and ATF temperature (°C), where a test or a simulator demo wants something else than the
    /// warmed-up car (nil).
    var coolantTemp: ((Double) -> Double)?
    var atfTemp: ((Double) -> Double)?
    /// 7E0 21 25 answers without any of P / R / N / D, as the real engine computer does for a moment while
    /// the ignition is being switched off.
    var blankSelector: ((Double) -> Bool)?
    /// Every ATST (timeout) command the adapter was sent, for the tests.
    private(set) var timeoutLog: [String] = []
    var refuel: (at: Double, to: Double)?
    /// The adapter restarts by itself at this moment (the battery pulled down by the starter): back at its own
    /// defaults, echo and spaces on, CAN IDs off, as after ATZ.
    var restartAt: Double?
    var stuck = false
    var drop: (cmd: String, from: Double, to: Double)?
    private(set) var commandCount = 0
    private(set) var busCommands = 0
    private let start: Double
    private let clock: () -> Double
    private var rand = LCG(s: 42)

    static let mode01Supported: Set<UInt8> = [0x01, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0C, 0x0D, 0x0E, 0x0F,
                                              0x10, 0x11, 0x13, 0x15, 0x19, 0x1C, 0x1F, 0x20, 0x21, 0x2E, 0x30, 0x31,
                                              0x33, 0x34, 0x38, 0x3C, 0x3D, 0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46,
                                              0x47, 0x49, 0x4A, 0x4C, 0x4D, 0x4E]
    static let transMode01: Set<UInt8> = [0x04, 0x05, 0x11, 0x31, 0x42]
    /// Like the real car: catalyst / sensor monitors, and A1 … A7 (misfire counters, all cylinders and 1 … 6).
    static let mids: Set<UInt8> = [0x01, 0x02, 0x20, 0x21, 0x31, 0x3C, 0x40, 0x60, 0x80, 0xA0,
                                   0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7]
    /// Misfires counted in this driving cycle, per monitor (A2 = cylinder 1).
    var misfires: [UInt8: Int] = [:]
    /// The same, changing with time (monitor, time → count); nil: `misfires`.
    var misfireCount: ((UInt8, Double) -> Int)?
    static let extraEngineLIDs: Set<UInt8> = [0x0B, 0x9F]   // not in the reference list: exercise adaptive intervals
    /// Blocks this car has that the reference list lacks (found by the scan; the daily plan records them).
    static let carEngineLIDs: Set<UInt8> = [0x22, 0x33, 0x55, 0xAD]
    static let carMeterLIDs: Set<UInt8> = [0xC1, 0xC4, 0xC6]
    /// How often the adapter was told to switch adaptive timing (ATAT0 / ATAT1 / ATAT2), for the tests.
    var adaptiveTimingLog: [String] = []
    /// CAN IDs of the car's own traffic that reaches the diagnostic plug. Empty (the default): a silent plug.
    /// On the real car the filtered listens heard nothing on 700–7FF; whether lower IDs arrive there is not
    /// known yet. The IDs the tests put here are made up.
    var broadcast: [UInt16] = []
    /// How often each of those IDs is sent. The adapter keeps up with about 120 frames a second in all; with more
    /// passing its filter it overflows.
    var broadcastHz = 50.0
    /// IDs the adapter is printing right now (a listen it can keep up with, running until it is interrupted).
    private var streaming: [UInt16] = []
    /// ATCF / ATCM (which IDs a listen shows) and ATCAF (ISO-TP formatting), as the adapter keeps them.
    private var canFilter: UInt16 = 0
    private var canMask: UInt16 = 0
    private(set) var formatting = true
    private var bursts = 0
    /// The last answer from the car: how many frames went out, and whether the request carried a response count
    /// that the answer filled (the adapter then returns at once instead of waiting for more frames).
    private(set) var lastReply: (frames: Int, matched: Bool)?
    /// The response count each request was last sent with (0: none), for the tests.
    private(set) var lastCount: [String: Int] = [:]
    /// How often each request went out without a response count.
    private(set) var sentPlain: [String: Int] = [:]
    /// Test hook: from this moment on engine block 21 0B is three frames long instead of one.
    var grow0B: Double?
    static let extraECUs: [UInt16: [UInt8]] = [0x7A1: [0x01, 0x02]]
    /// Like the real car: the engine ECU also answers on 710 (same blocks, same contents).
    static let mirrors: [UInt16: UInt16] = [0x710: 0x7E0]
    /// 01 31 and the odometer (7E0 21 28) at the start (made-up figures).
    static let counterStart = 20_000.0
    static let odometerStart = 100_000.0
    /// Tank level at the start (inside the float's calibrated range); it then falls by what the engine burns.
    static let startFuel = 56.0
    /// The slope of the place the car stands at, as the ABS reads it (steps of 0.02 g).
    static let standTilt = (lat: -0.02, lon: 0.02)
    /// Outside temperature the meter shows (7C0 21 64), °C.
    static let outsideTemp = 16.5

    /// Distance driven since the emulator started (integral of the speed profile in `car(at:)`), km.
    static func distanceKm(at t: Double) -> Double {
        let perLoop: Double = 9250.0 / 3600   // 55 s accelerating to 100, 50 s at 100, 30 s braking (km·s/h)
        let n = (t / 180).rounded(.down)
        let c = t - n * 180
        var d = 0.0
        if c > 25 { let x = min(c, 80) - 25; d += 100.0 / 55 * x * x / 2 }
        if c > 80 { d += 100 * (min(c, 130) - 80) }
        if c > 130 { let x = min(c, 160) - 130; d += 100.0 / 30 * (30 * x - x * x / 2) }
        return n * perLoop + d / 3600
    }

    init(clock: @escaping () -> Double) {
        self.clock = clock
        self.start = clock()
    }

    private func jitter() -> Double { Double(rand.next() % 1000) / 1000 * 0.015 }

    // MARK: car model

    /// Speed profile of the 3-minute loop.
    static func profile(_ c: Double) -> (speed: Double, accelerating: Bool, braking: Bool) {
        switch c {
        case 25..<80: return (100 * (c - 25) / 55, true, false)
        case 80..<130: return (100, false, false)
        case 130..<160: return (100 * (160 - c) / 30, false, true)
        default: return (0, false, false)
        }
    }

    static func load(speed: Double, accelerating: Bool, braking: Bool) -> Double {
        braking && speed > 20 ? 12 : 18 + speed / 4 + (accelerating ? 20 : 0)
    }

    /// Fuel flow at loop time `c`, L/h: what the injection block reports (01 10 = 3 + load / 4 g/s gives the
    /// same once scaled by `FuelEconomy.mafFactor`, like on the real car); nothing during the fuel cut.
    static func fuelRate(_ c: Double) -> Double {
        let p = profile(c)
        let l = load(speed: p.speed, accelerating: p.accelerating, braking: p.braking)
        let cut = p.braking && p.speed > 20
        return FuelEconomy.mafFactor * FuelEconomy.litresPerHour(maf: 3 + l / 4, status: cut ? 4 : 2, load: l)
    }

    /// What the injection register (7E0 21 3C) holds, mL per 10 injections of one cylinder: the flow ÷ rpm.
    /// During the fuel cut it keeps a value (the real register freezes), which the app has to ignore.
    static func injected(load l: Double, rpm: Double) -> Double {
        FuelEconomy.mafFactor * FuelEconomy.litresPerHour(maf: 3 + l / 4, status: 2, load: l) / (max(300, rpm) * 0.018)
    }

    /// Litres burned since the start, from a per-second table of one loop.
    static let loopFuel: [Double] = {
        var acc = [0.0]
        var total = 0.0
        for sec in 0..<180 {
            for k in 0..<10 { total += fuelRate(Double(sec) + (Double(k) + 0.5) / 10) / 3600 / 10 }
            acc.append(total)
        }
        return acc
    }()

    static func fuelUsed(at t: Double) -> Double {
        let n = (t / 180).rounded(.down)
        let c = t - n * 180
        let i = min(179, Int(c))
        return n * loopFuel[180] + loopFuel[i] + (loopFuel[i + 1] - loopFuel[i]) * (c - Double(i))
    }

    /// The tank: the start level minus what was burned; a refuel puts it at a new level.
    func tank(at t: Double) -> Double {
        let k = FuelEconomy.receiptFactor
        if let r = refuel, t >= r.at { return max(5, r.to - k * (Self.fuelUsed(at: t) - Self.fuelUsed(at: r.at))) }
        return max(5, Self.startFuel - k * Self.fuelUsed(at: t))
    }

    func car(at t: Double) -> CarState {
        let c = t.truncatingRemainder(dividingBy: 180)
        let p = Self.profile(c)
        let speed = p.speed
        let shift = (c < 20 || c >= 170 || engineStopped(t) || cranking(t)) ? "P" : "D"
        let ups: [Double] = [0, 18, 35, 52, 68, 80]
        let gear = max(1, ups.filter { speed >= $0 }.count)
        let lockup = gear >= 4 && speed > 55
        var rpm = 680.0
        var turbine = shift == "P" ? 680.0 : 0
        if speed >= 1 {
            turbine = speed * GearEstimator.defaultK * GearEstimator.ratios[gear - 1]
            rpm = max(720, turbine * (lockup ? 1 : 1.05))
        }
        if engineStopped(t) { rpm = 0 }
        if cranking(t) { rpm = 220 }
        if let r = startShape?(t) { rpm = r }
        let load = Self.load(speed: speed, accelerating: p.accelerating, braking: p.braking)
        return CarState(speed: speed, rpm: rpm, gear: gear, lockup: lockup, shift: shift,
                        oil: 85 + 3 * sin(t / 100), coolant: coolantTemp?(t) ?? 90 + sin(t / 60),
                        atf: atfTemp?(t) ?? 82 + 4 * sin(t / 300),
                        fuel: tank(at: t), load: load,
                        throttle: p.accelerating ? 30 : (speed > 0 && !p.braking ? 16 : 13),
                        pedal: p.accelerating ? 32 : (speed > 0 && !p.braking ? 12 : 0),
                        fuelStatus: p.braking && speed > 20 ? 4 : 2,
                        turbine: turbine, outputShaft: speed * GearEstimator.defaultK)
    }

    /// The meter's fuel reading (7C0 21 29, raw = units × 2, recorded only): about 1.1 units a litre, 124 near the top.
    func panelRaw(_ s: CarState) -> UInt8 {
        UInt8(max(0, min(124, ((62 - (67.7 - s.fuel) * 1.1) * 2).rounded())))
    }

    /// The tilt as 21 05 reports it (steps of 0.0146 g), in g.
    static func fineG(_ v: Double) -> Double {
        let step = 4 * 0.03589 / 9.80665
        return (v / step).rounded() * step
    }

    /// What the adapter reads as the battery voltage (ATRV).
    func adapterVolts(_ t: Double) -> Double {
        voltage(t) ?? (engineOff(t) ? 12.5 : cranking(t) ? 10.0 : engineStopped(t) ? 12.0 : 14.1)
    }

    /// The float / sender (7C0 21 C4, raw): the level in C4, shifted by the slope while standing (as 21 05 reads
    /// it), at its top stop (12) above where it comes off; thrown about while moving, standing in D (creeping
    /// against the brake, +8) and for the first seconds after stopping. Like the real one in proportion to the
    /// supply voltage: the table's values are at 13.5 V.
    func c4Raw(_ s: CarState, _ t: Double) -> UInt8 {
        let c = t.truncatingRemainder(dividingBy: 180)
        let wobble = Double(rand.next() % 1000) / 1000 - 0.5
        var v = FuelLevel.c4(litres: s.fuel)
        if s.speed > 0 {
            v += (c < 80 ? 12 : c < 130 ? 0 : 8) + 6 * wobble
        } else {
            v = FuelLevel.reading(level: v, lat: Self.fineG(Self.standTilt.lat), lon: Self.fineG(Self.standTilt.lon))
            if s.shift != "P" { v += 8 }
            if c >= 160 && c < 163 { v += 10 * wobble }
        }
        if v < FuelLevel.offStop { return 12 }
        return UInt8(max(0, min(255, (v * adapterVolts(t) / FuelLevel.refVolts).rounded())))
    }

    // MARK: adapter

    /// Output for one command (ending with the '>' prompt) and how long the adapter takes.
    /// Returns an empty string for ATMA (monitoring continues until any character arrives).
    func handle(_ rawCmd: String) -> (String, Double) {
        commandCount += 1
        lastReply = nil
        if stuck { return ("", 0) }   // hung adapter: never answers
        let cmd = rawCmd.uppercased().replacingOccurrences(of: " ", with: "")
        if let r = restartAt, clock() - start >= r {
            restartAt = nil
            echo = true; headers = false; spaces = true; linefeeds = true; header = 0x7E0; cea = nil
            formatting = true; canFilter = 0; canMask = 0
        }
        let prefix = echo ? rawCmd + "\r" : ""
        let nl = linefeeds ? "\r\n" : "\r"
        func out(_ lines: [String], _ lat: Double) -> (String, Double) {
            (prefix + lines.joined(separator: nl) + nl + nl + ">", lat)
        }
        let t = clock() - start
        if cmd.isEmpty { return out([], 0.01) }
        if cmd == "ATRV" {
            return out([String(format: "%.1fV", adapterVolts(t) + jitter())], 0.03)
        }
        if cmd.hasPrefix("AT") { return at(String(cmd.dropFirst(2)), out) }
        busCommands += 1
        // Formatting off: the request goes out without its ISO-TP length byte and no ECU understands it.
        if !formatting { return out(["NO DATA"], 0.1) }
        var hex = cmd
        var count: Int?
        if hex.count % 2 == 1 { count = Int(String(hex.removeLast()), radix: 16) }   // response count
        guard let req = Hex.bytes(hex), !req.isEmpty else { return out(["?"], 0.02) }
        lastCount[hex] = count ?? 0
        if count == nil { sentPlain[hex, default: 0] += 1 }
        let dropped = drop.map { $0.cmd == hex && t >= $0.from && t < $0.to } ?? false
        guard !engineOff(t), !silent(t), !dropped, let payload = respond(req, t: t), Double(rand.next() % 1000) / 1000 >= failRate else {
            return out(["NO DATA"], 0.1 + jitter())
        }
        var frames = Self.isotpFrames(payload, ext: cea)
        // With a response count the adapter returns as soon as that many frames are in, cutting a longer answer
        // short. Without one, or when fewer frames come than announced, it waits a while for more.
        let matched = count.map { $0 >= 1 && frames.count >= $0 } ?? false
        if let n = count, n >= 1, frames.count > n { frames = Array(frames.prefix(n)) }
        if combined == .cut, header == 0x7E0, req == [0x21, 0x3C, 0x25] { frames = Array(frames.prefix(2)) }
        lastReply = (frames.count, matched)
        let rx = header &+ 8
        let lines = frames.map { format(id: rx, data: $0) }
        return out(lines, 0.04 + 0.012 * Double(frames.count) + (matched ? 0 : 0.06) + jitter())
    }

    private func format(id: UInt16, data: [UInt8]) -> String {
        var parts: [String] = []
        if headers { parts.append(Hex.h3(id)) }
        let body = headers ? data : Array(data.dropFirst(cea == nil ? 1 : 2))
        parts.append(contentsOf: body.map(Hex.h2))
        return spaces ? parts.joined(separator: " ") : parts.joined()
    }

    private func at(_ a: String, _ out: ([String], Double) -> (String, Double)) -> (String, Double) {
        switch a {
        case "Z", "WS", "D":
            echo = true; headers = false; spaces = true; linefeeds = true; header = 0x7E0; cea = nil
            formatting = true; canFilter = 0; canMask = 0
            let (s, _) = out(["", "ELM327 v1.5"], 0)
            return (s, 0.4)
        case "E0": echo = false; return out(["OK"], 0.02)
        case "E1": echo = true; return out(["OK"], 0.02)
        case "L0": linefeeds = false; return out(["OK"], 0.02)
        case "L1": linefeeds = true; return out(["OK"], 0.02)
        case "S0": spaces = false; return out(["OK"], 0.02)
        case "S1": spaces = true; return out(["OK"], 0.02)
        case "H0": headers = false; return out(["OK"], 0.02)
        case "H1": headers = true; return out(["OK"], 0.02)
        case "I": return out(["ELM327 v1.5"], 0.02)
        case "@1": return out(["OBDII to RS232 Interpreter (simulator)"], 0.02)
        case "DP": return out(["ISO 15765-4 (CAN 11/500)"], 0.02)
        case "MA": return monitor(out)
        case "CAF0": formatting = false; return out(["OK"], 0.02)
        case "CAF1": formatting = true; return out(["OK"], 0.02)
        case "CEA": cea = nil; return out(["OK"], 0.02)
        default: break
        }
        if a.hasPrefix("AT"), a.count == 3 { adaptiveTimingLog.append(a) }
        if a.hasPrefix("ST") { timeoutLog.append(a) }
        if a.hasPrefix("SH"), let v = UInt16(a.dropFirst(2), radix: 16) {
            header = v
            return out(["OK"], 0.02)
        }
        if a.hasPrefix("CEA"), let v = UInt8(a.dropFirst(3), radix: 16) {
            cea = v
            return out(["OK"], 0.02)
        }
        if a.count == 5, a.hasPrefix("CF") || a.hasPrefix("CM"), let v = UInt16(a.dropFirst(2), radix: 16) {
            if a.hasPrefix("CF") { canFilter = v } else { canMask = v }
            return out(["OK"], 0.02)
        }
        return out(["OK"], 0.02)
    }

    /// ATMA. Returns "" while the adapter goes on listening until any character arrives: nothing passes the
    /// filter, or few enough frames that it keeps up (`streamed` then says what it printed meanwhile).
    /// Otherwise what a cheap adapter does on a busy bus: a handful of frames, BUFFER FULL, and back to the prompt
    /// by itself. With ISO-TP formatting on, frames that are not ISO-TP come flagged "<DATA ERROR", as on a real
    /// ELM327.
    private func monitor(_ out: ([String], Double) -> (String, Double)) -> (String, Double) {
        let heard = broadcast.filter { ($0 & canMask) == (canFilter & canMask) }
        streaming = Double(heard.count) * broadcastHz <= 120 ? heard : []
        if heard.isEmpty || !streaming.isEmpty { return ("", 0) }
        var lines = (0..<13).map { monitorLine(heard[(bursts * 5 + $0) % heard.count], $0 + bursts) }
        bursts += 1
        lines.append("BUFFER FULL")
        return out(lines, 0.06)
    }

    /// The frames printed during a listen of `seconds` that the adapter kept up with (none on a silent plug).
    func streamed(_ seconds: Double) -> [String] {
        let ids = streaming
        streaming = []
        guard !ids.isEmpty else { return [] }
        return (0..<Int(seconds * broadcastHz)).flatMap { k in ids.map { monitorLine($0, k) } }
    }

    private func monitorLine(_ id: UInt16, _ k: Int) -> String {
        let data = (0..<8).map { UInt8(truncatingIfNeeded: 0x80 + Int(id) + $0 * 17 + k) }
        let parts = [Hex.h3(id)] + data.map(Hex.h2)
        return (spaces ? parts.joined(separator: " ") : parts.joined()) + (formatting ? " <DATA ERROR" : "")
    }

    // MARK: ECUs

    private func respond(_ req: [UInt8], t: Double) -> [UInt8]? {
        let s = car(at: t)
        let sid = req[0]
        if let ext = cea {
            guard header == 0x750, ext == 0x2A else { return nil }
            if sid == 0x21, req.count == 2 {
                switch req[1] {
                case 0x16: return [0x61, 0x16, 0x00, 0x00, 0x3D, 0x3D, 0x3D]
                case 0x30: return [0x61, 0x30, 0xAB, 0xAD, 0xAD, 0xAD, 0x00, 0x00]
                case 0x01: return [0x61, 0x01, 0x10, 0x20]
                default: return [0x7F, 0x21, 0x12]
                }
            }
            return [0x7F, sid, 0x11]
        }
        switch Self.mirrors[header] ?? header {
        case 0x7E0, 0x7DF: return engine(req, s, t)
        case 0x7E1: return trans(req, s, t)
        default:
            let lids = Catalog.reference21[header] ?? Self.extraECUs[header]
            guard let list = lids else { return nil }
            if sid == 0x21, req.count == 2 {
                let lid = req[1]
                guard list.contains(lid) || (header == 0x7C0 && Self.carMeterLIDs.contains(lid)) else { return [0x7F, 0x21, 0x12] }
                var data = Self.block(header, lid, length: 6 + Int(lid % 9))
                // The meter's three 8-byte records (4 frames) and its two one-byte unknowns.
                if header == 0x7C0 && lid == 0xC1 { data = Self.block(header, lid, length: 24) }
                if header == 0x7C0 && lid == 0xC6 { data = [UInt8(100 + Int(t / 60) % 20)] }
                if header == 0x7C0 && lid == 0xC4 { data = [c4Raw(s, t)] }
                func g(_ v: Double) -> UInt8 { UInt8(bitPattern: Int8(max(-127, min(127, (v * 50).rounded())))) }
                if header == 0x7C0 && lid == 0x29 { data = [panelRaw(s)] }
                // The outside temperature as the meter shows it, (°C + 40) × 2.
                if header == 0x7C0 && lid == 0x64 { data = [UInt8((Self.outsideTemp + 40) * 2)] }
                if header == 0x7B0 && lid == 0x46 { data[0] = UInt8(bitPattern: Int8(s.speed > 0 ? -2 : -1)) }
                // Lateral and fore-aft g (÷ 50), yaw rate (128 = 0), steering angle (0x7FF8 = 0): the slope while standing.
                if header == 0x7B0 && lid == 0x47 {
                    data = [g(s.speed > 0 ? -0.04 : Self.standTilt.lat), g(s.speed > 0 ? 0.06 : Self.standTilt.lon), 128, 0x7F, 0xF8]
                }
                // The same two accelerations in finer steps (128 = 0), engine speed, throttle, torque, flags.
                if header == 0x7B0 && lid == 0x05 {
                    let rpm = Int(s.rpm)
                    func fine(_ v: Double) -> UInt8 { UInt8(max(0, min(255, 128 + (v * 9.80665 / (4 * 0.03589)).rounded()))) }
                    data = [fine(s.speed > 0 ? -0.04 : Self.standTilt.lat), fine(s.speed > 0 ? 0.06 : Self.standTilt.lon), UInt8((rpm >> 8) & 0xFF), UInt8(rpm & 0xFF), UInt8(s.throttle), 2, 0x20]
                }
                return [0x61, lid] + data
            }
            return [0x7F, sid, 0x11]
        }
    }

    private func engine(_ req: [UInt8], _ s: CarState, _ t: Double) -> [UInt8]? {
        let sid = req[0]
        switch sid {
        case 0x01:
            return mode01(Array(req.dropFirst()), Self.mode01Supported, s, t)
        case 0x03, 0x07, 0x0A:
            if sid == 0x0A && !support0A { return nil }
            return [sid + 0x40, 0x00]
        case 0x06:
            guard req.count == 2 else { return [0x7F, 0x06, 0x12] }
            let mid = req[1]
            if mid % 0x20 == 0 { return [0x46, mid] + Self.bitmap(base: mid, set: Self.mids) }
            guard Self.mids.contains(mid) else { return nil }
            if Catalog.misfireMIDs.contains(mid) {
                let n = misfireCount?(mid, t) ?? misfires[mid] ?? 0
                return [0x46, mid, 0x0B, 0x24, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF,
                        mid, 0x0C, 0x24, UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF), 0x00, 0x00, 0xFF, 0xFF]
            }
            return [0x46, mid, 0x01, 0x0A, 0x01, 0x20, 0x00, 0x10, 0x02, 0x00]
        case 0x09:
            guard req.count == 2 else { return [0x7F, 0x09, 0x12] }
            switch req[1] {
            case 0x00: return [0x49, 0x00, 0x54, 0x40, 0x00, 0x00]
            case 0x02: return [0x49, 0x02, 0x01] + Array("SIMULATEDVIN00001".utf8)
            case 0x04: return [0x49, 0x04, 0x01] + Array("SIMCALID00000000".utf8)
            case 0x06: return [0x49, 0x06, 0x01, 0x12, 0x34, 0x56, 0x78]
            case 0x0A: return [0x49, 0x0A, 0x01] + Array("ECM\u{0}-EngineControl".utf8).prefix(20)
            default: return nil
            }
        case 0x21:
            if req == [0x21, 0x3C, 0x25] {
                // Both blocks in one answer: 61 3C, the injection block, 25, the shift block.
                switch combined {
                case .refused: return [0x7F, 0x21, 0x13]
                case .silent: return nil
                case .answers, .cut:
                    guard let a = engine([0x21, 0x3C], s, t), let b = engine([0x21, 0x25], s, t), a[0] == 0x61, b[0] == 0x61 else { return nil }
                    return a + b.dropFirst()
                }
            }
            guard req.count == 2 else { return [0x7F, 0x21, 0x13] }
            let lid = req[1]
            let known = (Catalog.reference21[0x7E0] ?? []).contains(lid) || Self.extraEngineLIDs.contains(lid)
                || Self.carEngineLIDs.contains(lid)
            guard known, lid != 0x22 || support2122 else { return [0x7F, 0x21, 0x12] }
            var data: [UInt8]
            switch lid {
            case 0x51:
                data = Self.block(0x7E0, lid, length: 31)
                data[9] = UInt8(max(0, min(255, (s.oil + 40).rounded())))
                data[7] = UInt8(max(0, min(255, (s.oil + 38).rounded())))
            case 0x3C:
                // Injection volume (mL per 10 injections × 32000), injection time (ms × 1000), trims: 6 bytes, as
                // on the car.
                data = Self.block(0x7E0, lid, length: 6)
                let raw = Int(max(0, min(65535, (Self.injected(load: s.load, rpm: s.rpm) * 32000).rounded())))
                data[0] = UInt8(raw >> 8)
                data[1] = UInt8(raw & 0xFF)
                data[2] = 0x09
                data[3] = 0xD8
                data[4] = 0x86
                data[5] = 0x84
            case 0x25:
                data = [UInt8](repeating: 0, count: 9)
                data[0] = 0x08
                switch s.shift {
                case "P": data[3] = 0x80
                case "R": data[3] = 0x40
                case "N": data[3] = 0x20
                default: data[3] = 0x10
                }
                if blankSelector?(t) == true { data[3] = 0 }
            case 0x28:
                let km = Int(Self.odometerStart + Self.distanceKm(at: t).rounded(.down))
                data = [UInt8((km >> 16) & 0xFF), UInt8((km >> 8) & 0xFF), UInt8(km & 0xFF)]
            case 0x0B:
                data = [UInt8(Int(t) & 0xFF), 0x10, 0x20, 0x30]
                if let g = grow0B, t >= g { data += [0x40, 0x50, 0x60, 0x70, 0x80, 0x90, 0xA0, 0xB0] }
            case 0x37:
                data = Self.block(0x7E0, lid, length: 17)
                data[15] = 0x80 | (s.fuelStatus == 4 ? 0x40 : 0) | (s.pedal == 0 ? 0x04 : 0)
                let last = lastStart(before: t)
                let c = car(at: last.at).coolant
                data[0] = UInt8(max(0, min(255, ((c + 40) * 850 / 531).rounded())))
                data[1] = UInt8(max(0, min(255, ((Self.intakeAir + 40) * 8 / 5).rounded())))
                let steps = min(254, Int(last.stood / 600))
                data[10] = UInt8(steps >> 8)
                data[11] = UInt8(steps & 0xFF)
            case 0x22:
                // ATF temperature, flags, gear − 1 (0 while not in D), output-shaft and turbine speed ÷ 50.
                func q(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v / 50).rounded()))) }
                data = [0x00, UInt8(max(0, min(255, (s.atf + 40).rounded()))), 0x00,
                        s.shift == "D" && s.speed > 0 ? UInt8(s.gear - 1) : 0, q(s.outputShaft), q(s.turbine), 0x00]
            case 0xAD:
                data = Self.block(0x7E0, lid, length: 26)
            case 0x55:
                data = [0x94, 0x88, 0x8E, 0x90, 0x8B, 0x90, 0x86, 0x8D, 0x88, 0x87]
            case 0x3A, 0x33:
                data = Self.block(0x7E0, lid, length: lid == 0x3A ? 14 : 6)
            default:
                data = Self.block(0x7E0, lid, length: lid == 0x01 ? 22 : 8 + Int(lid % 7))
            }
            return [0x61, lid] + data
        case 0x22:
            return [0x7F, 0x22, 0x11]
        default:
            return [0x7F, sid, 0x11]
        }
    }

    private func trans(_ req: [UInt8], _ s: CarState, _ t: Double) -> [UInt8]? {
        let sid = req[0]
        switch sid {
        case 0x01: return mode01(Array(req.dropFirst()), Self.transMode01, s, t)
        case 0x03, 0x07, 0x0A: return sid == 0x0A && !support0A ? nil : [sid + 0x40, 0x00]
        case 0x21:
            guard req.count == 2 else { return [0x7F, 0x21, 0x13] }
            switch req[1] {
            case 0x82:
                let raw = Int(((s.atf + 40) * 256).rounded())
                return [0x61, 0x82, UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]
            case 0x85 where support2185:
                // Real car: 01 00 10 parked, 02…05 00 10 / 20 18 driving; the lock-up bit (0x80) is left out here.
                return [0x61, 0x85, s.shift == "D" ? UInt8(s.gear) : 1, 0x00, 0x10]
            case 0x81:
                func q(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v / 50).rounded()))) }
                return [0x61, 0x81, q(s.turbine), 0x25, 0xC0, q(s.outputShaft), 0x34, 0x00]
            case 0xA0: return [0x61, 0xA0] + Self.block(0x7E1, 0xA0, length: 12)
            default: return [0x7F, 0x21, 0x12]
            }
        default: return [0x7F, sid, 0x11]
        }
    }

    private func mode01(_ pids: [UInt8], _ supported: Set<UInt8>, _ s: CarState, _ t: Double) -> [UInt8]? {
        var out: [UInt8] = [0x41]
        for pid in pids {
            if pid % 0x20 == 0 {
                if pid == 0 || supported.contains(pid) { out += [pid] + Self.bitmap(base: pid, set: supported) }
                continue
            }
            guard supported.contains(pid) else { continue }
            out.append(pid)
            out += value(pid, s, t)
        }
        return out.count > 1 ? out : nil
    }

    /// The intake air temperature (01 0F), °C.
    static let intakeAir = 30.0

    /// The last start at or before `t`: when the engine caught, and how long it had been off before (the stretch
    /// standing before it; `offBefore` added when that goes back to time 0). Looked for in steps of 0.25 s,
    /// at most an hour back for the run and the stand each.
    func lastStart(before t: Double) -> (at: Double, stood: Double) {
        func standing(_ x: Double) -> Bool { engineOff(x) || engineStopped(x) || cranking(x) }
        let step = 0.25, reach = 3600.0
        var s = t
        while s > 0, t - s < reach, standing(s) { s -= step }
        if s <= 0 || standing(s) { return (0, offBefore) }       // no run yet
        while s > 0, t - s < 2 * reach, !standing(s) { s -= step }
        if s <= 0 { return (0, offBefore) }                      // running since time 0
        let caught = s + step
        while s > 0, caught - s < reach, standing(s) { s -= step }
        return (caught, caught - max(0, s) + (s <= 0 ? offBefore : 0))
    }

    /// The engine speed after the starter lets go, like the starts recorded on the car: `crankEnd` is when the
    /// cranking ends. Normal: 560 rpm at once, 900 rpm within 0.15 s, 1300 rpm at 1 s, idle after 6 s. Rough
    /// (`fallBack`): up to 500 rpm, back to 330 rpm for 0.2 s, and 900 rpm only after 0.85 s.
    static func startFlare(crankEnd: Double, fallBack: Bool = false) -> (Double) -> Double? {
        { t in
            let u = t - crankEnd
            guard u >= 0, u < 6 else { return nil }
            func line(_ a: Double, _ b: Double, _ ra: Double, _ rb: Double) -> Double { ra + (rb - ra) * (u - a) / (b - a) }
            if fallBack {
                switch u {
                case ..<0.15: return line(0, 0.15, 300, 500)
                case ..<0.3: return line(0.15, 0.3, 500, 330)
                case ..<0.45: return 330
                case ..<0.85: return line(0.45, 0.85, 330, 920)
                case ..<1.5: return line(0.85, 1.5, 920, 1100)
                default: return line(1.5, 6, 1100, 680)
                }
            }
            switch u {
            case ..<0.15: return line(0, 0.15, 560, 950)
            case ..<1.0: return line(0.15, 1.0, 950, 1300)
            default: return line(1.0, 6, 1300, 680)
            }
        }
    }

    /// Like the real engine computer: 0 while the engine stands (ignition off or on, or the starter turning),
    /// otherwise the seconds since it last caught.
    func engineRunTime(at t: Double) -> Double {
        func standing(_ x: Double) -> Bool { engineOff(x) || engineStopped(x) || cranking(x) }
        if standing(t) { return 0 }
        var s = t
        while s > 0, !standing(s) { s -= 0.1 }
        return t - max(0, s)
    }
    private func value(_ pid: UInt8, _ s: CarState, _ t: Double) -> [UInt8] {
        func b(_ v: Double) -> UInt8 { UInt8(max(0, min(255, v.rounded()))) }
        func w(_ v: Double) -> [UInt8] { let x = Int(max(0, min(65535, v.rounded()))); return [UInt8(x >> 8), UInt8(x & 0xFF)] }
        switch pid {
        case 0x01: return [0x00, 0x07, 0xE5, 0x00]
        case 0x03: return [s.fuelStatus, 0x00]
        case 0x04: return [b(s.load * 2.55)]
        case 0x05: return [b(s.coolant + 40)]
        case 0x06, 0x08: return [b(128 + 3 * sin(t))]
        case 0x07: return [137]
        case 0x09: return [135]
        case 0x0C: return w(s.rpm * 4)
        case 0x0D: return [b(s.speed)]
        case 0x0E: return [b((12 + s.speed / 10 + 64) * 2)]
        case 0x0F: return [b(Self.intakeAir + 40)]
        case 0x10: return w((3 + s.load / 4) * 100)   // g/s × 100: the fuel model in fuelRate()
        case 0x11: return [b(s.throttle * 2.55)]
        case 0x13: return [0x33]
        case 0x15, 0x19: return [b(0.7 * 200), 0xFF]
        case 0x1C: return [0x01]
        case 0x1F: return w(runTime?(t) ?? engineRunTime(at: t))
        case 0x21: return [0, 0]
        case 0x2E: return [s.speed > 0 ? 51 : 0]        // purge valve: 20 % while moving, shut while standing
        case 0x30: return [79]
        case 0x31: return w(Self.counterStart + Self.distanceKm(at: t).rounded(.down))
        case 0x33: return [100]
        case 0x34, 0x38: return [0x80, 0x00, 0x80, 0x00]
        case 0x3C, 0x3D: return w((520 + 40) * 10)
        case 0x41: return [0x00, 0x07, 0xE5, 0x00]
        case 0x42: return w(13_600)
        case 0x43: return w(s.load * 2.55)
        case 0x44: return [0x80, 0x00]
        case 0x45: return [b(s.throttle * 1.5)]
        case 0x46: return [b(24 + 40)]
        case 0x47: return [b(s.throttle * 2.55 + 80)]
        case 0x49: return [b(s.pedal * 2.55 + 40)]
        case 0x4A: return [b(s.pedal * 2.55 + 20)]
        case 0x4C: return [b(s.throttle * 2.55)]
        case 0x4D, 0x4E: return [0, 0]
        default: return [UInt8](repeating: 0, count: Mode01.lengths[pid] ?? 1)
        }
    }

    static func bitmap(base: UInt8, set: Set<UInt8>) -> [UInt8] {
        var bits = [UInt8](repeating: 0, count: 4)
        for i in 0..<32 {
            let pid = Int(base) + i + 1
            guard pid <= 0xFF, set.contains(UInt8(pid)) else { continue }
            bits[i / 8] |= 0x80 >> UInt8(i % 8)
        }
        return bits
    }

    static func block(_ header: UInt16, _ lid: UInt8, length: Int) -> [UInt8] {
        (0..<length).map { i in UInt8((Int(header) * 31 + Int(lid) * 131 + i * 17) & 0xFF) }
    }

    static func isotpFrames(_ p: [UInt8], ext: UInt8?) -> [[UInt8]] {
        let pre: [UInt8] = ext.map { [$0] } ?? []
        let sfMax = ext == nil ? 7 : 6
        if p.count <= sfMax { return [pre + [UInt8(p.count)] + p] }
        var frames: [[UInt8]] = []
        let ffData = ext == nil ? 6 : 5
        let cfData = ext == nil ? 7 : 6
        frames.append(pre + [0x10 | UInt8((p.count >> 8) & 0x0F), UInt8(p.count & 0xFF)] + Array(p.prefix(ffData)))
        var i = ffData
        var seq: UInt8 = 1
        while i < p.count {
            frames.append(pre + [0x20 | (seq & 0x0F)] + Array(p[i..<min(i + cfData, p.count)]))
            i += cfData
            seq &+= 1
        }
        return frames
    }
}

/// Byte-level transport around the emulator (simulator build): answers arrive in 20-byte BLE-sized chunks.
final class EmulatorTransport: ByteTransport, @unchecked Sendable {
    var onReceive: ((Data) -> Void)?
    var onLinkChange: ((Bool) -> Void)?
    var onStatus: ((String) -> Void)?
    var onEvent: ((String) -> Void)?
    private let q = DispatchQueue(label: "obdmeter.emulator")
    private var ready = false
    private var monitoring = false
    private var monitorStart = 0.0
    private var pendingText = ""
    let emulator: ELMEmulator

    init() {
        emulator = ELMEmulator(clock: { ProcessInfo.processInfo.systemUptime })
    }

    var isLinkReady: Bool { q.sync { ready } }

    func start() {
        onStatus?("CONNECTING SIMULATED ADAPTER…")
        q.asyncAfter(deadline: .now() + 0.8) {
            self.ready = true
            self.onStatus?("SIMULATED ADAPTER (NO BLUETOOTH IN SIMULATOR)")
            self.onLinkChange?(true)
        }
    }

    func reconnect() {
        q.async {
            self.ready = false
            self.pendingText = ""
            self.monitoring = false
            self.emulator.stuck = false
            self.onStatus?("SIMULATED ADAPTER DISCONNECTED · RECONNECTING…")
            self.onLinkChange?(false)
            self.q.asyncAfter(deadline: .now() + 1) {
                self.ready = true
                self.onStatus?("SIMULATED ADAPTER (NO BLUETOOTH IN SIMULATOR)")
                self.onLinkChange?(true)
            }
        }
    }

    func send(_ data: Data) {
        q.async {
            guard self.ready else { return }
            let s = String(decoding: data, as: UTF8.self)
            if self.monitoring {
                self.monitoring = false
                let heard = self.emulator.streamed(ProcessInfo.processInfo.systemUptime - self.monitorStart)
                self.deliver((heard + ["STOPPED"]).joined(separator: "\r") + "\r\r>", after: 0.02)
                return
            }
            self.pendingText += s
            while let r = self.pendingText.firstIndex(of: "\r") {
                let cmd = String(self.pendingText[..<r])
                self.pendingText.removeSubrange(...r)
                let (reply, lat) = self.emulator.handle(cmd)
                if reply.isEmpty && cmd.uppercased().replacingOccurrences(of: " ", with: "") == "ATMA" {
                    self.monitoring = true
                    self.monitorStart = ProcessInfo.processInfo.systemUptime
                    continue
                }
                self.deliver(reply, after: lat)
            }
        }
    }

    private func deliver(_ text: String, after: Double) {
        let bytes = Array(text.utf8)
        var chunks: [Data] = []
        var i = 0
        while i < bytes.count {
            chunks.append(Data(bytes[i..<min(i + 20, bytes.count)]))
            i += 20
        }
        for (k, c) in chunks.enumerated() {
            q.asyncAfter(deadline: .now() + after + Double(k) * 0.002) { self.onReceive?(c) }
        }
    }
}
