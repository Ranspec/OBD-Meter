import Foundation

/// The app's own verdict on an engine start, worked out from the readings of its record of the start
/// (`captureStart`): the engine speed readings and the moment of the first sign of the starter (the voltage dip,
/// or a cranking speed, whichever came first).
///
/// What a rough start looks like on this car (the start study in the analysis folder): the engine fires on time, then
/// loses 100–230 rpm for 0.1–0.2 s and catches again, so 900 rpm comes late. Over the 26 densely recorded starts
/// (22 normal, 4 rough) the normal ones fell back by at most 46 rpm on the way from 300 to 900 rpm and reached
/// 900 rpm within 1.05 s of the first sign; the rough ones fell back 86–230 rpm and took 1.40–1.65 s. The
/// thresholds sit between the two. The study's `verdict.py` runs the same rule over the recordings.
struct StartVerdict: Equatable {
    /// A fall-back of this much or more on the way from 300 to 900 rpm makes a start rough.
    static let fallBackRough = 80.0
    /// So does reaching 900 rpm later than this after the first sign of the starter.
    static let slowRough = 1.2
    /// From the last reading below 300 rpm up to 900 rpm, no gap between readings may be longer than this (a
    /// request the engine computer missed costs 0.3–0.45 s, long enough to hide a fall-back).
    static let maxGap = 0.5
    /// Readings needed from the first sign up to 900 rpm.
    static let minReadings = 4

    /// Why a start was not judged.
    enum NotJudged: String, Codable {
        case noRpm = "no rpm answers"
        case alreadyRunning = "the engine already ran when the car began to answer"
        case notCaught = "500 rpm not reached"
        case no900 = "900 rpm not reached in the record"
        case noCrankReading = "no reading below 300 rpm before the climb"
        case tooFew = "too few rpm readings"
    }

    /// Seconds from the first sign of the starter to the first reading at or above 500 and 900 rpm.
    var to500: Double?
    var to900: Double?
    /// The largest fall-back between the first reading at or above 300 rpm and the first at or above 900 rpm
    /// (the highest reading so far minus a later one), with the rpm it fell from and to. 0 (and no from / to)
    /// when the speed only went up.
    var fallBack: Double?
    var fallFrom: Double?
    var fallTo: Double?
    /// rpm readings from the first sign up to 900 rpm.
    var readings = 0
    /// nil: not judged (`notJudged` says why).
    var rough: Bool?
    var notJudged: NotJudged?

    var judged: Bool { rough != nil }

    /// "normal", "rough" or "not judged".
    var word: String { rough.map { $0 ? "rough" : "normal" } ?? "not judged" }

    /// `began`: the first sign of the starter (nil: none was seen); `readings`: the engine speed readings of the
    /// record, in order, on the same clock.
    static func judge(began: Double?, readings rs: [(t: Double, rpm: Double)]) -> StartVerdict {
        var v = StartVerdict()
        guard let first = rs.first else {
            v.notJudged = .noRpm
            return v
        }
        guard let b = began, first.rpm < 500 else {
            v.notJudged = .alreadyRunning
            return v
        }
        if let i = rs.firstIndex(where: { $0.rpm >= 500 }) { v.to500 = rs[i].t - b }
        guard v.to500 != nil else {
            v.notJudged = .notCaught
            return v
        }
        guard let i900 = rs.firstIndex(where: { $0.rpm >= 900 }) else {
            v.notJudged = .no900
            return v
        }
        v.to900 = rs[i900].t - b
        let i300 = rs.firstIndex { $0.rpm >= 300 }!
        var high = -1.0
        var fall = 0.0
        for r in rs[i300...i900] {
            high = max(high, r.rpm)
            if high - r.rpm > fall {
                fall = high - r.rpm
                v.fallFrom = high
                v.fallTo = r.rpm
            }
        }
        v.fallBack = fall
        v.readings = rs[...i900].filter { $0.t >= b - 0.05 }.count
        guard let low = rs[..<i300].lastIndex(where: { $0.rpm < 300 }) else {
            v.notJudged = .noCrankReading
            return v
        }
        let gaps = zip(rs[low..<i900], rs[(low + 1)...i900]).map { $1.t - $0.t }
        if v.readings < minReadings || (gaps.max() ?? 0) > maxGap {
            v.notJudged = .tooFew
            return v
        }
        v.rough = fall >= fallBackRough || v.to900! > slowRough
        return v
    }

    /// What the "Engine start" line in the recording gains, e.g. ", 900 rpm after 1.40 s, fell back 122 rpm
    /// (484 → 362): rough", ", 900 rpm after 0.66 s: normal", ": not judged (too few rpm readings)".
    var lineSuffix: String {
        var s = ""
        if let t = to900 {
            s += String(format: ", 900 rpm after %.2f s", t)
            if let f = fallBack, f > 0, let a = fallFrom, let z = fallTo {
                s += String(format: ", fell back %.0f rpm (%.0f → %.0f)", f, a, z)
            }
        }
        if let n = notJudged { return s + ": not judged (\(n.rawValue))" }
        return s + ": " + word
    }
}

/// Every engine start the app has recorded, with its verdict, kept in Application Support/OBDMeter/starts.json
/// whether or not a recording is running. Only stored: it is looked at on the Mac (`analysis/start_log.py` on the
/// backup `tools/phone-sync.sh` makes). The newest `cap` entries are kept.
struct StartLog: Codable, Equatable {
    /// 1: the first version.
    static let formatVersion = 1
    static let cap = 500

    struct Entry: Codable, Equatable {
        /// The first sign of the starter (wall clock); the end of the record when there was none.
        var at: Date
        /// What the record saw: "caught", "found running", "did not turn", "not caught", "caught, no rpm"
        /// (only the voltage told), "no answer".
        var what: String
        /// "normal", "rough" or "not judged"; `why` says why not.
        var verdict: String
        var why: String?
        /// Seconds from the first sign to 500 and to 900 rpm; the fall-back on the way from 300 to 900 rpm and
        /// the rpm it fell from and to (see `StartVerdict`).
        var to500: Double?
        var to900: Double?
        var fallBack: Double?
        var fallFrom: Double?
        var fallTo: Double?
        /// The middle of the cranking speeds read (30–499 rpm), as in the recording's line.
        var crankingRpm: Double?
        /// Volts: where the voltage stood before the start, and the lowest reading.
        var voltageBefore: Double?
        var voltageLowest: Double?
        /// rpm readings in the record.
        var rpmReadings: Int
        /// From the engine computer (7E0 21 37), read once some seconds after the engine caught: how long the
        /// engine was off before this start (steps of 10 minutes, stops at 2540), and the coolant and intake air
        /// temperature at this start. nil until read, and for a car that does not answer it.
        var offMinutes: Int?
        var coolantAtStart: Double?
        var intakeAtStart: Double?
    }

    var version = StartLog.formatVersion
    var entries: [Entry] = []

    init() {}

    mutating func add(_ e: Entry) {
        entries.append(e)
        if entries.count > Self.cap { entries.removeFirst(entries.count - Self.cap) }
    }

    /// The engine computer's record of the start was read: it goes with the newest entry, if that is the start
    /// it was asked for (`at`).
    @discardableResult
    mutating func engineComputer(_ b: StartBlock, forStartAt at: Date) -> Bool {
        guard let i = entries.indices.last, entries[i].at == at else { return false }
        entries[i].offMinutes = b.offMinutes
        entries[i].coolantAtStart = b.coolant
        entries[i].intakeAtStart = b.intake
        return true
    }

    /// The versions this build reads. The store asks before decoding: another version is set aside and reported.
    static let readableVersions: Set<Int> = [formatVersion]

    static func canRead(_ data: Data) -> Bool {
        struct Head: Decodable { var version: Int? }
        guard let v = (try? JSONDecoder().decode(Head.self, from: data))?.version else { return false }
        return readableVersions.contains(v)
    }

    /// Rounds what goes into the file to what the readings can tell (0.01 s, whole rpm, 0.1 V, 0.1 °C).
    static func entry(at: Date, what: String, verdict v: StartVerdict, crankingRpm: Double?, voltageBefore: Double?,
                      voltageLowest: Double?, rpmReadings: Int) -> Entry {
        func r(_ x: Double?, _ perUnit: Double) -> Double? { x.map { ($0 * perUnit).rounded() / perUnit } }
        return Entry(at: at, what: what, verdict: v.word, why: v.notJudged?.rawValue, to500: r(v.to500, 100),
                     to900: r(v.to900, 100), fallBack: r(v.fallBack, 1), fallFrom: r(v.fallFrom, 1), fallTo: r(v.fallTo, 1),
                     crankingRpm: r(crankingRpm, 1), voltageBefore: r(voltageBefore, 10), voltageLowest: r(voltageLowest, 10),
                     rpmReadings: rpmReadings)
    }
}

/// The engine computer's record of the last start, 7E0 21 37 (byte numbers 1-based after 61 37): byte 1 the
/// coolant temperature at the start (A × 531 ÷ 850 − 40 °C), byte 2 the intake air temperature at the start
/// (A × 5 ÷ 8 − 40 °C), bytes 11-12 the time the engine was off before it (N × 10 min; stops at 2540 min, and
/// a stop under 10 minutes reads 0). Interface map, rows 7E0 21 37.
struct StartBlock: Equatable {
    var offMinutes: Int
    var coolant: Double
    var intake: Double

    init(offMinutes: Int, coolant: Double, intake: Double) {
        self.offMinutes = offMinutes
        self.coolant = coolant
        self.intake = intake
    }

    /// The answer 61 37 … (at least 12 data bytes).
    init?(_ m: [UInt8]) {
        guard m.count >= 14, m[0] == 0x61, m[1] == 0x37 else { return nil }
        let d = Array(m[2...])
        offMinutes = (Int(d[10]) << 8 | Int(d[11])) * 10
        coolant = ((Double(d[0]) * 531 / 850 - 40) * 10).rounded() / 10
        intake = ((Double(d[1]) * 5 / 8 - 40) * 10).rounded() / 10
    }

    static let offLimit = 2540

    /// The line in the recording.
    var line: String {
        let off = offMinutes >= Self.offLimit ? "\(offMinutes) min or more (its limit)" : "\(offMinutes) min (steps of 10 min, under 10 min reads 0)"
        return "Engine computer's record of this start (7E0 21 37): engine off \(off) before it, "
            + String(format: "coolant %.1f °C and intake air %.1f °C at the start", coolant, intake)
    }
}
