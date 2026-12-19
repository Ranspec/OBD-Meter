import Foundation

/// Decides what to read next. Pure logic (time is passed in), so it can be tested with a virtual clock.
///
/// Rules:
/// - Realtime items (rpm/speed, gear) run every `rtPeriod` (0.5 s, i.e. 2 per second). The reads of one turn
///   go ECU by ECU, starting with the ECU the adapter is already set to: the next turn starts where this one
///   ended, which saves a header switch per turn whenever two or more ECUs are read on every turn.
/// - Between two realtime runs, due items run one after another, most important first
///   (slow tiers take up to two more on the same ECU, to save header switches). An item that would
///   push the next realtime read late waits, unless realtime is comfortably on schedule.
/// - Items of one tier are spread evenly over the tier's period, so the load stays even.
/// - The engine keeps the adapter busy for at most 0.7 s of every second (VehicleEngine.exec); `idleRatio`
///   here only pads the cost estimate of a slow item, so it is not started too close to a realtime turn.
/// - When there is not enough time for everything, the 30 s / 60 s / 10 min data runs late first;
///   realtime and the dashboard values keep their intervals.
final class Scheduler {
    enum Decision: Equatable {
        case run([PollItem])
        case wait(Double)
    }

    struct Entry {
        var item: PollItem
        var period: Double
        var nextDue: Double
        var lastRun: Double?
        var est: Double = 0.09
        /// Frames in this item's answer, learned from the answers so far (sent along as the response count).
        var frames: Int?
        var negatives = 0
        var misses = 0
        var disabled = false
        var unchanged = 0
        var lastPayload: [UInt8]?
        var statSum = 0.0
        var statCount = 0
        /// Brought forward (`bringForward`): when it was due before that. It goes back to that time after the
        /// extra read, so the items of a tier stay spread over the tier's period.
        var heldDue: Double?
    }

    struct Stats {
        var window: Double
        var rtHz: Double
        var tierIntervals: [Tier: Double]
        var overdue: Int
        var disabled: Int
        var active: Int
        var rtPeriod: Double

        var line: String {
            var parts = [String(format: "rt=%.2f/s", rtHz)]
            for t in Tier.allCases where t != .realtime {
                if let v = tierIntervals[t] { parts.append(String(format: "%@=%.1fs", t.name, v)) }
            }
            parts.append("overdue=\(overdue)")
            parts.append("disabled=\(disabled)")
            parts.append("active=\(active)")
            return parts.joined(separator: " ")
        }
    }

    private(set) var realtime: [Entry]
    private(set) var entries: [Entry]
    /// Set by the engine before each result: is the car answering the realtime reads right now?
    var vehicleResponsive = true
    /// Set by the engine: is the car's engine running? (Items with `yields` are read only then.)
    var engineRunning = true
    private var index: [String: Int] = [:]
    let idleRatio: Double
    /// Start each realtime turn with the ECU the adapter is set to (daily plan). The full plan keeps its fixed
    /// order: gear block first, so the adapter is left on the engine ECU for the many slow reads there.
    let startWithCurrentECU: Bool
    /// Realtime turns: every 0.5 s (both plans).
    let rtPeriod: Double
    private var lastRTStart = -Double.infinity
    private var rtTurn = 0
    /// P mode (gear P and speed 0, see `VehicleEngine.updateMode`; assumed until a reading says otherwise: a
    /// session starts with the car parked) and the realtime turns since it began.
    private(set) var standing = true
    private var standTurn = 0
    private var rtHistory: [Double] = []
    private var firstRT: Double?
    private var statStart: Double
    private var rtCountSinceStat = 0

    init(realtime rt: [PollItem], items: [PollItem], now: Double, idleRatio: Double = 3.0 / 7.0, realtimePeriod: Double = 0.5,
         startWithCurrentECU: Bool = false) {
        self.idleRatio = idleRatio
        self.startWithCurrentECU = startWithCurrentECU
        self.rtPeriod = realtimePeriod
        self.statStart = now
        self.realtime = rt.map { Entry(item: $0, period: $0.tier.period, nextDue: now) }
        var list: [Entry] = []
        let byTier = Dictionary(grouping: items, by: { $0.tier })
        // Tiers in a fixed order: a dictionary's own order differs from one run of the app to the next, and
        // with it which of two equally late items went first.
        for tier in byTier.keys.sorted() {
            let group = byTier[tier] ?? []
            let sorted = group.sorted { ($0.ecu, $0.command) < ($1.ecu, $1.command) }
            let window: Double = tier == .s1 ? 1 : min(tier.period, 60)
            // From one minute up, what is read right away takes no place among the ones that are spread out:
            // the six misfire reads of a minute stay 10 s apart with the outside temperature in the same tier.
            let apart = tier >= .s60
            let places = apart ? sorted.filter { !$0.dashboard }.count : sorted.count
            var place = 0
            for (i, it) in sorted.enumerated() {
                // Dashboard data (odometer, fuel, temperatures, voltage) is read once right away, so the screen
                // and the fuel estimate do not wait up to 30 s after connecting; the rest is spread out.
                let offset = it.dashboard ? 0 : window * Double(apart ? place : i) / Double(max(places, 1))
                if !it.dashboard { place += 1 }
                list.append(Entry(item: it, period: tier.period, nextDue: now + 0.5 + offset))
            }
        }
        self.entries = list
        rebuildIndex()
    }

    private func rebuildIndex() {
        index = [:]
        for (i, e) in entries.enumerated() { index[e.item.id] = i }
    }

    var activeRealtime: [PollItem] { realtime.filter { !$0.disabled && runsNow($0.item) }.map(\.item) }

    /// One ECU after the other, in plan order, but starting with the ECU the adapter is set to.
    static func ordered(_ items: [PollItem], from header: ECU?) -> [PollItem] {
        var groups: [(ecu: ECU, items: [PollItem])] = []
        for it in items {
            if let i = groups.firstIndex(where: { $0.ecu == it.ecu }) {
                groups[i].items.append(it)
            } else {
                groups.append((it.ecu, [it]))
            }
        }
        if let h = header, let i = groups.firstIndex(where: { $0.ecu == h }), i > 0 {
            groups.insert(groups.remove(at: i), at: 0)
        }
        return groups.flatMap(\.items)
    }

    /// Does a realtime item run on the current turn?
    private func runsNow(_ it: PollItem) -> Bool {
        if it.yields, !engineRunning
            || entries.contains(where: { !$0.disabled && ($0.heldDue != nil || ($0.item.dashboard && $0.lastRun == nil)) }) { return false }
        if let main = it.fallbackFor, realtime.contains(where: { $0.item.id == main && !$0.disabled }) { return false }
        if standing, it.stoppedStride != nil {
            let s = it.stoppedStride ?? it.stride
            return s > 0 && standTurn % s == it.stoppedPhase % s
        }
        return it.stride > 0 && rtTurn % it.stride == it.phase % it.stride
    }

    /// P mode or driving mode (from the gear and the speed). A new P mode starts its turn count at 0.
    func setStanding(_ s: Bool) {
        guard s != standing else { return }
        standing = s
        standTurn = 0
    }
    var hasRealtime: Bool { realtime.contains { !$0.disabled } }
    /// What to send to see whether the car answers again: the engine's realtime read (rpm + speed), whatever the
    /// turn (with strides the current turn may have nothing to read).
    var probeRealtime: [PollItem] {
        let live = realtime.filter { !$0.disabled }.map(\.item)
        if let rpm = live.first(where: { $0.ecu == .engine && $0.mode01PIDs != nil }) { return [rpm] }
        let engine = live.filter { $0.ecu == .engine }
        return engine.isEmpty ? live : engine
    }

    func frames(_ id: String) -> Int? {
        if let e = realtime.first(where: { $0.item.id == id }) { return e.frames }
        if let i = index[id] { return entries[i].frames }
        return nil
    }

    /// An answer came back cut short: it needs this many frames from now on. nil: forget the count (the next
    /// request goes out without one and the length is learned again).
    func setFrames(_ id: String, _ n: Int?) {
        if let r = realtime.firstIndex(where: { $0.item.id == id }) { realtime[r].frames = n }
        if let i = index[id] { entries[i].frames = n }
    }

    func entry(_ id: String) -> Entry? {
        if let e = realtime.first(where: { $0.item.id == id }) { return e }
        return index[id].map { entries[$0] }
    }

    // MARK: decisions

    func next(now: Double, header: ECU?) -> Decision {
        let rtDue = hasRealtime ? lastRTStart + rtPeriod : Double.infinity
        if now >= rtDue {
            // Fixed grid: a slightly late read does not shift the following ones.
            lastRTStart = now - rtDue < rtPeriod ? rtDue : now
            if firstRT == nil { firstRT = now }
            rtHistory.append(now)
            while let f = rtHistory.first, f < now - 3 { rtHistory.removeFirst() }
            rtTurn += 1
            let batch = startWithCurrentECU ? Scheduler.ordered(activeRealtime, from: header) : activeRealtime
            if standing { standTurn += 1 }
            if !batch.isEmpty { rtCountSinceStat += 1 }    // turns with something to read (strides leave some empty)
            return .run(batch)
        }
        if let i = pick(now) {
            var batch = [i]
            let e = entries[i]
            let needsSwitch = header != e.item.ecu && !e.item.isVoltage
            if needsSwitch && e.item.tier >= .s30 {
                let extra = entries.indices.filter { j in
                    j != i && !entries[j].disabled && entries[j].item.ecu == e.item.ecu
                        && entries[j].item.tier >= .s30 && !entries[j].item.isVoltage
                        && entries[j].nextDue <= now + min(entries[j].period * 0.5, 15)
                }.sorted { entries[$0].nextDue < entries[$1].nextDue }.prefix(2)
                batch.append(contentsOf: extra)
            }
            let cost = batch.reduce(0.0) { $0 + entries[$1].est } * (1 + idleRatio)
                + (needsSwitch ? 0.12 * (1 + idleRatio) : 0)
            let slack = rtDue - now
            // (An item that was brought forward does not wait: a single short read, and it was asked for now.)
            if !hasRealtime || e.heldDue != nil || cost <= slack + 0.03 || !starving(now) {
                return .run(batch.map { entries[$0].item })
            }
            // Something is due but would push realtime late: wait for the realtime read first.
            return .wait(max(0.005, min(rtDue - now, 1.0)))
        }
        let wake = min(rtDue, earliestDue())
        return .wait(max(0.005, min(wake - now, 1.0)))
    }

    private func starving(_ now: Double) -> Bool {
        guard let f = firstRT, now - f > 3 else { return false }
        return Double(rtHistory.count) / 3.0 < 0.98 / rtPeriod
    }

    private func earliestDue() -> Double {
        var m = Double.infinity
        for e in entries where !e.disabled && e.nextDue < m { m = e.nextDue }
        return m
    }

    private func pick(_ now: Double) -> Int? {
        var best: Int?
        var bestKey: (Int, Double) = (Int.max, 0)
        for (i, e) in entries.enumerated() where !e.disabled && e.nextDue <= now {
            let lateness = now - e.nextDue
            // Dashboard data first; 30 s / 60 s / 10 min data share one level and stretch together under load.
            var prio = e.item.tier >= .s30 ? Tier.s30.rawValue : e.item.tier.rawValue
            if e.item.dashboard { prio = min(e.item.tier.rawValue, Tier.s10.rawValue) }
            if lateness > 2 * e.period { prio = min(prio, Tier.s10.rawValue) }
            if e.heldDue != nil { prio = Tier.s1.rawValue }     // brought forward: before the other slow data
            let ratio = lateness / e.period
            if best == nil || prio < bestKey.0 || (prio == bestKey.0 && ratio > bestKey.1) {
                best = i
                bestKey = (prio, ratio)
            }
        }
        return best
    }

    // MARK: results

    func completed(_ id: String, now: Double, duration: Double, outcome: ReplyOutcome, frames: Int) {
        if let r = realtime.firstIndex(where: { $0.item.id == id }) {
            if duration > 0 { realtime[r].est = realtime[r].est * 0.7 + duration * 0.3 }
            if outcome.isPositive, frames > 0 { realtime[r].frames = frames }
            realtime[r].lastRun = now
            return
        }
        guard let i = index[id] else { return }
        var e = entries[i]
        if duration > 0 { e.est = e.est * 0.7 + duration * 0.3 }
        if let last = e.lastRun {
            e.statSum += now - last
            e.statCount += 1
        }
        e.lastRun = now
        switch outcome {
        case .positive(let m):
            e.negatives = 0
            e.misses = 0
            if frames > 0 { e.frames = frames }
            if e.item.adaptive, let lp = e.lastPayload, lp == m {
                e.unchanged += 1
                e.period = e.unchanged >= 10 ? Tier.m10.period : e.item.tier.period
            } else {
                e.unchanged = 0
                e.period = e.item.tier.period
            }
            if e.item.adaptive { e.lastPayload = m }
        case .negative(let code):
            if code == 0x11 || code == 0x12 || code == 0x31 {
                e.negatives += 1
                if e.negatives >= 3 { e.disabled = true }
            }
        case .noData, .error:
            // Dashboard items never slow down; others only when the car answers everything else.
            if vehicleResponsive && !e.item.dashboard {
                e.misses += 1
                if e.misses >= 3 { e.period = max(e.period, Tier.m10.period) }
                // Permanent trouble codes (service 0A): a car without it stays silent (this one does). Not asked
                // again until the next connection.
                if case .noData = outcome, e.item.command == "0A" { e.disabled = true }
            }
        }
        if let held = e.heldDue {
            e.heldDue = nil
            e.nextDue = held > now ? held : now + e.period
        } else {
            let due = e.nextDue + e.period
            e.nextDue = due <= now ? now + e.period : due
        }
        entries[i] = e
    }

    /// Reads these items as soon as there is room, once, on top of their own interval (the misfire counters of
    /// the cylinders, when the count for all cylinders has gone up).
    func bringForward(_ ids: [String], now: Double) {
        for id in ids {
            guard let i = index[id], !entries[i].disabled, entries[i].nextDue > now else { continue }
            entries[i].heldDue = entries[i].heldDue ?? entries[i].nextDue
            entries[i].nextDue = now
        }
    }

    func disableRealtime(_ id: String) {
        if let r = realtime.firstIndex(where: { $0.item.id == id }) { realtime[r].disabled = true }
    }

    /// Whether this realtime read is in the plan and has not been disabled.
    func realtimeEnabled(_ id: String) -> Bool {
        realtime.contains { $0.item.id == id && !$0.disabled }
    }

    /// Changes how often a realtime read runs while moving (every `stride`-th turn).
    func setStride(_ id: String, _ stride: Int) {
        if let r = realtime.firstIndex(where: { $0.item.id == id }) { realtime[r].item.stride = stride }
    }

    /// Runs the given realtime reads on every turn (twice a second).
    func everyRealtimeTurn(_ commands: Set<String>) {
        for i in realtime.indices where commands.contains(realtime[i].item.command) { realtime[i].item.stride = 1 }
    }

    /// Replaces a multi-PID mode 01 request that the ECU refuses with one request per PID.
    func split(_ id: String, now: Double) {
        guard let i = index[id], let pids = entries[i].item.mode01PIDs, pids.count > 1 else { return }
        let old = entries[i]
        entries.remove(at: i)
        for (k, p) in pids.enumerated() {
            let it = PollItem(old.item.ecu, "01" + Hex.h2(p), old.item.tier)
            if index[it.id] != nil { continue }
            entries.append(Entry(item: it, period: old.period, nextDue: now + 0.5 + Double(k) * 0.3))
        }
        rebuildIndex()
    }

    /// After the vehicle was silent (ignition off), restart all timers without a burst.
    func resume(now: Double) {
        lastRTStart = -Double.infinity
        standing = true
        standTurn = 0
        for i in entries.indices where entries[i].nextDue < now {
            entries[i].nextDue = now + 1 + Double(i % 30) * 0.5
        }
    }

    func takeStats(now: Double) -> Stats {
        let window = max(0.001, now - statStart)
        var sums: [Tier: (Double, Int)] = [:]
        var overdue = 0
        var disabled = 0
        for i in entries.indices {
            let e = entries[i]
            if e.disabled { disabled += 1; continue }
            if e.nextDue < now - 0.5 * e.period { overdue += 1 }
            if e.statCount > 0 {
                let cur = sums[e.item.tier] ?? (0, 0)
                sums[e.item.tier] = (cur.0 + e.statSum, cur.1 + e.statCount)
            }
            entries[i].statSum = 0
            entries[i].statCount = 0
        }
        var intervals: [Tier: Double] = [:]
        for (t, v) in sums where v.1 > 0 { intervals[t] = v.0 / Double(v.1) }
        let s = Stats(window: window, rtHz: Double(rtCountSinceStat) / window, tierIntervals: intervals,
                      overdue: overdue, disabled: disabled + realtime.filter(\.disabled).count,
                      active: entries.count - disabled, rtPeriod: rtPeriod)
        statStart = now
        rtCountSinceStat = 0
        return s
    }
}
