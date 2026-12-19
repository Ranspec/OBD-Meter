import Foundation

enum Tier: Int, Codable, CaseIterable, Comparable {
    case realtime = 0, s1, s2, s5, s10, s30, s60, m10

    var period: Double {
        switch self {
        case .realtime: return 0.5
        case .s1: return 1
        case .s2: return 2
        case .s5: return 5
        case .s10: return 10
        case .s30: return 30
        case .s60: return 60
        case .m10: return 600
        }
    }

    var name: String {
        switch self {
        case .realtime: return "real-time"
        case .s1: return "1s"
        case .s2: return "2s"
        case .s5: return "5s"
        case .s10: return "10s"
        case .s30: return "30s"
        case .s60: return "60s"
        case .m10: return "10min"
        }
    }

    static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
}

struct PollItem: Codable, Hashable {
    var id: String
    var ecu: ECU
    var command: String          // request hex, e.g. "2151", "010C0D"; "ATRV" for adapter voltage
    var tier: Tier
    /// Interval adapts: after 10 identical answers in a row it slows to 10 min, any change restores it.
    var adaptive: Bool = false
    var isVoltage: Bool = false
    /// Feeds the dashboard: never pushed back behind background data.
    var dashboard: Bool = false
    /// Realtime items only: run on every `stride`-th realtime turn (2 = once a second); 0 = not while moving.
    var stride: Int = 1
    /// Which turn of the stride it runs on (0 ..< stride).
    var phase = 0
    /// In P mode (gear P and speed 0; speed 0 alone where the car does not tell its gear) the turns are counted
    /// from 0 and the item runs on every `stoppedStride`-th of them instead (0 = not read in P mode). nil = no
    /// difference to driving.
    var stoppedStride: Int?
    var stoppedPhase = 0
    /// Read with the adapter's adaptive timing switched off (its full timeout): the meter sends long answers
    /// slowly, and with adaptive timing only the first two frames arrive.
    var patient = false
    /// Realtime items only: gives way (`Scheduler.yields`) until every dashboard value has been read once, while a
    /// read that was brought forward waits, and while the engine does not run (the starter's voltage and the last
    /// misfire count need the time then). For the blocks under study.
    var yields = false
    /// Realtime items only: stands in for this item (its id) and runs only while that one is switched off
    /// (the coarse tilt 7B0 21 47 for the fine one, 21 05).
    var fallbackFor: String?

    static let dashboardIDs: Set<String> = ["7E0:2125", "7E0:2128", "7E1:2181", "7E1:2182", "ELM:ATRV"]
    /// Read right after the gear block on the same ECU, once a second (lock-up from the turbine slip).
    static let turbineCommand = "2181"
    /// Realtime turns are every 0.5 s; rpm + speed run on every 2nd one (once a second), the gear block and the
    /// turbine speed (one visit to the transmission ECU) on every `gearStride`-th.
    static let realtimeStride = 2
    static let gearStride = 4

    init(_ ecu: ECU, _ command: String, _ tier: Tier, adaptive: Bool = false, isVoltage: Bool = false) {
        self.ecu = ecu
        self.command = command
        self.tier = tier
        self.adaptive = adaptive
        self.isVoltage = isVoltage
        self.id = (isVoltage ? "ELM" : ecu.key) + ":" + command
        let req = Hex.bytes(command) ?? []
        self.dashboard = PollItem.dashboardIDs.contains(id)
            || (ecu == .engine && req.first == 0x01 && req.dropFirst().contains { [0x01, 0x05, 0x10, 0x31].contains($0) })
    }

    var request: [UInt8] { Hex.bytes(command) ?? [] }
    var mode01PIDs: [UInt8]? {
        let r = request
        guard r.first == 0x01, r.count >= 2, !isVoltage else { return nil }
        return Array(r.dropFirst())
    }
}

struct ScanBlock: Codable, Hashable {
    var command: String
    var length: Int
    var frames: Int
}

struct ScanECU: Codable {
    var ecu: ECU
    var blocks: [ScanBlock]
}

/// Result of "Scan vehicle": what this car answers. Saved as JSON and used to build the reading plan.
struct ScanSummary: Codable {
    var version = 1
    var date: Date
    var adapter: String
    var mode01: [String: [UInt8]]
    var mode06: [UInt8]
    var mode09: [UInt8]
    var busyIDs: [UInt16]
    var ecus: [ScanECU]
    var notes: [String]

    func supports(_ ecu: ECU, _ command: String) -> Bool {
        ecus.first(where: { $0.ecu == ecu })?.blocks.contains(where: { $0.command == command }) ?? false
    }

    var blockCount: Int { ecus.reduce(0) { $0 + $1.blocks.count } }
}

/// Which reading plan is in use.
enum Focus: String {
    case daily
    /// The full plan (all scanned blocks), for research.
    case all

    var note: String {
        switch self {
        case .daily: return "daily plan (fuel flow and gear while moving; float reading C4 and body tilt in P)"
        case .all: return "all data"
        }
    }
}

enum PlanBuilder {
    /// The plan in use.
    static var focus: Focus = .daily

    struct Result {
        var realtime: [PollItem]
        var items: [PollItem]
        var source: String
        /// The realtime 21 85 read (current gear, lock-up), nil if the car has none.
        var gear: PollItem?
        /// The realtime 7E0 21 22 read (daily plan: the gear as the engine computer has it), nil without it.
        var gear22: PollItem?
        /// Request IDs left out because another ID answers the same (mirror → original).
        var mirrors: [ECU: ECU] = [:]
        var focus: Focus = .all
        /// How often a realtime turn starts; items with `stride` n run on every n-th turn.
        var realtimePeriod = 0.5
    }

    static func mode01Command(_ pids: [UInt8]) -> String { "01" + pids.map(Hex.h2).joined() }

    /// Where 21 85 (current gear) is read: the transmission ECU on this car; the engine ECU on some others.
    static func gearECU(_ scan: ScanSummary?) -> ECU? {
        guard let scan = scan else { return .trans }
        if scan.supports(.trans, "2185") { return .trans }
        if scan.supports(.engine, "2185") { return .engine }
        return nil
    }

    /// Some ECUs answer on two request IDs with the same blocks and the same contents (this car:
    /// 710 = 7E0, 711 = 7E1, 730 = 7B0, 784 = 780, 7A1 = 7A0, 7B5 = 7B4, 7C6 = 7C4). Reading both only
    /// doubles the load, so the second one is left out. Known ECUs are kept in preference, then the lower ID.
    static func mirrors(_ scan: ScanSummary) -> [ECU: ECU] {
        let known = Set(Catalog.knownECUs.map(\.tx))
        let ordered = scan.ecus.sorted { a, b in
            let ka = known.contains(a.ecu.tx) && a.ecu.ext == nil, kb = known.contains(b.ecu.tx) && b.ecu.ext == nil
            return ka != kb ? ka : a.ecu < b.ecu
        }
        var kept: [ScanECU] = []
        var out: [ECU: ECU] = [:]
        for e in ordered {
            if e.blocks.count >= 5, let twin = kept.first(where: { $0.ecu.ext == e.ecu.ext && $0.blocks == e.blocks }) {
                out[e.ecu] = twin.ecu
            } else {
                kept.append(e)
            }
        }
        return out
    }

    static func build(scan: ScanSummary?, mode01: [UInt16: Set<UInt8>], mode06: Set<UInt8>,
                      includeGearBlock: Bool = true, includeGear22: Bool = true) -> Result {
        if focus == .daily {
            return buildDaily(scan: scan, mode01: mode01, mode06: mode06, includeGearBlock: includeGearBlock,
                              includeGear22: includeGear22)
        }
        var rt: [PollItem] = []
        var items: [PollItem] = []
        let engine = mode01[0x7E0] ?? []

        // Realtime: gear block first (on the transmission ECU), then rpm + speed in one request, so the
        // adapter is left on the engine ECU, where most of the other reads go.
        let gearAt = includeGearBlock ? gearECU(scan) : nil
        var gear = gearAt.map { PollItem($0, "2185", .realtime) }
        gear?.stride = PollItem.gearStride
        if let g = gear { rt.append(g) }
        // Turbine speed on the same ECU right after the gear block, every other gear read (every 2 s):
        // no extra header switch.
        let turbineAt = gearAt.flatMap { g in scan.map { $0.supports(g, PollItem.turbineCommand) } ?? (g == .trans) ? g : nil }
        if let t = turbineAt {
            var it = PollItem(t, PollItem.turbineCommand, .realtime)
            it.stride = PollItem.gearStride
            rt.append(it)
        }
        var rpmSpeed: [PollItem] = []
        if engine.isEmpty || (engine.contains(0x0C) && engine.contains(0x0D)) {
            rpmSpeed.append(PollItem(.engine, "010C0D", .realtime))
        } else {
            if engine.contains(0x0C) { rpmSpeed.append(PollItem(.engine, "010C", .realtime)) }
            if engine.contains(0x0D) { rpmSpeed.append(PollItem(.engine, "010D", .realtime)) }
        }
        // Without the gear block the gear is estimated from rpm ÷ speed: read them twice a second (no header switch).
        for var it in rpmSpeed { it.stride = gear == nil ? 1 : PollItem.realtimeStride; rt.append(it) }

        // Mode 01 on the engine ECU, by importance.
        var used: Set<UInt8> = Mode01.bitmapPIDs.union([0x0C, 0x0D])
        let s1 = Catalog.s1PIDs.filter { engine.contains($0) }
        for g in Mode01.groups(s1, max: 3) { items.append(PollItem(.engine, mode01Command(g), .s2)) }
        used.formUnion(s1)
        let fuel = Catalog.fuelPIDs.filter { engine.contains($0) }
        if fuel.count == Catalog.fuelPIDs.count { items.append(PollItem(.engine, mode01Command(fuel), .s2)) }
        used.formUnion(fuel)
        let s10 = Catalog.s10PIDs.filter { engine.contains($0) }
        for g in Mode01.groups(s10) { items.append(PollItem(.engine, mode01Command(g), .s10)) }
        used.formUnion(s10)
        let m10 = engine.filter { Catalog.m10PIDs.contains($0) && !used.contains($0) }.sorted()
        for g in Mode01.groups(m10) { items.append(PollItem(.engine, mode01Command(g), .m10)) }
        used.formUnion(m10)
        let rest = engine.subtracting(used).sorted()
        for g in Mode01.groups(rest) { items.append(PollItem(.engine, mode01Command(g), .s30)) }

        // Mode 01 on the transmission ECU.
        let trans = (mode01[0x7E1] ?? []).subtracting(Mode01.bitmapPIDs).sorted()
        for g in Mode01.groups(trans) { items.append(PollItem(.trans, mode01Command(g), .s30)) }

        // Trouble codes and on-board monitor results.
        for c in ["03", "07", "0A"] { items.append(PollItem(.engine, c, .m10)) }
        if !trans.isEmpty { for c in ["03", "07", "0A"] { items.append(PollItem(.trans, c, .m10)) } }
        let mids = mode06.subtracting(Mode01.bitmapPIDs).sorted()
        for m in mids { items.append(PollItem(.engine, "06" + Hex.h2(m), .m10)) }

        // Adapter-measured battery voltage.
        items.append(PollItem(.engine, "ATRV", .s10, isVoltage: true))

        // Toyota enhanced blocks.
        var mirrored: [ECU: ECU] = [:]
        if let scan = scan {
            mirrored = mirrors(scan)
            for e in scan.ecus where mirrored[e.ecu] == nil {
                for b in e.blocks {
                    if b.command == "2185" && e.ecu == gearAt { continue }
                    if b.command == PollItem.turbineCommand && e.ecu == turbineAt { continue }
                    let req = Hex.bytes(b.command) ?? []
                    if req.first == 0x21, req.count == 2 {
                        let (tier, adaptive) = Catalog.tier21(e.ecu, req[1])
                        items.append(PollItem(e.ecu, b.command, tier, adaptive: adaptive))
                    } else {
                        items.append(PollItem(e.ecu, b.command, .s60, adaptive: true))
                    }
                }
            }
        } else {
            for (tx, lids) in Catalog.reference21.sorted(by: { $0.key < $1.key }) {
                let ecu = ECU(tx)
                for lid in lids {
                    if lid == 0x85 && ecu == gearAt { continue }
                    if lid == 0x81 && ecu == turbineAt { continue }
                    let (tier, adaptive) = Catalog.tier21(ecu, lid)
                    items.append(PollItem(ecu, "21" + Hex.h2(lid), tier, adaptive: adaptive))
                }
            }
        }

        var seen = Set<String>()
        items = items.filter { seen.insert($0.id).inserted }
        return Result(realtime: rt, items: items, source: scan == nil ? "reference-car defaults" : "scan of this car",
                      gear: gear, mirrors: mirrored)
    }

    static var research = true

    /// The engine computer's injection block and P/R/N/D in one request (daily plan).
    static let combinedCommand = "213C25"
    /// The voltage read every 2 s in P mode (daily plan).
    static let voltsInPID = "ELM:ATRV.P"

    /// One block under study: not understood yet, so it is read every second or two and recorded raw.
    /// `moving` / `standing`: the turn (half a second each, counted modulo `movingEvery` / `standingEvery`) it runs
    /// on in driving / P mode; nil = not read then. `movingEvery` / `standingEvery`: every this many turns
    /// (2 = once a second, 4 = every 2 s).
    struct Study {
        var ecu: ECU
        var command: String
        var moving: Int?
        var standing: Int?
        var movingEvery = 2
        var standingEvery = 2
    }

    static let studying: [Study] = [
        Study(ecu: .meter, command: "21C6", moving: nil, standing: 0, standingEvery: 4),
        Study(ecu: .engine, command: "2155", moving: 3, standing: nil, movingEvery: 4),
        Study(ecu: .engine, command: "2139", moving: 1, standing: nil),
        Study(ecu: .engine, command: "21AD", moving: 0, standing: nil),
        Study(ecu: .engine, command: "213A", moving: 0, standing: nil, movingEvery: 4),
        Study(ecu: .engine, command: "2133", moving: 2, standing: nil, movingEvery: 4),
    ]
    static let studyWaiting: [(ECU, String)] = [
        (.engine, "2121"), (.engine, "21A1"),
        (.engine, "21A7"), (.engine, "21D1"), (.engine, "2126"), (.meter, "2112"), (.trans, "2122"), (.trans, "2125"),
        (.abs, "2106"), (.abs, "2143"), (.abs, "2141"), (.abs, "2104"), (.abs, "211C"), (.abs, "210C"),
        (.abs, "211F"), (.abs, "213F"), (.abs, "215A"), (.abs, "213A"),
    ]

    static func buildDaily(scan: ScanSummary?, mode01: [UInt16: Set<UInt8>], mode06: Set<UInt8> = [],
                           includeGearBlock: Bool, includeGear22: Bool = true) -> Result {
        let engine = mode01[0x7E0] ?? []
        func has(_ ecu: ECU, _ command: String) -> Bool {
            if let s = scan { return s.supports(ecu, command) }
            guard let b = Hex.bytes(command), b.count == 2, b[0] == 0x21 else { return false }
            return Catalog.reference21[ecu.tx]?.contains(b[1]) ?? false
        }
        func rt(_ ecu: ECU, _ command: String, moving: Int, phase: Int = 0, standing: Int?, standingPhase: Int = 0) -> PollItem {
            var it = PollItem(ecu, command, .realtime)
            it.stride = moving
            it.phase = phase
            it.stoppedStride = standing
            it.stoppedPhase = standingPhase
            return it
        }
        var items: [PollItem] = []
        var realtime: [PollItem] = []
        var meterStudy: [PollItem] = []
        // Turns are 0.5 s: stride 1 = twice a second, 2 = once a second, 4 = every 2 s, 10 = every 5 s.
        // Phase 0 is turn 1, phase 1 turn 2 (P mode counts its turns from the moment it began).
        // The order of this list is the order of the ECUs within a turn: 7B0, 7E0, 7C0, 7E1.
        if has(.abs, "2105") {
            realtime.append(rt(.abs, "2105", moving: 0, standing: 2, standingPhase: 1))
        }
        if has(.abs, "2147") {
            // Only where the fine tilt is missing: in the plan when the scan has no 21 05, otherwise standing in
            // for it once the car has refused it (`fallbackFor`).
            var it = rt(.abs, "2147", moving: 0, standing: 2, standingPhase: 1)
            if has(.abs, "2105") { it.fallbackFor = PollItem(.abs, "2105", .realtime).id }
            realtime.append(it)
        }
        let pids = Catalog.fuelFocusPIDs.filter { engine.isEmpty || engine.contains($0) }
        if !pids.isEmpty { realtime.append(rt(.engine, mode01Command(pids), moving: 1, standing: 1)) }
        if has(.engine, "213C") && has(.engine, "2125") {
            let both = rt(.engine, combinedCommand, moving: 1, standing: 1)
            realtime.append(both)
            for c in ["213C", "2125"] {
                var it = rt(.engine, c, moving: 1, standing: 1)
                it.fallbackFor = both.id
                realtime.append(it)
            }
        } else {
            if has(.engine, "213C") { realtime.append(rt(.engine, "213C", moving: 1, standing: 1)) }
            if has(.engine, "2125") { realtime.append(rt(.engine, "2125", moving: 1, standing: 1)) }
        }
        // The adapter's voltage in P mode every 2 s (every 30 s otherwise, below): each float reading is corrected
        // with a voltage read within 3 s of it. An id of its own, apart from the 30 s read.
        var volts = PollItem(.engine, "ATRV", .realtime, isVoltage: true)
        volts.id = voltsInPID
        volts.dashboard = false
        volts.stride = 0
        volts.stoppedStride = 4
        volts.stoppedPhase = 2
        realtime.append(volts)
        // The gear as the engine computer has it. Without a scan it is simply asked for: this car answers it,
        // and one that does not is found out within seconds (the reference list does not have the block).
        var gear22: PollItem?
        if includeGear22, has(.engine, "2122") || scan == nil {
            let item = rt(.engine, "2122", moving: 2, phase: 0, standing: 0)
            gear22 = item
            realtime.append(item)
        }
        let mix = engine.isEmpty ? [] : Catalog.mixturePIDs.filter { engine.contains($0) }
        if !mix.isEmpty {
            realtime.append(rt(.engine, mode01Command(mix), moving: 4, phase: 0, standing: 4, standingPhase: 1))
        }
        if engine.contains(Catalog.purgePID) {
            realtime.append(rt(.engine, mode01Command([Catalog.purgePID]), moving: 4, phase: 2, standing: 4, standingPhase: 3))
        }
        // The blocks under study. Without a scan they are simply asked for (the reference list does not have them
        // all); one the car refuses or does not answer is dropped within seconds.
        if research {
            for s in studying where scan == nil || has(s.ecu, s.command) {
                var it = rt(s.ecu, s.command, moving: s.moving == nil ? 0 : s.movingEvery, phase: s.moving ?? 0,
                            standing: s.standing == nil ? 0 : s.standingEvery, standingPhase: s.standing ?? 0)
                it.yields = s.ecu != .meter     // the meter's are wanted from the first second, like the float
                if s.ecu == .meter { meterStudy.append(it) } else { realtime.append(it) }
            }
        }
        // The float / sender (7C0 21 C4): the tank level comes from it, in P mode (`FuelLevel`).
        if scan == nil || has(.meter, "21C4") { realtime.append(rt(.meter, "21C4", moving: 0, standing: 2, standingPhase: 0)) }
        realtime += meterStudy
        // The meter's own fuel reading (21 29, what the dashboard's gauge shows): recorded only, every 5 s.
        if has(.meter, "2129") { realtime.append(rt(.meter, "2129", moving: 0, standing: 10, standingPhase: 0)) }
        var gear: PollItem?
        if includeGearBlock, let g = gearECU(scan) {
            // With the gear from 21 22: every 2 s, on the turbine speed's visit. Without it: once a second.
            let item = rt(g, "2185", moving: gear22 == nil ? PollItem.realtimeStride : PollItem.gearStride, phase: 1, standing: 0)
            gear = item
            realtime.append(item)
            if has(g, PollItem.turbineCommand) || (scan == nil && g == .trans) {
                realtime.append(rt(g, PollItem.turbineCommand, moving: 4, phase: 1, standing: 0))
            }
        }

        let dash = Catalog.fuelFocusDashPIDs.filter { engine.isEmpty || engine.contains($0) }
        if !dash.isEmpty { items.append(PollItem(.engine, mode01Command(dash), .s30)) }
        if has(.trans, "2182") { items.append(PollItem(.trans, "2182", .s30)) }
        items.append(PollItem(.engine, "ATRV", .s30, isVoltage: true))
        if has(.engine, "2128") { items.append(PollItem(.engine, "2128", .s30)) }
        // Outside temperature (this car's engine ECU has no PID 01 46; 21 51 bytes 12–13 have it), the distance
        // since this ignition-on (bytes 6–7) and a temperature that follows the ATF (byte 10).
        if has(.engine, "2151") { items.append(PollItem(.engine, "2151", .s30)) }
        if has(.meter, "2164") {
            var it = PollItem(.meter, "2164", .s60)
            it.dashboard = true         // read at once, not spread over the first minute
            items.append(it)
        }
        if research {
            if has(.engine, "2152") { items.append(PollItem(.engine, "2152", .s30)) }
        }
        // Misfires counted per cylinder: one cylinder (an injector, a coil) or all of them (fuel, air). The car
        // keeps the counts only until the next engine start, so what is not read before that is lost: the count
        // for all cylinders every 10 s (one read), the cylinders once a minute.
        for mid in mode06.sorted() where Catalog.misfireMIDs.contains(mid) {
            items.append(PollItem(.engine, "06" + Hex.h2(mid), mid == Catalog.misfireAllMID ? .s10 : .s60))
        }
        // With them, how long the engine has been running (one frame): when it was started tells one drive's
        // counts from the next one's. On its own, so the 30 s request above stays at two frames.
        if mode06.contains(Catalog.misfireAllMID), engine.contains(Catalog.runTimePID) {
            items.append(PollItem(.engine, mode01Command([Catalog.runTimePID]), .s30))
        }
        for c in ["03", "07", "0A"] { items.append(PollItem(.engine, c, .m10)) }
        if !(mode01[0x7E1] ?? []).subtracting(Mode01.bitmapPIDs).isEmpty {
            for c in ["03", "07", "0A"] { items.append(PollItem(.trans, c, .m10)) }
        }
        return Result(realtime: realtime, items: items,
                      source: (scan == nil ? "reference-car defaults" : "scan of this car") + ", " + Focus.daily.note,
                      gear: gear, gear22: gear22, focus: .daily, realtimePeriod: 0.5)
    }
}
