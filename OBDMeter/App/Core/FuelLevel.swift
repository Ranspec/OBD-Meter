import Foundation

struct FuelLevel: Codable {
    // MARK: calibration

    /// Litres shown after a fill to the pump's click-off (the tank's nominal capacity).
    static let clickOffLitres = 70.0
    /// Every reading is brought to this voltage (in proportion) before anything else is done with it.
    static let refVolts = 13.5
    /// Readings whose voltage is outside this range are not used.
    static let voltsOK = 12.5...15.0
    /// A reading takes the adapter voltage read closest to it, at most this many seconds before or after.
    static let voltPairing = 3.0
    /// The engine runs: an rpm reading at least this high, at most `runFresh` s old, and running for `runFor` s.
    static let runRPM = 400.0
    static let runFresh = 1.5
    static let runFor = 3.0
    /// Corrected readings up to this are "at the top stop". With the engine running the raw value was 12–13 at
    /// 13.0–14.2 V (11.4–12.5 corrected, 63 readings); 14 also takes a 13 at 12.5 V.
    static let pinnedMax = 14.0
    static let freeFrom = 22.5
    /// The level-ground (corrected) value at which the float comes off its top stop: the first row of the table,
    /// and what the top stop means on a slope (`floor`).
    static let offStop = 24.0
    /// Level-ground C4 (corrected to 13.5 V) → litres below the pump's click-off (fuel burned × 1.07), lowest C4
    /// first. Between two rows the litres are shared out evenly; beyond the ends the nearest pair of rows is continued.
    /// From the 19 stops in P with the engine running and the float off its stop (2.5–20.5 L below click-off),
    /// the fit: C4 = 20.83 + 3.705 · L + 5.968 per step of 21 05 sideways + 1.576 per
    /// step fore-aft (one step 0.0146 g ≈ 0.84°). Left out of the fit, each stop is foretold within 0.84 L (rms;
    /// worst 1.7 L; 0.96 L without the voltage correction). The row at 24 is the line continued (the float comes
    /// off its stop there on level ground); the data reach from 29.1 to 97.1.
    static let table: [(c4: Double, below: Double)] = [
        (24, 0.86), (32, 3.02), (40, 5.18), (48, 7.33), (56, 9.49), (64, 11.65), (72, 13.81), (80, 15.97),
        (88, 18.13), (97, 20.56),
    ]
    /// C4 per g of tilt, sideways and fore-aft (5.968 and 1.576 per step of 21 05; 7.1 and 1.9 per degree).
    static let tiltLat = 407.7
    static let tiltLon = 107.7
    /// Level-ground C4 values the float is trusted in (the table's rows).
    static let trusted = 24.0...97.0
    /// Tilt seen in those 19 stops, one step of 21 05 added on each side: −6…+3 steps sideways, −4…+5 fore-aft.
    /// A stop leaning further is only recorded.
    static let latRange = -0.088...0.044
    static let lonRange = -0.059...0.073
    /// Readings in the first seconds of P mode are not used: those 3–7 s after P was engaged were up to 16 off,
    /// all from 7 s on within 1 of what the stop settled at. Nor are those
    /// of the last seconds before it ends.
    static let settle = 10.0
    static let tail = 2.0
    static let minReadings = 5
    /// The tilt is the mean of the first ABS readings after settling (it does not change while standing): those
    /// of 21 05 (steps of 0.0146 g), and only when there are none those of 21 47 (0.02 g).
    static let tiltReadings = 5
    /// Variance of one stop's observation, L²: 1.2 L. Left out of the fit 0.84 L now (1.03 L before the voltage
    /// correction and with one stop of the engine stopped); kept at 1.2 L while the correction is this new.
    static let obsVariance = 1.44
    /// The same where the car does not tell its gear and stops in D count too (they were up to 35 C4 off).
    static let looseVariance = 4.0
    /// Variance added per litre burned, L² (a scale error of the burned fuel: about 1 L after 40 L).
    static let driftPerLitre = 0.025
    /// Driving the app did not see is known only roughly: this share of its litres as standard deviation.
    static let unseenShare = 0.25
    /// One stop more than this many litres above the estimate is a refuel at once (fills are 30 L and more;
    /// the tilt correction is never that far off).
    static let refuelAtOnce = 10.0
    /// Otherwise the estimate follows the float only when this many stops in a row are off the same way,
    /// within this many litres of each other.
    static let agreeStops = 3
    static let agreeSpread = 3.0
    /// Standing in the same place as before the car went silent or left P: same tilt (a reading may flicker by one
    /// step of 21 05), float within this many steps of C4 (corrected to 13.5 V).
    static let sameSpotC4 = 2.0
    static let sameSpotG = 0.016
    /// A state saved before the float took over (version 5 and older, from the meter's 21 29) gets at least this
    /// variance, L², so the first stops in P move it without being taken for outliers.
    static let migratedVariance = 4.0

    /// The two neighbouring rows of `table` that a value lies between (the outermost pair beyond the ends).
    private static func rows(where above: ((c4: Double, below: Double)) -> Bool) -> (lo: (c4: Double, below: Double), hi: (c4: Double, below: Double)) {
        var i = 1
        while i < table.count - 1 && above(table[i]) { i += 1 }
        return (table[i - 1], table[i])
    }

    /// A raw C4 reading brought to `refVolts`.
    static func corrected(raw: Int, volts: Double) -> Double { Double(raw) * refVolts / volts }

    /// Litres in the tank for a level-ground C4.
    static func litres(c4 level: Double) -> Double {
        let r = rows { level > $0.c4 }
        return clickOffLitres - (r.lo.below + (level - r.lo.c4) * (r.hi.below - r.lo.below) / (r.hi.c4 - r.lo.c4))
    }

    /// The other way round: the level-ground C4 for litres in the tank.
    static func c4(litres: Double) -> Double {
        let below = clickOffLitres - litres
        let r = rows { below > $0.below }
        return r.lo.c4 + (below - r.lo.below) * (r.hi.c4 - r.lo.c4) / (r.hi.below - r.lo.below)
    }

    /// C4 steps per litre burned around a level-ground value (for the fuel idled away during a stop).
    static func c4PerLitre(at level: Double) -> Double {
        let r = rows { level > $0.c4 }
        return (r.hi.c4 - r.lo.c4) / (r.hi.below - r.lo.below)
    }

    /// A C4 reading brought to level ground (lat / lon in g).
    static func level(c4: Double, lat: Double, lon: Double) -> Double { c4 - tiltLat * lat - tiltLon * lon }

    /// What the float shows on a slope for a level-ground value (the emulator and the tests).
    static func reading(level: Double, lat: Double, lon: Double) -> Double { level + tiltLat * lat + tiltLon * lon }

    /// The least the tank holds when the float is at its top stop on this slope: it comes off the stop at C4 24.
    static func floor(lat: Double, lon: Double) -> Double {
        min(clickOffLitres, litres(c4: level(c4: offStop, lat: lat, lon: lon)))
    }

    /// Litres at which the float comes off its top stop on level ground.
    static let pinLitres = litres(c4: offStop)

    // MARK: state

    /// Variance when the float at its top stop is taken as "full": the level is somewhere between what the stop
    /// means on this slope (`floor`) and click-off, L².
    static func fullVariance(floor: Double) -> Double {
        let span = clickOffLitres - floor
        return span * span / 3
    }

    /// One stop's float observation and what it did to the estimate (written into the recording).
    struct Observation: Equatable {
        enum Kind: String {
            /// The first level (nothing was known before), from a float reading.
            case first
            /// The first level, with the float at its top stop: taken as full.
            case assumedFull
            /// Normal: the estimate moved towards the float.
            case updated
            /// Same place and same float as before the car went silent: nothing new, not counted twice.
            case same
            /// Far from the estimate: ignored unless the next stops agree.
            case outlier
            /// Three stops in a row far below the estimate: the estimate was moved there.
            case reset
            /// Outside the trusted float range, or leaning too far: only recorded.
            case outOfRange
            /// The float is at its top stop and the estimate already is that high.
            case pinned
            /// The float is at its top stop and the estimate was below what that means: held up to it.
            case held
            /// More than 10 L above the estimate, float at its top stop: refuelled, taken as full.
            case refuelFull
            /// More than 10 L above the estimate, float readable: refuelled to that level.
            case refuelPartial
            /// Three stops in a row above the estimate and agreeing: refuelled to that level.
            case refuelAgreed
        }
        var kind: Kind
        var readings: Int
        /// Mean raw C4 reading of the readings used (corrected neither for the voltage nor for the tilt).
        var c4: Double
        /// Their mean voltage, and the mean of the readings corrected to 13.5 V (not for the tilt).
        var volts: Double = FuelLevel.refVolts
        var corrected: Double = 0
        var lat: Double
        var lon: Double
        /// Litres the float says (a lower bound when it is at its top stop); nil when mixed readings.
        var observed: Double?
        /// The estimate when the stop began, before and after this observation.
        var before: Double?
        var after: Double?
        /// Set on the first float observation after a fill: the float came off its top stop between this many
        /// litres used since the fill (the last stop it was still there; nil if none) and this many (now).
        var topFrom: Double?
        var topTo: Double?
        /// The stop was still open when the app was stopped; it is ended (and written) on the next start.
        var restored = false

        var isRefuel: Bool { kind == .refuelFull || kind == .refuelPartial || kind == .refuelAgreed }
    }

    struct Parked: Codable, Equatable {
        /// Mean C4 corrected to 13.5 V (raw until version 6 of the saved state).
        var c4: Double
        var lat: Double
        var lon: Double
    }

    private(set) var litres: Double?
    private(set) var variance = 0.0
    /// The whole litres on the main screen (changes with a little hysteresis, so it does not flicker).
    private(set) var shown: Int?
    /// The last observation at the place the car is standing (cleared when it drives off).
    private(set) var parked: Parked?
    /// Top phase after a refuel the app saw: litres used since the level was set to full, and that figure at
    /// the last stop with the float still at its top stop. Both nil once the float has given a level (and when
    /// the tank was only taken for full, without a level before).
    private(set) var sinceFull: Double?
    private(set) var pinnedAt: Double?
    /// How far off the last ignored observations were (litres).
    private var outliers: [Double] = []

    private enum CodingKeys: String, CodingKey { case litres, variance, shown, parked, sinceFull, pinnedAt, outliers, stop }

    init() {}

    /// A saved `parked` of version 5 and older held the meter's 21 29 units under another name: it is dropped
    /// (`migrateToFloatC4`), not allowed to make the whole file unreadable.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        litres = try c.decodeIfPresent(Double.self, forKey: .litres)
        variance = try c.decodeIfPresent(Double.self, forKey: .variance) ?? 0
        shown = try c.decodeIfPresent(Int.self, forKey: .shown)
        parked = try? c.decodeIfPresent(Parked.self, forKey: .parked)
        sinceFull = try c.decodeIfPresent(Double.self, forKey: .sinceFull)
        pinnedAt = try c.decodeIfPresent(Double.self, forKey: .pinnedAt)
        outliers = (try? c.decodeIfPresent([Double].self, forKey: .outliers)) ?? []
        // The stop that was open when the app was stopped: ended, and its observation written, when the car
        // answers next (`sessionStarted`). A stop that cannot be read is dropped, not the whole state.
        stop = (try? c.decodeIfPresent(Stop.self, forKey: .stop)) ?? nil
        stop?.restored = true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(litres, forKey: .litres)
        try c.encode(variance, forKey: .variance)
        try c.encodeIfPresent(shown, forKey: .shown)
        try c.encodeIfPresent(parked, forKey: .parked)
        try c.encodeIfPresent(sinceFull, forKey: .sinceFull)
        try c.encodeIfPresent(pinnedAt, forKey: .pinnedAt)
        try c.encode(outliers, forKey: .outliers)
        try c.encodeIfPresent(stop, forKey: .stop)
    }

    // The stop in progress. Saved with the rest (since version 7), so that a stop is not lost when the app is
    // stopped in the middle of it. Times are the link's clock (seconds since the phone started): only compared
    // with each other.
    private struct SenderReading: Codable { var t: Double; var raw: Int; var burned: Double }
    private struct TiltReading: Codable { var t: Double; var lat: Double; var lon: Double; var fine: Bool }
    private struct VoltReading: Codable { var t: Double; var v: Double }
    private struct Stop: Codable {
        var began: Double
        /// The car was standing before (session start): no settling time.
        var settled: Bool
        /// The car does not tell its gear: stops in D count too, with `looseVariance`.
        var loose = false
        var baseLitres: Double?
        var baseVariance: Double
        var baseSinceFull: Double?
        var basePinnedAt: Double?
        var parkedBefore: Parked?
        /// Litres burned since the stop began (idling).
        var burned = 0.0
        var readings: [SenderReading] = []
        var tilts: [TiltReading] = []
        var volts: [VoltReading] = []
        var refuelReported = false
        /// This stop has read enough: 10 s in P and an observation from the readings (`readEnough`).
        var enough: Bool?
        /// Read back from the saved state (not saved itself).
        var restored: Bool?

        private enum CodingKeys: String, CodingKey {
            case began, settled, loose, baseLitres, baseVariance, baseSinceFull, basePinnedAt, parkedBefore, burned
            case readings, tilts, volts, refuelReported, enough
        }
    }
    private var stop: Stop?
    /// The engine running (`rpm`): the last rpm reading and since when it has been running. Not saved.
    private var lastRPM: (v: Double, t: Double)?
    private var runSince: Double?

    private struct Outcome {
        var obs: Observation
        var litres: Double?
        var variance: Double
        var sinceFull: Double?
        var pinnedAt: Double?
        var parked: Parked
        /// Observed − estimate, litres (for outliers).
        var off: Double?
    }

    /// What the main screen shows: whole litres.
    var display: Double? { shown.map(Double.init) }

    /// A state saved by version 4, which turned the meter's 21 29 units into litres along one line (62 units =
    /// 63 L, 1.43 units per litre). A level that came from that reading is moved to what the same position
    /// meant in version 5's table (`legacyPanelTable`); a level still being counted down from a fill (above that
    /// line's top, or in the top phase) stays as it is.
    mutating func rebaseFromVersion4() {
        guard sinceFull == nil, let x = litres, x <= 63 else { return }
        let units = 62 - (63 - x) * 1.43
        litres = min(Self.clickOffLitres, max(0, Self.legacyLitres(units: units)))
        outliers = []
        refreshShown(jump: true)
    }

    /// Version 5's table of the meter's 21 29 (units → litres): only to carry a version 4 state over.
    private static let legacyPanelTable: [(units: Double, litres: Double)] = [(62.0, 67.7), (61.0, 66.8), (53.8, 60.0), (38.0, 45.9), (29.6, 40.0)]
    static func legacyLitres(units: Double) -> Double {
        let t = legacyPanelTable
        var i = 1
        while i < t.count - 1 && units < t[i].units { i += 1 }
        let hi = t[i - 1], lo = t[i]
        return lo.litres + (units - lo.units) * (hi.litres - lo.litres) / (hi.units - lo.units)
    }

    /// A state saved by version 6, before the voltage correction: where the car stood was kept as a raw C4, and is
    /// dropped (the next stop is compared with corrected values). The level and its error stay.
    mutating func migrateToCorrectedC4() {
        parked = nil
    }

    /// A state saved before the float (C4) took over (version 5 and older): the level stays, but what was
    /// learned from the meter's 21 29 at the last stops goes (the place it stood at, the ignored observations),
    /// and the level is taken as known only to about 2 L, so the first stops in P can move it.
    mutating func migrateToFloatC4() {
        parked = nil
        outliers = []
        if litres != nil { variance = max(variance, Self.migratedVariance) }
    }

    var standing: Bool { stop != nil }

    /// The stop in P has read enough: 10 s in P and enough readings (with the engine running, a voltage and the
    /// tilt) for an observation — at the top stop too. Stays so until the stop ends.
    var readEnough: Bool { stop?.enough == true }

    // MARK: inputs

    mutating func burn(_ l: Double) {
        guard l > 0 else { return }
        stop?.burned += l
        if let x = litres { litres = max(0, x - l) }
        if let b = sinceFull { sinceFull = b + l }
        variance += Self.driftPerLitre * l
        refreshShown()
    }

    /// Driving the app did not see (from the odometer), at the average consumption.
    mutating func unseen(_ l: Double) {
        guard l > 0 else { return }
        let extra = (Self.unseenShare * l) * (Self.unseenShare * l) + Self.driftPerLitre * l
        if let x = litres { litres = max(0, x - l) }
        if let b = sinceFull { sinceFull = b + l }
        variance += extra
        if stop != nil {
            if let x = stop!.baseLitres { stop!.baseLitres = max(0, x - l) }
            if let b = stop!.baseSinceFull { stop!.baseSinceFull = b + l }
            stop!.baseVariance += extra
        }
        refreshShown(jump: true)
    }

    /// A speed reading: once the car moves, the place it stood at is forgotten.
    mutating func speed(_ kmh: Double) {
        if kmh > 0 && stop == nil { parked = nil }
    }

    /// P mode began or ended (`loose`: the gear is unknown and speed 0 is taken instead). Returns the stop's
    /// observation when it ends.
    mutating func parkMode(_ p: Bool, loose: Bool = false, at t: Double) -> Observation? {
        if p {
            if stop == nil { begin(at: t, settled: false) }
            stop!.loose = loose
            return nil
        }
        guard stop != nil else { return nil }
        return close(until: t - Self.tail)
    }

    /// The car answers again after being silent (or the app started). The stop that was open when it went
    /// silent ends here; a new one begins, with the car already at rest (the next gear reading ends it if the
    /// car is not in P).
    mutating func sessionStarted(at t: Double) -> Observation? {
        let o = stop != nil ? close(until: .infinity) : nil
        begin(at: t, settled: true)
        return o
    }

    /// An engine speed reading: whether the engine runs (`running`).
    mutating func rpm(_ v: Double, at t: Double) {
        if v >= Self.runRPM {
            if let l = lastRPM, l.v >= Self.runRPM, t - l.t <= Self.runFor, runSince != nil {
                // still running
            } else {
                runSince = t
            }
        } else {
            runSince = nil
        }
        lastRPM = (v, t)
    }

    /// The engine runs, and has for `runFor` seconds.
    func running(at t: Double) -> Bool {
        guard let l = lastRPM, t - l.t <= Self.runFresh, l.v >= Self.runRPM, let s = runSince else { return false }
        return t - s >= Self.runFor - 1e-9
    }

    /// A reading of the float / sender (7C0 21 C4, raw). Only taken with the engine running. Returns an observation
    /// only the first time it shows a refuel.
    mutating func sender(c4 raw: Int, at t: Double) -> Observation? {
        guard stop != nil, running(at: t) else { return nil }
        stop!.readings.append(SenderReading(t: t, raw: raw, burned: stop!.burned))
        if stop!.readings.count > 1200 { stop!.readings.removeFirst(200) }
        return update(at: t)
    }

    /// The adapter's voltage (ATRV) while standing: the readings within 3 s of it are corrected with it.
    mutating func voltage(_ v: Double, at t: Double) {
        guard stop != nil else { return }
        if let l = stop!.volts.last, t - l.t < 0.5, l.v == v { return }       // read ten times a second with the engine stopped
        stop!.volts.append(VoltReading(t: t, v: v))
        if stop!.volts.count > 1200 { stop!.volts.removeFirst(200) }
        _ = update(at: t)
    }

    /// The body's tilt while standing, lateral and fore-aft g: `fine` from ABS 7B0 21 05, else from 21 47.
    mutating func tilt(lat: Double, lon: Double, fine: Bool, at t: Double) {
        guard stop != nil else { return }
        stop!.tilts.append(TiltReading(t: t, lat: lat, lon: lon, fine: fine))
        if stop!.tilts.count > 400 { stop!.tilts.removeFirst(100) }
        _ = update(at: t)
    }

    /// The stop's observation so far, applied; whether it has read enough; a refuel reported once.
    private mutating func update(at t: Double) -> Observation? {
        let r = evaluate(until: .infinity)
        apply(r)
        guard stop != nil else { return nil }
        if r != nil, t - stop!.began >= Self.settle { stop!.enough = true }
        if let o = r?.obs, o.isRefuel, !stop!.refuelReported {
            stop!.refuelReported = true
            return o
        }
        return nil
    }

    // MARK: the stop

    private mutating func begin(at t: Double, settled: Bool) {
        stop = Stop(began: t, settled: settled, baseLitres: litres, baseVariance: variance, baseSinceFull: sinceFull,
                    basePinnedAt: pinnedAt, parkedBefore: parked)
        // Whether the engine runs is not carried over from before the car went silent.
        if settled { runSince = nil; lastRPM = nil }
    }

    /// Ends the stop: the final observation, and the bookkeeping of observations that were ignored.
    private mutating func close(until hi: Double) -> Observation? {
        var r = evaluate(until: hi)
        // A refuel already reported (and kept in the fill log) is not taken back because leaving out the last
        // seconds leaves too few readings: then all of them count.
        if r == nil, stop?.refuelReported == true { r = evaluate(until: .infinity) }
        if var o = r {
            switch o.obs.kind {
            case .outlier:
                outliers.append(o.off ?? 0)
                let last = outliers.suffix(Self.agreeStops)
                if last.count == Self.agreeStops, let lo = last.min(), let hi = last.max(), hi - lo < Self.agreeSpread,
                   let x = o.litres {
                    // Several stops in a row say the same: above the estimate it is a refuel, below it a correction.
                    let mean = last.reduce(0, +) / Double(last.count)
                    o.litres = max(0, x + mean)
                    o.variance = Self.obsVariance / Double(last.count)
                    o.obs.kind = mean > 0 ? .refuelAgreed : .reset
                    o.obs.after = o.litres
                    Self.leaveTop(&o, base: stop)
                    outliers = []
                    r = o
                }
            case .first, .assumedFull, .updated, .held, .refuelFull, .refuelPartial, .refuelAgreed, .reset:
                outliers = []
            case .same, .outOfRange, .pinned:
                break
            }
        }
        let reported = stop?.refuelReported ?? false
        let restored = stop?.restored == true
        let moved = r?.obs.kind == .reset || r?.obs.kind == .refuelAgreed
        apply(r, jump: moved)
        stop = nil
        guard var o = r?.obs else { return nil }
        o.restored = restored
        // A refuel already reported while the car was standing is not reported again.
        if reported && o.isRefuel { o.kind = .updated }
        return o
    }

    /// The float has given a level: the top phase is over. The observation carries how much was used since the fill.
    private static func leaveTop(_ out: inout Outcome, base: Stop?) {
        if let used = base?.baseSinceFull {
            out.obs.topFrom = base?.basePinnedAt
            out.obs.topTo = used
        }
        out.sinceFull = nil
        out.pinnedAt = nil
    }

    /// The voltage read closest to `t`, within `voltPairing` seconds (`volts` is in time order).
    private static func volts(at t: Double, in vs: [VoltReading]) -> Double? {
        var lo = 0, hi = vs.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if vs[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        var best: VoltReading?
        for j in [lo - 1, lo] where j >= 0 && j < vs.count && abs(vs[j].t - t) <= voltPairing {
            if best == nil || abs(vs[j].t - t) < abs(best!.t - t) { best = vs[j] }
        }
        return best?.v
    }

    /// The observation from the readings so far and what it makes of the estimate the stop began with.
    private func evaluate(until hi: Double) -> Outcome? {
        guard let s = stop else { return nil }
        let lo = s.settled ? -Double.infinity : s.began + Self.settle
        struct Used { var raw: Int; var v: Double; var c: Double; var burned: Double }
        let f: [Used] = s.readings.compactMap { r in
            guard r.t >= lo && r.t <= hi, let v = Self.volts(at: r.t, in: s.volts), Self.voltsOK.contains(v) else { return nil }
            let c = Self.corrected(raw: r.raw, volts: v)
            guard c <= Self.pinnedMax || c >= Self.freeFrom else { return nil }
            return Used(raw: r.raw, v: v, c: c, burned: r.burned)
        }
        let tilts = s.tilts.filter { $0.t >= lo && $0.t <= hi }
        let anyFine = tilts.contains { $0.fine }
        let a = tilts.filter { $0.fine == anyFine }.prefix(Self.tiltReadings)
        guard f.count >= Self.minReadings, !a.isEmpty else { return nil }
        let lat = a.reduce(0) { $0 + $1.lat } / Double(a.count)
        let lon = a.reduce(0) { $0 + $1.lon } / Double(a.count)
        let n = Double(f.count)
        let rawMean = f.reduce(0.0) { $0 + Double($1.raw) } / n
        let mean = f.reduce(0.0) { $0 + $1.c } / n
        let pinnedShare = Double(f.filter { $0.c <= Self.pinnedMax }.count) / n
        let obsVariance = s.loose ? Self.looseVariance : Self.obsVariance
        var obs = Observation(kind: .outOfRange, readings: f.count, c4: rawMean, lat: lat, lon: lon,
                              observed: nil, before: s.baseLitres, after: s.baseLitres)
        obs.volts = f.reduce(0.0) { $0 + $1.v } / n
        obs.corrected = mean
        var out = Outcome(obs: obs, litres: s.baseLitres, variance: s.baseVariance, sinceFull: s.baseSinceFull,
                          pinnedAt: s.basePinnedAt, parked: Parked(c4: mean, lat: lat, lon: lon), off: nil)
        /// `seen`: the app saw the level before, so this is a fill it can count the litres from.
        func full(_ floor: Double, seen: Bool) {
            out.litres = Self.clickOffLitres
            out.variance = Self.fullVariance(floor: floor)
            out.sinceFull = seen ? 0 : nil
            out.pinnedAt = seen ? 0 : nil
        }
        if pinnedShare > 0.5 {
            // At the top stop: the level is at least what the stop means on this slope. That can only be said of
            // a tank that really is high, so the estimate is held up to it without waiting for more stops.
            let floor = Self.floor(lat: lat, lon: lon)
            obs.observed = floor
            if let x = s.baseLitres {
                if floor - x > Self.refuelAtOnce {
                    full(floor, seen: true)
                    obs.kind = .refuelFull
                } else {
                    if floor > x {
                        out.litres = floor
                        obs.kind = .held
                    } else {
                        obs.kind = .pinned
                    }
                    if s.baseSinceFull != nil { out.pinnedAt = s.baseSinceFull }
                }
            } else {
                full(floor, seen: false)
                obs.kind = .assumedFull
            }
        } else if pinnedShare == 0 {
            // Each reading with the fuel idled away since the stop began taken back (C4 rises as the tank
            // empties); readings far from the median (someone getting in) are left out.
            let perLitre = Self.c4PerLitre(at: Self.level(c4: mean, lat: lat, lon: lon))
            let vals = f.map { $0.c - perLitre * $0.burned }.sorted()
            let med = vals.count % 2 == 1 ? vals[vals.count / 2] : (vals[vals.count / 2 - 1] + vals[vals.count / 2]) / 2
            let kept = vals.filter { abs($0 - med) <= 2 }
            let level = Self.level(c4: kept.reduce(0, +) / Double(kept.count), lat: lat, lon: lon)
            let z = Self.litres(c4: level)
            obs.observed = z
            if Self.trusted.contains(level), Self.latRange.contains(lat), Self.lonRange.contains(lon) {
                if let p = s.parkedBefore, abs(lat - p.lat) < Self.sameSpotG, abs(lon - p.lon) < Self.sameSpotG,
                   abs(mean - p.c4) <= Self.sameSpotC4, s.baseLitres != nil {
                    obs.kind = .same
                } else if let x = s.baseLitres {
                    let d = z - x
                    let total = s.baseVariance + obsVariance
                    out.off = d
                    if d > Self.refuelAtOnce {
                        out.litres = z
                        out.variance = obsVariance
                        obs.kind = .refuelPartial
                    } else if d * d > 9 * total {
                        obs.kind = .outlier
                    } else {
                        let k = s.baseVariance / total
                        out.litres = x + k * d
                        out.variance = (1 - k) * s.baseVariance
                        obs.kind = .updated
                    }
                } else {
                    out.litres = z
                    out.variance = obsVariance
                    obs.kind = .first
                }
            }
        }
        obs.after = out.litres
        out.obs = obs
        if obs.kind == .updated || obs.kind == .refuelPartial || obs.kind == .first { Self.leaveTop(&out, base: s) }
        return out
    }

    /// Puts the estimate where the stop's observation says: the state the stop began with, the observation
    /// applied, minus what was burned since. Without an observation: just the fuel burned.
    private mutating func apply(_ r: Outcome?, jump: Bool = false) {
        guard let s = stop else { return }
        let was = litres
        if let r = r {
            litres = r.litres.map { max(0, $0 - s.burned) }
            variance = r.variance + Self.driftPerLitre * s.burned
            sinceFull = r.sinceFull.map { $0 + s.burned }
            pinnedAt = r.pinnedAt
            parked = r.parked
        } else {
            litres = s.baseLitres.map { max(0, $0 - s.burned) }
            variance = s.baseVariance + Self.driftPerLitre * s.burned
            sinceFull = s.baseSinceFull.map { $0 + s.burned }
            pinnedAt = s.basePinnedAt
        }
        let kind = r?.obs.kind
        let big = r?.obs.isRefuel == true || kind == .first || kind == .assumedFull || (was == nil) != (litres == nil)
        refreshShown(jump: jump || big)
    }

    private mutating func refreshShown(jump: Bool = false) {
        guard let x = litres else {
            shown = nil
            return
        }
        let target = Int(x.rounded())
        guard let s = shown, !jump else {
            shown = target
            return
        }
        if x <= Double(s) - 0.75 || x >= Double(s) + 1.25 { shown = target }
    }
}
