import Foundation

/// The record of an engine start: voltage, engine speed and injection in quick succession from the first sign
/// of the starter until the engine has caught, and one line in the recording that sums it up.
extension VehicleEngine {
    /// Ignition on with the engine stopped or being cranked: a recent rpm reading at or below cranking speed.
    func engineStopped(_ now: Double) -> Bool {
        guard let r = state.rpm, now - r.at < 3 else { return false }
        return r.value <= 400
    }

    @discardableResult
    func captureStart(waiting: Bool = false, atFirstAnswer: Bool = false) async -> Bool {
        // The start was already recorded while waiting, and the car's first answer comes after it (right after
        // it, or some seconds later when the engine computer was slow to answer).
        if atFirstAnswer, link.now() - captureEnded < (captureSawRunning ? 30 : 2) { return true }
        let t0 = link.now()
        var cranked: [Double] = []
        var rpmReadings: [(t: Double, rpm: Double)] = []
        var crankSeenAt: Double?
        var lowest: Double?
        var ranAt: Double?
        var first: Double?
        var answered = false
        var chargingAt: Double?
        var chargeFirst = 0.0
        var chargeRun = 0
        var round = 0
        var injection = true
        var injectionMisses = 0
        let combined = combinedItemID.map { scheduler?.realtimeEnabled($0) ?? false } ?? false
        let injectionCommand = combined ? PlanBuilder.combinedCommand : "213C"
        let injectionRequest: [UInt8] = combined ? [0x21, 0x3C, 0x25] : [0x21, 0x3C]
        var injectionFrames = scheduler?.frames(combined ? combinedItemID! : "7E0:213C")
        guard await setHeader(.engine) else { return false }
        while !stopped && link.isConnected && consecutiveTimeouts < 3 && link.now() - t0 < Self.captureMax {
            round += 1
            lastStandingVoltage = link.now()
            let (rv, pv) = await exec("ATRV", ecu: nil, record: "ATRV")
            if rv.status == .disconnected { break }
            if let v = Self.voltage(pv) {
                setVoltage(v)
                sink?.value("voltage", String(format: "%.1f", v))
                lowest = min(lowest ?? v, v)
                // Two readings in a row at 13 V or more: the alternator charges, from the first of them on.
                chargeRun = v >= 13.0 ? chargeRun + 1 : 0
                if chargeRun == 1 { chargeFirst = link.now() }
                if chargeRun == 2 && chargingAt == nil { chargingAt = chargeFirst }
            }
            let counted = countSuffixKnown ? countSuffixOK : true
            let (r, p) = await exec("010C" + (counted ? "1" : ""), ecu: .engine, record: "010C")
            if r.status == .disconnected { break }
            if !countSuffixKnown, case .error(let e) = p.status, e == "?" {
                countSuffixOK = false
                countSuffixKnown = true
                continue
            }
            var now = link.now()
            if case .positive(let m) = Interpret.outcome(p, rx: ECU.engine.rx, ext: nil, request: [0x01, 0x0C]),
               let d = Mode01.parse(m)[0x0C], let rpm = Dash.rpm(d) {
                if !countSuffixKnown {
                    countSuffixOK = true
                    countSuffixKnown = true
                }
                answered = true
                rpmReadings.append((now, rpm))
                state.rpm = Reading(value: rpm, at: now)
                state.lastVehicleData = now
                sink?.value("rpm", String(format: "%.0f", rpm))
                if first == nil { first = rpm }
                if rpm >= 500 {
                    if ranAt == nil { ranAt = now }
                    if now - ranAt! >= Self.captureTail { break }
                } else {
                    ranAt = nil
                    if rpm >= 30 {
                        cranked.append(rpm)
                        if crankSeenAt == nil { crankSeenAt = now }
                    }
                }
                if injection && round % 2 == 0 {
                    let count = countSuffixOK ? injectionFrames.flatMap { (1...15).contains($0) ? String($0, radix: 16).uppercased() : nil } : nil
                    let (ri, pi) = await exec(injectionCommand + (count ?? ""), ecu: .engine, record: injectionCommand)
                    if ri.status == .disconnected { break }
                    switch Interpret.outcome(pi, rx: ECU.engine.rx, ext: nil, request: injectionRequest) {
                    case .positive:
                        injectionMisses = 0
                        if let sh = ISOTP.shape(pi.frames, from: ECU.engine.rx, ext: nil) { injectionFrames = sh.needed }
                    case .negative:
                        injection = false
                    default:
                        injectionFrames = nil
                        injectionMisses += 1
                        if injectionMisses >= 2 { injection = false }
                    }
                    now = link.now()
                }
            }
            publish()
            let turning = !cranked.isEmpty || crankDipAt != nil
            if answered {
                // Ignition on, nothing turning, no dip in the voltage: not a start (yet).
                if ranAt == nil && !turning && now - t0 >= 1 { break }
                // The voltage dipped but the engine does not turn: something else drew the current.
                if ranAt == nil && cranked.isEmpty, let d = crankDipAt, now - d >= 3 { break }
            } else {
                // No answer and no dip: a door or the lights, not the starter.
                if !turning && now - t0 >= 1.5 { break }
                // No answer, but the alternator charges: the engine has caught.
                if let c = chargingAt, now - c >= 0.5 { break }
            }
        }
        // The starter was first seen either as a dip in the voltage (at most 15 s before) or as a cranking speed.
        let dip = crankDipAt.flatMap { t0 - $0 <= 15 ? $0 : nil }
        let began = [dip, crankSeenAt].compactMap { $0 }.min()
        let low = [lowest, dip != nil ? crankLowest : nil].compactMap { $0 }.min()
        var tail = ""
        if !cranked.isEmpty {
            let mid = cranked.sorted()[cranked.count / 2]
            tail += String(format: ", cranking at about %.0f rpm (%d readings)", mid, cranked.count)
        }
        if let l = low { tail += String(format: ", lowest voltage %.1f V", l) }
        if let r = restVoltage, dip != nil { tail += String(format: ", before the start %.1f V", r) }
        // The verdict (`StartVerdict`) goes at the end of the line, and the start into the log (`StartLog`).
        let verdict = StartVerdict.judge(began: began, readings: rpmReadings)
        let judged = verdict.lineSuffix
        var what: String?
        if let ran = ranAt {
            if let b = began {
                event(String(format: "Engine start: caught after cranking about %.1f s (from the first voltage dip or cranking speed)", max(0, ran - b)) + tail + judged)
                what = "caught"
            } else {
                event(String(format: "Engine start: already running when the car began to answer (%.0f rpm)", first ?? 0) + tail + judged)
                what = "found running"
            }
        } else if answered, cranked.isEmpty, dip != nil {
            event("Engine start: the voltage dipped but the engine did not turn" + tail + judged)
            what = "did not turn"
        } else if answered, let b = began {
            event(String(format: "Engine start: cranked for %.1f s and has not caught", link.now() - b) + tail + judged)
            what = "not caught"
        } else if !answered, let d = dip {
            if let c = chargingAt {
                event(String(format: "Engine start: voltage dip lasted about %.1f s, then back to 13 V or more (engine caught); the engine computer did not answer meanwhile, so there is no rpm", max(0, c - d)) + tail + judged)
                what = "caught, no rpm"
            } else {
                event(String(format: "Engine start: for %.1f s after the voltage dip the engine computer did not answer, and the voltage did not get back to 13 V", link.now() - d) + tail + judged)
                what = "no answer"
            }
        }
        var loggedAt: Date?
        if let what = what {
            let at = Date(timeIntervalSince1970: FuelEconomy.wallClock() - max(0, link.now() - (began ?? link.now())))
            startLog.add(StartLog.entry(at: at, what: what, verdict: verdict, crankingRpm: cranked.isEmpty ? nil : cranked.sorted()[cranked.count / 2],
                                        voltageBefore: dip != nil ? restVoltage : nil, voltageLowest: low, rpmReadings: rpmReadings.count))
            store?.saveStartLog(startLog)
            loggedAt = at
        }
        restVoltage = nil
        crankDipAt = nil
        crankLowest = nil
        standingLevel = nil
        prevStanding = nil
        watchRing.removeAll()
        captureEnded = link.now()
        captureSawRunning = ranAt != nil || (!answered && chargingAt != nil)
        // The engine was seen starting (not merely found running when the car began to answer): the car's
        // misfire counters are at 0 again.
        if ranAt != nil ? (began != nil || !atFirstAnswer) : (!answered && chargingAt != nil && dip != nil) {
            let caught = FuelEconomy.wallClock() - max(0, link.now() - (ranAt ?? chargingAt ?? link.now()))
            engineStartWall = caught
            if let old = misfires.engineStarted(at: caught) { sink?.event(MisfireLog.summary(old, drive: "previous drive")) }
            saveMisfires()
            // The engine computer's own record of this start, once it surely holds it (`startBlockAfter`).
            startBlockDue = (ranAt ?? chargingAt ?? link.now()) + Self.startBlockAfter
            startBlockFor = loggedAt
        } else {
            // Found running (when it was started: the run time will tell), or not running.
            engineStartWall = nil
            startBlockDue = nil
        }
        misfireHeldSince = nil
        return answered
    }

    /// 7E0 21 37 is read this long after the engine has caught (500 rpm). In the recordings that read it
    /// (20 starts) it held the start's coolant and intake temperature and engine-off time at
    /// every read after a start, the earliest 6.8 s after it; nothing is known of the first seconds.
    static let startBlockAfter = 10.0

    /// The engine computer's record of the start (7E0 21 37: the engine-off time before it, the coolant and the
    /// intake air temperature at it), read once per start outside the plan's rounds. Goes into the start log and
    /// one line of the recording. A car that refuses it is not asked again on this connection; no answer: skipped.
    func readStartBlock() async {
        startBlockDue = nil
        guard !startBlockRefused, let forStart = startBlockFor, await setHeader(.engine) else { return }
        let (r, p) = await exec("2137", ecu: .engine, record: "2137")
        guard r.status == .ok else { return }
        switch Interpret.outcome(p, rx: ECU.engine.rx, ext: nil, request: [0x21, 0x37]) {
        case .positive(let m):
            guard let b = StartBlock(m) else { return }
            sink?.event(b.line)
            if startLog.engineComputer(b, forStartAt: forStart) { store?.saveStartLog(startLog) }
        case .negative:
            startBlockRefused = true
        default:
            break
        }
    }

    /// Ignition on, engine standing: the adapter's voltage between two reads of the plan, so the starter's first
    /// dip is seen within a tenth of a second or so. True when it was seen (the reads then make way for the
    /// record of the start).
    func starterSeenBetweenReads() async -> Bool {
        guard sawStill, engineStopped(link.now()) else { return false }
        if link.now() - lastStandingVoltage >= Self.watchInterval { await watchVoltage() }
        return crankDipAt != nil
    }

    /// Between the reads at the start of a session and of a recording (bitmaps, VIN, trouble codes: a few
    /// seconds in all): with the ignition on and the engine standing the voltage is watched here too, and the
    /// starter's run is recorded the moment it begins.
    func watchDuringSetup() async {
        let now = link.now()
        guard let r = state.rpm, r.value < 30, now - r.at < 15 else { return }
        if now - lastStandingVoltage >= Self.watchInterval { await watchVoltage() }
        if crankDipAt != nil { await captureStart() }
    }

    /// Engine running = a recent rpm reading above cranking speed.
    func engineRunning(_ now: Double) -> Bool {
        guard let r = state.rpm, now - r.at < 3 else { return false }
        return r.value > 400
    }
}
