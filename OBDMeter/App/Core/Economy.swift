import Foundation

struct FuelEconomy: Codable {
    /// 4: the level counts down from 70 L at click-off (61 before) and refuels are found from the data.
    /// 5: the meter's fuel reading (21 29) became litres through a table of measured rows (one line before); a version 4 level is
    ///    carried over (`FuelLevel.rebaseFromVersion4`).
    /// 6: the level is corrected by the float / sender 7C0 21 C4 in P (the meter's 21 29 before); a version 4 or 5
    ///    level is kept, what it had learned from 21 29 goes (`FuelLevel.migrateToFloatC4`).
    /// 7: C4 corrected to 13.5 V, only with the engine running; the stop in progress is saved too. A version 6 level
    ///    is kept; where the car stood (a raw C4) goes (`FuelLevel.migrateToCorrectedC4`).
    static let formatVersion = 7
    static let defaultL100 = 12.0
    static let windowKm = 5000.0
    static let minKm = 1000.0
    /// A new trip begins when the car has sent nothing for this long (engine off).
    static let tripGap = 3600.0
    static let chunkLength = 25.0
    /// The short-term consumption is taken over this many km (missing km count at the average).
    static let rangeKm = 25.0
    /// The range uses the long-term average above this level and the short-term consumption below
    /// `rangeShortBelow`, sliding from one to the other in between (a third and a quarter of the tank).
    static let rangeLongAbove = Dash.tankLitres / 3
    static let rangeShortBelow = Dash.tankLitres / 4
    static let unseenMinKm = 2.0
    static let airFuelRatio = 14.7
    static let fuelDensity = 745.0          // g/L
    static let fuelCutLoad = 40.0           // % calculated load: status 4 below = fuel cut, above = enrichment
    static let mafFactor = 1.15
    static let plausible = 3.0...30.0
    static let receiptFactor = 1.07

    struct Chunk: Codable, Equatable {
        var km: Double
        var litres: Double
    }

    /// A refuel the float showed.
    struct Fill: Codable, Equatable {
        var at: Double              // seconds since 1970
        /// The float was at its top stop afterwards: taken as filled to click-off.
        var full: Bool
        var odometer: Double?
        var burned: Double          // `burned` at that moment
        var from: Double?           // the estimated tank level just before
        var to: Double              // and after
    }

    /// The time written into a `Fill` (replaced in tests).
    static var wallClock: () -> Double = { Date().timeIntervalSince1970 }

    enum Event: Equatable {
        case chunk(km: Double, litres: Double)
        case rejected(km: Double, litres: Double)
        /// The float showed a refuel: taken as full (float at its top stop) or to the level the float reads.
        case refuel(Fill)
        case unseenDriving(km: Double, litres: Double)
        /// A stop ended: its float observation.
        case stop(FuelLevel.Observation)
    }

    /// Closed chunks, oldest first, trimmed to the window.
    var chunks: [Chunk] = []
    /// The chunk being filled.
    var chunkKm = 0.0
    var chunkLitres = 0.0
    /// The last `rangeKm` in pieces of 1 km, oldest first, and the piece being filled.
    var recent: [Chunk] = []
    var pieceKm = 0.0
    var pieceLitres = 0.0
    /// Litres burned while the app was connected, all time.
    var burned = 0.0
    /// Refuels found, oldest first (the last 50).
    var fills: [Fill] = []
    var lastOdometer: Double?
    var session = 0
    var level = FuelLevel()

    private(set) var tripKm = 0.0
    private(set) var tripLitres = 0.0
    /// When the car was last heard during the trip (seconds since 1970).
    private(set) var tripSeen: Double?
    /// Driven since the car began to answer this time (not saved): tells driving the app did not see.
    private var sessionKm = 0.0
    private(set) var litresPerHour: Double?
    private var lastFlow: (lph: Double, at: Double)?
    private var lastSpeed: (kmh: Double, at: Double)?
    private var odometerSeen = false

    private enum CodingKeys: String, CodingKey {
        case version, chunks, chunkKm, chunkLitres, recent, pieceKm, pieceLitres, burned, fills, lastOdometer, session, level
        case tripKm, tripLitres, tripSeen
    }

    init() {}

    /// The versions this build reads (see `formatVersion`).
    static let readableVersions: Set<Int> = [4, 5, 6, formatVersion]

    /// Whether a saved file is one this build can take over. The store asks before decoding: a file of another
    /// version is set aside and reported, not silently replaced by an empty state.
    static func canRead(_ data: Data) -> Bool {
        struct Head: Decodable { var version: Int? }
        guard let v = (try? JSONDecoder().decode(Head.self, from: data))?.version else { return false }
        return readableVersions.contains(v)
    }

    /// Files from an older version (air-flow-based litres, or a level counted from 61 L) start over; versions 4
    /// and 5 differ only in what corrected the level (the meter's 21 29), so they are kept and their level carried over.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try? c.decode(Int.self, forKey: .version)
        guard let version, Self.readableVersions.contains(version) else { return }
        defer {
            if version == 4 { level.rebaseFromVersion4() }
            if version < 6 { level.migrateToFloatC4() }
            if version < 7 { level.migrateToCorrectedC4() }
        }
        chunks = try c.decodeIfPresent([Chunk].self, forKey: .chunks) ?? []
        chunkKm = try c.decodeIfPresent(Double.self, forKey: .chunkKm) ?? 0
        chunkLitres = try c.decodeIfPresent(Double.self, forKey: .chunkLitres) ?? 0
        recent = try c.decodeIfPresent([Chunk].self, forKey: .recent) ?? []
        pieceKm = try c.decodeIfPresent(Double.self, forKey: .pieceKm) ?? 0
        pieceLitres = try c.decodeIfPresent(Double.self, forKey: .pieceLitres) ?? 0
        burned = try c.decodeIfPresent(Double.self, forKey: .burned) ?? 0
        fills = try c.decodeIfPresent([Fill].self, forKey: .fills) ?? []
        lastOdometer = try c.decodeIfPresent(Double.self, forKey: .lastOdometer)
        session = try c.decodeIfPresent(Int.self, forKey: .session) ?? 0
        level = try c.decodeIfPresent(FuelLevel.self, forKey: .level) ?? FuelLevel()
        tripKm = try c.decodeIfPresent(Double.self, forKey: .tripKm) ?? 0
        tripLitres = try c.decodeIfPresent(Double.self, forKey: .tripLitres) ?? 0
        tripSeen = try c.decodeIfPresent(Double.self, forKey: .tripSeen)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.formatVersion, forKey: .version)
        try c.encode(chunks, forKey: .chunks)
        try c.encode(chunkKm, forKey: .chunkKm)
        try c.encode(chunkLitres, forKey: .chunkLitres)
        try c.encode(recent, forKey: .recent)
        try c.encode(pieceKm, forKey: .pieceKm)
        try c.encode(pieceLitres, forKey: .pieceLitres)
        try c.encode(burned, forKey: .burned)
        try c.encode(fills, forKey: .fills)
        try c.encodeIfPresent(lastOdometer, forKey: .lastOdometer)
        try c.encode(session, forKey: .session)
        try c.encode(level, forKey: .level)
        try c.encode(tripKm, forKey: .tripKm)
        try c.encode(tripLitres, forKey: .tripLitres)
        try c.encodeIfPresent(tripSeen, forKey: .tripSeen)
    }

    // MARK: results

    /// The distance the app has measured (at most the newest 5000 km) and its average, nil until 1000 km.
    var windowKm: Double { chunks.reduce(0) { $0 + $1.km } }
    var average: Double? {
        let km = windowKm
        guard km >= Self.minKm else { return nil }
        return chunks.reduce(0) { $0 + $1.litres } / km * 100
    }
    /// The long-term consumption: what the range above a third of the tank and unseen driving use.
    var litresPer100: Double { average ?? Self.defaultL100 }
    /// This trip, from 1 km on.
    var tripL100: Double? { tripKm >= 1 ? tripLitres / tripKm * 100 : nil }
    /// Short-term consumption: the last 25 km; km not driven yet count at the average (12 without one).
    var recentL100: Double {
        let km = recent.reduce(pieceKm) { $0 + $1.km }
        let l = recent.reduce(pieceLitres) { $0 + $1.litres }
        let v = km >= Self.rangeKm ? l / km * 100 : (l + litresPer100 / 100 * (Self.rangeKm - km)) / Self.rangeKm * 100
        return min(Self.plausible.upperBound, max(Self.plausible.lowerBound, v))
    }
    static func shortShare(litres: Double) -> Double {
        min(1, max(0, (rangeLongAbove - litres) / (rangeLongAbove - rangeShortBelow)))
    }
    func rangeL100(litres: Double?) -> Double {
        let w = litres.map(Self.shortShare) ?? 0
        return (1 - w) * litresPer100 + w * recentL100
    }

    // MARK: inputs

    /// Fuel flow from the air flow, for one 01 10 / 01 03 reading (the app's first algorithm; now a fallback
    /// and a second opinion in the recording).
    static func litresPerHour(maf: Double, status: Int?, load: Double?) -> Double {
        let base = max(0, maf) / airFuelRatio / fuelDensity * 3600
        switch status {
        case 4?: return (load ?? 0) < fuelCutLoad ? 0 : base * 1.12
        case 1?: return base * 1.05
        default: return base
        }
    }

    /// Fuel flow from the injection volume (7E0 21 3C: mL per 10 injections of one cylinder) and rpm.
    /// Nothing during deceleration fuel cut: the register keeps its last value there.
    static func litresPerHour(injected ml10: Double, rpm: Double, status: Int?, load: Double?) -> Double {
        if status == 4, (load ?? 0) < fuelCutLoad { return 0 }
        return max(0, ml10) * max(0, rpm) * 0.018
    }

    /// The car answers again after being silent (engine off) or the app reconnected.
    @discardableResult
    mutating func sessionStarted(at t: Double = 0) -> [Event] {
        session += 1
        let now = Self.wallClock()
        if tripSeen.map({ now - $0 > Self.tripGap || now < $0 }) ?? true {
            tripKm = 0
            tripLitres = 0
        }
        tripSeen = now
        sessionKm = 0
        litresPerHour = nil
        lastFlow = nil
        lastSpeed = nil
        odometerSeen = false
        return levelEvents(level.sessionStarted(at: t), final: true)
    }

    @discardableResult
    mutating func speed(_ kmh: Double, at t: Double) -> [Event] {
        var events: [Event] = []
        level.speed(kmh)
        defer { lastSpeed = (kmh, t) }
        guard let p = lastSpeed else { return events }
        let dt = t - p.at
        guard dt > 0 && dt <= 2.5 else { return events }
        let km = (p.kmh + kmh) / 2 * dt / 3600
        tripKm += km
        sessionKm += km
        tripSeen = Self.wallClock()
        chunkKm += km
        pieceKm += km
        if pieceKm >= 1 {
            recent.append(Chunk(km: pieceKm, litres: pieceLitres))
            pieceKm = 0
            pieceLitres = 0
            while recent.count > 1, recent.reduce(0, { $0 + $1.km }) - recent[0].km >= Self.rangeKm { recent.removeFirst() }
        }
        if chunkKm >= Self.chunkLength { events += closeChunk() }
        return events
    }

    /// One fuel-flow sample (L/h); litres between two samples up to 6 s apart are added (read every second
    /// while driving, every 2 s while standing, sometimes later when the adapter is busy).
    mutating func flow(_ lph: Double, at t: Double) {
        defer { lastFlow = (lph, t) }
        litresPerHour = lph
        guard let p = lastFlow else { return }
        let dt = t - p.at
        guard dt > 0 && dt <= 6 else { return }
        let l = (p.lph + lph) / 2 * dt / 3600
        burned += l
        tripLitres += l
        tripSeen = Self.wallClock()
        chunkLitres += l
        pieceLitres += l
        level.burn(l * Self.receiptFactor)
    }

    /// P mode began or ended (`loose`: the car does not tell its gear, speed 0 is taken instead).
    @discardableResult
    mutating func parked(_ p: Bool, loose: Bool = false, at t: Double) -> [Event] {
        levelEvents(level.parkMode(p, loose: loose, at: t), final: true)
    }

    /// A reading of the float / sender (7C0 21 C4, raw). Only taken with the engine running (`rpm`).
    @discardableResult
    mutating func sender(c4 raw: Int, at t: Double) -> [Event] {
        levelEvents(level.sender(c4: raw, at: t), final: false)
    }

    /// An engine speed reading (whether the engine runs decides which float readings count).
    mutating func rpm(_ v: Double, at t: Double) {
        level.rpm(v, at: t)
    }

    /// The adapter's voltage (ATRV): the float readings are corrected with it.
    mutating func voltage(_ v: Double, at t: Double) {
        level.voltage(v, at: t)
    }

    /// The body's tilt while the car stands still (ABS 7B0 21 05, or 21 47 where that is missing).
    mutating func tilt(lat: Double, lon: Double, fine: Bool, at t: Double) {
        level.tilt(lat: lat, lon: lon, fine: fine, at: t)
    }

    private mutating func levelEvents(_ o: FuelLevel.Observation?, final: Bool) -> [Event] {
        guard let o = o else { return [] }
        var events: [Event] = final ? [.stop(o)] : []
        if o.isRefuel, let to = o.after {
            let f = Fill(at: Self.wallClock(), full: o.kind == .refuelFull, odometer: lastOdometer, burned: burned,
                         from: o.before, to: to)
            fills.append(f)
            if fills.count > 50 { fills.removeFirst(fills.count - 50) }
            events.append(.refuel(f))
        }
        return events
    }

    /// Odometer reading (7E0 21 28). The first one of a drive shows driving the app did not see.
    @discardableResult
    mutating func odometer(_ km: Double) -> [Event] {
        defer { lastOdometer = km }
        guard !odometerSeen else { return [] }
        odometerSeen = true
        guard let last = lastOdometer, km >= last else { return [] }
        let unseen = km - last - sessionKm
        guard unseen >= Self.unseenMinKm else { return [] }
        let litres = unseen * litresPer100 / 100
        level.unseen(litres * Self.receiptFactor)
        return [.unseenDriving(km: unseen, litres: litres)]
    }

    /// Ends the chunk being filled; it is kept if its consumption is plausible.
    private mutating func closeChunk() -> [Event] {
        let km = chunkKm
        let used = chunkLitres
        chunkKm = 0
        chunkLitres = 0
        guard Self.plausible.contains(used / km * 100) else { return [.rejected(km: km, litres: used)] }
        chunks.append(Chunk(km: km, litres: used))
        while chunks.count > 1, windowKm - chunks[0].km >= Self.windowKm { chunks.removeFirst() }
        return [.chunk(km: km, litres: used)]
    }
}

enum BatteryLevel: String, Codable {
    case ok, warn, low

    static func classify(volts v: Double, engineRunning: Bool) -> BatteryLevel {
        if engineRunning {
            if v < 12.8 || v > 15.2 { return .low }
            if v < 13.0 || v > 14.8 { return .warn }
            return .ok
        }
        if v < 12.0 { return .low }
        if v < 12.4 { return .warn }
        return .ok
    }

    var rank: Int { self == .ok ? 0 : self == .warn ? 1 : 2 }
    var alert: AlertLevel { self == .ok ? .none : self == .warn ? .warn : .alarm }
}

/// A value outside what is normal. On the main screen it takes the warning colour and blinks a few times:
/// every 5 minutes at `warn`, every minute at `alarm`.
enum AlertLevel: Equatable {
    case none, warn, alarm

    /// Seconds from one burst of blinks to the next.
    var blinkPeriod: Double? {
        switch self {
        case .none: return nil
        case .warn: return 300
        case .alarm: return 60
        }
    }
}

/// A worse level is shown only after two readings in a row agree (one dip while cranking is ignored);
/// a better level is shown at once.
struct BatteryMonitor {
    private(set) var level: BatteryLevel?
    private var pending: BatteryLevel?

    mutating func update(volts: Double, engineRunning: Bool) -> BatteryLevel {
        let now = BatteryLevel.classify(volts: volts, engineRunning: engineRunning)
        guard let cur = level else {
            level = now
            return now
        }
        if now.rank <= cur.rank {
            level = now
            pending = nil
        } else if pending == now {
            level = now
            pending = nil
        } else {
            pending = now
        }
        return level ?? now
    }
}

extension Dash {
    /// Every value on the main screen dims when it has not been updated for this long (some are read every 30 s).
    static let staleAfter = 90.0
    static let tankLitres = 70.0
    static let litresPerFuelBlock = 5.0

    /// Range from the fuel left at the given consumption.
    static func rangeKm(litres: Double, l100: Double) -> Double { max(0, litres) / max(1, l100) * 100 }

    static let reserveLitres = 8.0
    /// The level at which the low-fuel lamp comes on. Not known for this car yet: 10 L until it is seen.
    static let lampLitres = 10.0

    /// The level split into what is above the reserve and the reserve (what is left of it).
    static func fuelParts(litres: Double) -> (usable: Double, reserve: Double) {
        (max(0, litres - reserveLitres), min(max(0, litres), reserveLitres))
    }

    /// The range of both parts, each rounded to 10 km.
    static func rangeParts(litres: Double, l100: Double) -> (usable: Int, reserve: Int) {
        let p = fuelParts(litres: litres)
        func round10(_ km: Double) -> Int { Int((km / 10).rounded()) * 10 }
        return (round10(rangeKm(litres: p.usable, l100: l100)), round10(rangeKm(litres: p.reserve, l100: l100)))
    }

    /// Fuel: orange from the lamp level down, red once only the reserve is left.
    static func fuelAlert(litres: Double) -> AlertLevel {
        litres <= reserveLitres ? .alarm : litres <= lampLitres ? .warn : .none
    }

    static let coolantWarn = 106.0
    static let coolantAlarm = 112.0
    static let atfWarn = 105.0
    static let atfAlarm = 115.0
    static func tempAlert(_ v: Double, warn: Double, alarm: Double) -> AlertLevel {
        v >= alarm ? .alarm : v >= warn ? .warn : .none
    }

    /// One burst of blinks: this many, each `blinkHalf` seconds dimmed and `blinkHalf` seconds lit.
    static let blinkCount = 3
    static let blinkHalf = 0.4
    /// Whether a blinking value is drawn dimmed, `elapsed` seconds after it left the normal range (or changed
    /// level): a burst at once, then one at the start of every period.
    static func blinkDimmed(elapsed: Double, period: Double) -> Bool {
        guard elapsed >= 0, period > 0 else { return false }
        // (The screen asks at multiples of `blinkHalf`; a hair is added so that rounding cannot put such a
        // moment into the half before it.)
        let t = (elapsed + 1e-4).truncatingRemainder(dividingBy: period)
        guard t < Double(blinkCount) * 2 * blinkHalf else { return false }
        return Int(t / blinkHalf) % 2 == 0
    }

    /// The number of blocks in the fuel bar: 70 L ÷ 5 L = 14.
    static let fuelBlockCount = Int((tankLitres / litresPerFuelBlock).rounded(.up))

    /// How full block `index` is drawn (0…1): block 0 is the first 5 L, block 13 the last. A full tank
    /// (70 L) fills every block.
    static func fuelBlockFill(litres: Double, index: Int) -> Double {
        let from = Double(index) * litresPerFuelBlock
        let holds = min(litresPerFuelBlock, tankLitres - from)
        guard holds > 0 else { return 0 }
        return min(1, max(0, (litres - from) / holds))
    }
}
