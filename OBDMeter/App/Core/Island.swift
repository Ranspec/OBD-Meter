import Foundation

/// What the Dynamic Island (a Live Activity) shows while the app is in the background: coolant, ATF,
/// battery voltage and range, each with the level it has on the main screen — plus the one that is worst,
/// for the small dot the island shrinks to when another app shares it.
struct IslandFace: Equatable {
    /// In the order a tie is settled: coolant before ATF before voltage before fuel.
    enum Item: String, CaseIterable {
        case coolant, atf, voltage, fuel
    }

    /// °C; nil without a reading newer than `Dash.staleAfter`.
    var coolant: Double?
    var atf: Double?
    /// Volts at the OBD port, same rule.
    var volts: Double?
    /// Range above the reserve and on the reserve, each rounded to 10 km as on the main screen.
    var usableKm: Int?
    var reserveKm: Int?
    /// The range above the reserve, not rounded: the fuel warning goes by this.
    var usableKmExact: Double?
    var levels: [Item: AlertLevel] = [:]
    /// The engine computers are being read (a fresh temperature). Without that the island is grey: stale
    /// figures must not look like "all in order".
    var live = false
    /// A recent rpm reading above cranking speed.
    var engineRunning = false
    var gear: String?
    /// The torque converter is locked up: the gear is drawn in a box (as the main screen frames the number).
    var locked = false
    /// The gear is P and this stop has read enough for the fuel level (`DashState.parkDone`): the P is grey.
    var parkDone = false

    /// The gear is read every second or two; older than this it is not shown any more.
    static let gearStaleAfter = 5.0

    static func gearGlyph(selector: String?, number: Int?) -> String? {
        switch selector {
        case "P", "R", "N", "S": return selector
        default: return number.flatMap { (1...6).contains($0) ? String($0) : nil }      // D, or a car without 21 25
        }
    }

    func level(_ i: Item) -> AlertLevel { levels[i] ?? .none }

    /// The item furthest out of range (an alarm before a warning, then in the order of `Item`); nil: all in order.
    var worst: (item: Item, level: AlertLevel)? {
        for want in [AlertLevel.alarm, .warn] {
            if let i = Item.allCases.first(where: { level($0) == want }) { return (i, want) }
        }
        return nil
    }

    static let fuelWarnKm = 100.0

    static func fuelLevel(litres: Double, l100: Double) -> AlertLevel {
        if litres <= Dash.reserveLitres { return .alarm }
        let usable = Dash.rangeKm(litres: Dash.fuelParts(litres: litres).usable, l100: l100)
        return usable <= fuelWarnKm ? .warn : .none
    }

    static func make(dash: DashState, now: Double) -> IslandFace {
        func fresh(_ r: Reading?) -> Double? {
            guard let r, now - r.at < Dash.staleAfter else { return nil }
            return r.value
        }
        var f = IslandFace()
        f.coolant = fresh(dash.coolant)
        f.atf = fresh(dash.atf)
        if let v = dash.voltage, let at = dash.voltageAt, now - at < Dash.staleAfter { f.volts = v }
        f.live = f.coolant != nil || f.atf != nil
        if let r = dash.rpm, now - r.at < 3, r.value > 400 { f.engineRunning = true }
        if let at = dash.gearAt, now - at < gearStaleAfter {
            f.gear = gearGlyph(selector: dash.selector, number: dash.gearNumber)
            let forward = dash.selector == nil || dash.selector == "D" || dash.selector == "S"
            f.locked = f.gear != nil && forward && dash.lockup == true && !dash.gearDerived
            f.parkDone = f.gear == "P" && dash.parkDone
        }
        if let c = f.coolant { f.levels[.coolant] = Dash.tempAlert(c, warn: Dash.coolantWarn, alarm: Dash.coolantAlarm) }
        if let a = f.atf { f.levels[.atf] = Dash.tempAlert(a, warn: Dash.atfWarn, alarm: Dash.atfAlarm) }
        if f.volts != nil, let b = dash.battery { f.levels[.voltage] = b.alert }
        if let litres = dash.fuel?.value {
            let parts = Dash.rangeParts(litres: litres, l100: dash.rangeL100)
            f.usableKm = parts.usable
            f.reserveKm = parts.reserve
            f.usableKmExact = Dash.rangeKm(litres: Dash.fuelParts(litres: litres).usable, l100: dash.rangeL100)
            f.levels[.fuel] = fuelLevel(litres: litres, l100: dash.rangeL100)
        }
        return f
    }
}

struct IslandAlerts: Equatable {
    struct Pop: Equatable {
        var item: IslandFace.Item
        var level: AlertLevel
    }

    var tempEvery = 60.0
    var voltEvery = 60.0
    var fuelAlarmEvery = 300.0
    /// The voltage has to stay at the red level this long: right after a start the last reading can still
    /// be the one taken while the starter ran.
    static let voltHold = 5.0
    static let fuelRearmKm = 150.0

    var fuelWarned = false
    private var last: [IslandFace.Item: Double] = [:]
    private var voltSince: Double?

    init(fuelWarned: Bool = false) { self.fuelWarned = fuelWarned }

    /// Call with every new face. Returns what to announce now, if anything: the worst of what is due
    /// (one pop covers all of them — the opened island shows all four figures).
    mutating func check(_ f: IslandFace, now: Double) -> Pop? {
        if let km = f.usableKmExact, km > Self.fuelRearmKm { fuelWarned = false }
        guard f.live else {
            voltSince = nil
            return nil
        }
        var due: [Pop] = []
        func every(_ item: IslandFace.Item, _ period: Double) -> Bool {
            guard let t = last[item] else { return true }
            return now - t >= period
        }
        for item in [IslandFace.Item.coolant, .atf] {
            let l = f.level(item)
            if l == .none { last[item] = nil } else if every(item, tempEvery) { due.append(Pop(item: item, level: l)) }
        }
        if f.engineRunning, f.level(.voltage) == .alarm {
            let since = voltSince ?? now
            voltSince = since
            if now - since >= Self.voltHold, every(.voltage, voltEvery) { due.append(Pop(item: .voltage, level: .alarm)) }
        } else {
            voltSince = nil
            last[.voltage] = nil
        }
        switch f.level(.fuel) {
        case .alarm:
            fuelWarned = true
            if every(.fuel, fuelAlarmEvery) { due.append(Pop(item: .fuel, level: .alarm)) }
        case .warn:
            last[.fuel] = nil
            if !fuelWarned {
                fuelWarned = true
                due.append(Pop(item: .fuel, level: .warn))
            }
        case .none:
            last[.fuel] = nil
        }
        guard !due.isEmpty else { return nil }
        for p in due where !(p.item == .fuel && p.level == .warn) { last[p.item] = now }
        return due.first { $0.level == .alarm } ?? due.first
    }
}
