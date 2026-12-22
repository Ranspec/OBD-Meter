import Foundation

/// What an answer from the car means: the dashboard's values, the decoded lines of the recording, the gear and
/// where it comes from, and the fuel accounting's events.
extension VehicleEngine {
    func handle(_ it: PollItem, _ o: ReplyOutcome, _ sched: Scheduler) {
        let now = link.now()
        if it.id == combinedItemID { combinedOutcome(it, o, sched, now) }
        if it.id == gearItemID {
            switch o {
            case .positive:
                gearBlockOK = true
                gearBlockMisses = 0
            case .negative(let c) where c == 0x11 || c == 0x12 || c == 0x31:
                gearBlockMisses += 1
            case .noData:
                if let r = state.rpm, now - r.at < 2 { gearBlockMisses += 1 }
            default:
                break
            }
            if gearBlockMisses >= 3 && gearBlockOK != true {
                gearBlockOK = false
                sched.disableRealtime(it.id)
                if gear22OK == false {
                    estimateGear(sched, "the car does not answer \(it.ecu.key) 21 85")
                } else {
                    event("The car does not answer \(it.ecu.key) 21 85, gear read from 7E0 21 22 only")
                }
            }
        }
        if it.id == gear22ItemID {
            switch o {
            case .positive:
                gear22OK = true
                gear22Misses = 0
            case .negative(let c) where c == 0x11 || c == 0x12 || c == 0x31:
                gear22Misses += 1
            case .noData:
                if let r = state.rpm, now - r.at < 2 { gear22Misses += 1 }
            default:
                break
            }
            if gear22Misses >= 3 && gear22OK != true {
                gear22OK = false
                sched.disableRealtime(it.id)
                if gearBlockOK == false {
                    estimateGear(sched, "the car does not answer 7E0 21 22 and 21 85")
                } else {
                    if let g = gearItemID { sched.setStride(g, PollItem.realtimeStride) }
                    event("The car does not answer 7E0 21 22, gear now read from 21 85 (once a second)")
                }
            }
        }
        if it.tier == .realtime, it.command == PollItem.turbineCommand, case .negative(let c) = o, c == 0x11 || c == 0x12 || c == 0x31 {
            sched.disableRealtime(it.id)
            event("The car does not answer \(it.ecu.key) 21 81 (turbine speed), lock-up only from the 21 85 lock-up bit")
        } else if it.tier == .realtime, it.id != gearItemID, it.id != gear22ItemID, it.id != combinedItemID, case .negative(let c) = o,
                  c == 0x11 || c == 0x12 || c == 0x31 {
            rtRefusals[it.id, default: 0] += 1
            if rtRefusals[it.id] == 3 {
                sched.disableRealtime(it.id)
                event("The car does not answer \(it.ecu.key) \(it.command), not read again this session")
            }
        }
        if it.tier == .realtime, o.isPositive, PlanBuilder.studying.contains(where: { $0.ecu == it.ecu && $0.command == it.command }) {
            studyAnswered.insert(it.id)
        }
        if it.tier == .realtime, case .noData = o, let r = state.rpm, now - r.at < 2, !studyAnswered.contains(it.id),
           PlanBuilder.studying.contains(where: { $0.ecu == it.ecu && $0.command == it.command }) {
            rtRefusals[it.id, default: 0] += 1
            if rtRefusals[it.id] == 3 {
                sched.disableRealtime(it.id)
                event("The car does not answer \(it.ecu.key) \(it.command), not read again this session")
            }
        }
        if let pids = it.mode01PIDs, pids.count > 1, it.tier != .realtime, case .negative = o {
            sched.split(it.id, now: now)
            sink?.event("\(it.command) cannot read several PIDs at once: split into single reads")
        }
        guard case .positive(let m) = o, let sid = m.first else { return }
        state.lastVehicleData = now
        adapterFailures = 0
        if sid == 0x41 {
            let vals = Mode01.parse(m)
            if let d = vals[0x0C], let v = Dash.rpm(d) {
                state.rpm = Reading(value: v, at: now)
                sink?.value("rpm", String(format: "%.0f", v))
                if it.ecu == .engine { economy.rpm(v, at: now) }
            }
            if let d = vals[0x0D], let v = Dash.speed(d) {
                state.speed = Reading(value: v, at: now)
                sink?.value("speed", String(format: "%.0f", v))
                let events = economy.speed(v, at: now)
                if !events.isEmpty { logEconomy(events, save: true) }
                updateMode(now, sched)
            }
            if it.ecu == .engine, let d = vals[0x04], let a = d.first {
                engineLoad = Reading(value: Double(a) * 100 / 255, at: now)
            }
            if it.ecu == .engine, let a = vals[0x03]?.first { fuelStatus = Reading(value: Double(a), at: now) }
            if it.ecu == .engine, let d = vals[0x10], d.count == 2 {
                let maf = Double(Int(d[0]) * 256 + Int(d[1])) / 100
                let status = vals[0x03]?.first.map(Int.init)
                let load = engineLoad.flatMap { now - $0.at < 3 ? $0.value : nil }
                let lph = FuelEconomy.litresPerHour(maf: maf, status: status, load: load)
                sink?.value("maf_lph", String(format: "%.2f", lph))
                // Without the injection block every second (the car does not answer it, or the full plan):
                // the air flow, scaled to what the injection volume gives on this car.
                if !injectionPrimary || now - lastInjection > 5 {
                    let scaled = lph * FuelEconomy.mafFactor
                    economy.flow(scaled, at: now)
                    sink?.value("fuel_lph", String(format: "%.2f", scaled))
                }
                updateFuelState()
                if now - lastEconomySave >= 60 { logEconomy([], save: false) }
            }
            if let d = vals[0x05], let v = Dash.temp(d) {
                state.coolant = Reading(value: v, at: now)
                sink?.value("coolant", String(format: "%.0f", v))
            }
            if let d = vals[0x01], let a = d.first {
                state.mil = a & 0x80 != 0
                state.dtcCount = Int(a & 0x7F)
                sink?.value("mil", "\(state.mil == true ? 1 : 0)/\(a & 0x7F)")
            }
            if it.ecu == .engine, let d = vals[0x31], d.count == 2 {
                sink?.value("dist_km", "\(Int(d[0]) * 256 + Int(d[1]))")
            }
            // Fuel trims (short / long term, bank 1 then bank 2, %) and the lambda the two air-fuel sensors
            // read: only recorded. Negative trim or lambda below 1 = rich.
            if it.ecu == .engine, vals[0x06] != nil || vals[0x07] != nil || vals[0x08] != nil || vals[0x09] != nil {
                let t = [0x06, 0x07, 0x08, 0x09].map { (pid: UInt8) -> String in
                    vals[pid]?.first.map { String(format: "%+.1f", (Double($0) - 128) * 100 / 128) } ?? ""
                }
                sink?.value("fuel_trim", t.joined(separator: "/"))
            }
            if it.ecu == .engine, vals[0x34] != nil || vals[0x38] != nil {
                let l = [0x34, 0x38].map { (pid: UInt8) -> String in
                    vals[pid].flatMap { $0.count >= 2 ? String(format: "%.3f", Double(Int($0[0]) * 256 + Int($0[1])) * 2 / 65536) : nil } ?? ""
                }
                sink?.value("lambda", l.joined(separator: "/"))
            }
            // How far the engine computer opens the canister purge valve (01 2E, % of the time): only recorded.
            // A rich mixture while this is 0 means fuel vapour reaches the intake with the valve shut.
            if it.ecu == .engine, let a = vals[Catalog.purgePID]?.first {
                sink?.value("purge", String(format: "%.1f", Double(a) * 100 / 255))
            }
            // The voltage the engine computer measures (01 42, mV): only recorded, to compare with the adapter's.
            if it.ecu == .engine, let d = vals[0x42], d.count == 2 {
                sink?.value("ecu_voltage", String(format: "%.2f", Double(Int(d[0]) * 256 + Int(d[1])) / 1000))
            }
            // How long the engine has been running (01 1F, s; 0 while it stands): when it was started.
            if it.ecu == .engine, let d = vals[Catalog.runTimePID], d.count == 2 {
                let s = Int(d[0]) * 256 + Int(d[1])
                sink?.value("run_time", "\(s)")
                engineRunTime(Double(s), sched)
            }
            if vals[0x0C] != nil || vals[0x0D] != nil { updateGear(now) }
            return
        }
        // Misfire counters (service 06, one monitor per cylinder): records of 9 bytes — monitor, test, unit, value,
        // lowest and highest allowed. Only recorded: "cylinder:test=count,…" (cylinder 0 = all of them).
        if sid == 0x46, it.ecu == .engine, m.count >= 10, Catalog.misfireMIDs.contains(m[1]) {
            var parts: [String] = []
            var thisDrive: Int?
            var i = 1
            while i + 9 <= m.count {
                let n = Int(m[i + 3]) * 256 + Int(m[i + 4])
                parts.append(Hex.h2(m[i + 1]) + "=\(n)")
                if m[i + 1] == Catalog.misfireDriveTID { thisDrive = n }
                i += 9
            }
            let cylinder = Int(m[1]) - Int(Catalog.misfireAllMID)
            sink?.value("misfire", "\(cylinder):" + parts.joined(separator: ","))
            if let n = thisDrive { countMisfires(cylinder: cylinder, count: n, sched) }
            return
        }
        let data = Array(m.dropFirst(1 + Interpret.echoLength(sid &- 0x40)))
        switch (it.ecu.tx, it.command) {
        case (0x7E0, "2122") where it.id == gear22ItemID:
            if let g = Dash.gear22(data) {
                gearNum = g
                gear22At = now
            }
            updateGear(now)
        case (_, "2185") where it.id == gearItemID:
            // The fallback while 21 22 gives the gear: the two are read half a second apart, and showing
            // both would flip the figure back and forth at every shift.
            if now - gear22At > 3 { gearNum = Dash.gear(data) }
            lockupFlag = Dash.lockup(data) == true
            setLockup(lockupFlag || lockupDetector.locked)
            updateGear(now)
        case (0x7E1, "2181") where it.ecu.ext == nil:
            if let turbine = Dash.turbineSpeed(data) {
                let rpm = state.rpm.flatMap { now - $0.at < 1.2 ? $0.value : nil }
                let spd = state.speed.flatMap { now - $0.at < 1.2 ? $0.value : nil }
                let locked = lockupDetector.update(turbine: turbine, engineRPM: rpm, speed: spd, gear: gearNum)
                if let sl = lockupDetector.slip { sink?.value("slip", String(format: "%.0f", sl)) }
                setLockup(lockupFlag || locked)
            }
        case (0x7E0, "2125") where it.ecu.ext == nil:
            shiftBlock(data, now, sched)
        case (0x7E0, PlanBuilder.combinedCommand) where it.ecu.ext == nil:
            // Both blocks in one answer: the same as the two read on their own, in the same order.
            if let parts = Dash.splitCombined(data) {
                injectionBlock(parts.injection, now)
                shiftBlock(parts.shift, now, sched)
            }
        case (0x7E0, "2128") where it.ecu.ext == nil:
            if let km = Dash.odometer(data), km > 0 {
                sink?.value("odometer_km", String(format: "%.0f", km))
                logEconomy(economy.odometer(km), save: false)
            }
        case (0x7E1, "2182") where it.ecu.ext == nil:
            if let v = Dash.atfTemp(data) {
                state.atf = Reading(value: v, at: now)
                sink?.value("atf_temp", String(format: "%.2f", v))
            }
        case (0x7E0, "213C") where it.ecu.ext == nil:
            injectionBlock(data, now)
        case (0x7C0, "2129") where it.ecu.ext == nil:
            if let raw = data.first { sink?.value("panel_fuel", String(format: "%.1f", Double(raw) / 2)) }
        case (0x7C0, "21C4") where it.ecu.ext == nil:
            // The float / sender (raw; larger = less fuel, 10–13 at its top stop): the tank level in P mode.
            if let raw = data.first {
                sink?.value("c4", "\(raw)")
                let events = economy.sender(c4: Int(raw), at: now)
                if events.isEmpty { updateFuelState() } else { logEconomy(events, save: true) }
                checkParkDone()
            }
        case (0x7B0, "2147") where it.ecu.ext == nil:
            if let g = Dash.tilt(data) {
                sink?.value("tilt", String(format: "%+.2f/%+.2f", g.lat, g.lon))
                economy.tilt(lat: g.lat, lon: g.lon, fine: false, at: now)
                updateFuelState()
                checkParkDone()
            }
        case (0x7B0, "2105") where it.ecu.ext == nil:
            // The same tilt in finer steps: what the fuel level uses.
            if let g = Dash.fineTilt(data) {
                sink?.value("tilt_fine", String(format: "%+.3f/%+.3f", g.lat, g.lon))
                economy.tilt(lat: g.lat, lon: g.lon, fine: true, at: now)
                updateFuelState()
                checkParkDone()
            }
        case (0x7C0, "2164") where it.ecu.ext == nil:
            if let v = Dash.outsideTemp(data) { sink?.value("outside_temp", String(format: "%.1f", v)) }
        default:
            break
        }
    }

    /// Injection volume × rpm = fuel flow. The rpm is from the request just before it in the same turn.
    private func injectionBlock(_ data: [UInt8], _ now: Double) {
        if injectionPrimary, let ml = Dash.injection(data), let rpm = state.rpm, now - rpm.at < 1.5 {
            let status = fuelStatus.flatMap { now - $0.at < 3 ? Int($0.value) : nil }
            let load = engineLoad.flatMap { now - $0.at < 3 ? $0.value : nil }
            let lph = FuelEconomy.litresPerHour(injected: ml, rpm: rpm.value, status: status, load: load)
            lastInjection = now
            economy.flow(lph, at: now)
            sink?.value("fuel_lph", String(format: "%.2f", lph))
            updateFuelState()
        }
    }

    private func shiftBlock(_ data: [UInt8], _ now: Double, _ sched: Scheduler) {
        if let s = Dash.shift(data) {
            shift = s
            shiftAt = now
        }
        updateGear(now)
        updateMode(now, sched)
    }

    /// The combined request (21 3C 25): three answers in a row cut short, empty or refused, while the engine computer
    /// answers the rest of the turn (an rpm reading from just before), and the two blocks are read on their own for
    /// the rest of the session. A whole answer resets the count.
    private func combinedOutcome(_ it: PollItem, _ o: ReplyOutcome, _ sched: Scheduler, _ now: Double) {
        var whole = false
        if case .positive(let m) = o, m.count > 2 { whole = Dash.splitCombined(Array(m.dropFirst(2))) != nil }
        if whole {
            combinedFails = 0
            return
        }
        guard let r = state.rpm, now - r.at < 0.4 else { return }      // the rpm request of the same turn answered
        combinedFails += 1
        guard combinedFails >= 3 else { return }
        sched.disableRealtime(it.id)
        let what: String
        switch o {
        case .negative(let c): what = "negative answer 7F 21 " + Hex.h2(c)
        case .noData: what = "no answer"
        case .error(let e) where e == "incomplete": what = "incomplete answer"
        default: what = "wrong answer"
        }
        event("7E0 21 3C 25 (injection and gear, combined read): \(what) 3 times in a row; back to reading 21 3C and 21 25 separately for this connection")
    }

    /// The stop in P has read enough for the fuel level: the P turns grey (`DashState.parkDone`), and the state
    /// with the stop in it is saved then (it is saved once a minute anyway).
    func checkParkDone() {
        guard pMode, !modeLoose, !state.parkDone, economy.level.readEnough else { return }
        state.parkDone = true
        saveEconomy()
        publish(force: true)
    }

    /// Neither 21 22 nor 21 85: the gear is estimated from rpm ÷ speed, read twice a second (no header switch).
    private func estimateGear(_ sched: Scheduler, _ why: String) {
        sched.everyRealtimeTurn(["010C0D", "010C", "010D"])
        state.gearDerived = true
        event(why + ", gear now estimated from rpm÷road speed")
    }

    func updateGear(_ now: Double) {
        var rpm: Double?
        var spd: Double?
        if let r = state.rpm, now - r.at < 2 { rpm = r.value }
        if let s = state.speed, now - s.at < 2 { spd = s.value }
        if let r = rpm, let s = spd { gearEstimator.observe(rpm: r, speed: s) }
        var text = shift
        var derived = false
        // Without the selector (P/R/N/D) a number alone is shown only once it is clear the car does not
        // answer 21 25 (the transmission reports gear 1 while parked).
        let noSelector = shift == nil && now - sessionStart > 5
        let forward = noSelector || shift == "D" || shift == "S"
        if forward {
            if gearBlockOK == true || gear22OK == true, let g = gearNum, (1...6).contains(g) {
                text = (shift ?? "") + "\(g)"
            } else if gearBlockOK == false, gear22OK == false, let r = rpm, let s = spd,
                      let g = gearEstimator.estimate(rpm: r, speed: s) {
                text = (shift ?? "") + "\(g)"
                derived = true
            }
        }
        if text != state.gearText { sink?.value("gear", text ?? "") }
        state.gearText = text
        state.selector = shift
        state.gearNumber = text.flatMap { $0.last?.wholeNumberValue }
        state.gearDerived = derived
        state.gearAt = now
    }

    func updateMode(_ now: Double, _ sched: Scheduler) {
        let spd = state.speed.flatMap { now - $0.at < 3 ? $0.value : nil }
        var park: Bool?
        var loose = false
        if now - shiftAt < 5, let s = shift {
            park = s == "P" && (spd ?? 0) == 0
        } else if now - modeStart > 5, let v = spd {
            park = v == 0
            loose = true
        }
        guard let p = park else { return }
        if !p || loose {
            pModeSince = nil
        } else if pModeSince == nil {
            pModeSince = now
        }
        // Driving off: the next stop in P starts coloured again.
        if !p && state.parkDone {
            state.parkDone = false
            publish(force: true)
        }
        pMode = p
        modeLoose = loose
        sched.setStanding(p)
        let events = economy.parked(p, loose: loose, at: now)
        if !events.isEmpty { logEconomy(events, save: true) }
    }

    func economySessionStarted() {
        let events = economy.sessionStarted(at: link.now())
        lockupDetector = LockupDetector()
        lockupFlag = false
        logEconomy(events, save: true)
    }

    func setLockup(_ v: Bool) {
        if state.lockup != v { sink?.value("lockup", v ? "1" : "0") }
        state.lockup = v
    }

    func updateFuelState() {
        let now = link.now()
        state.fuel = economy.level.display.map { Reading(value: $0, at: now) }
        state.rangeL100 = economy.rangeL100(litres: economy.level.litres)
        if let x = economy.level.litres, abs(x - loggedLevel) >= 0.05 {
            loggedLevel = x
            sink?.value("fuel_est", String(format: "%.2f", x))
        }
        state.tripL100 = economy.tripL100
        state.economy = economy.average
        state.economyKm = economy.windowKm
        state.lastFill = economy.fills.last
        markEconomyUnsaved()
    }

    func saveEconomy() {
        lastEconomySave = link.now()
        store?.saveEconomy(economy)
        markEconomySaved()
    }

    /// Writes what the fuel accounting did into the recording and saves its state
    /// (on every event, otherwise once a minute).
    func logEconomy(_ events: [FuelEconomy.Event], save: Bool) {
        for e in events {
            switch e {
            case .chunk(let km, let l):
                sink?.event(String(format: "Consumption: this stretch of %.0f km used %.2f L (%.1f L/100km); App total %.0f km, %@",
                                   km, l, l / km * 100, economy.windowKm,
                                   economy.average.map { String(format: "long-term %.1f L/100km", $0) }
                                       ?? String(format: "under %.0f km, long-term taken as %.0f for now", FuelEconomy.minKm, FuelEconomy.defaultL100)))
            case .rejected(let km, let l):
                sink?.event(String(format: "Consumption: this stretch of %.0f km came out at %.2f L, implausible, not counted", km, l))
            case .refuel(let f):
                sink?.event(Self.refuelText(f))
            case .stop(let o):
                sink?.event(Self.stopText(o))
            case .unseenDriving(let km, let l):
                sink?.event(String(format: "The car drove %.0f km without the app; at %.1f L/100km that is about %.1f L", km, economy.litresPer100, l))
            }
        }
        updateFuelState()
        if save || !events.isEmpty || link.now() - lastEconomySave >= 60 { saveEconomy() }
    }

    static func refuelText(_ f: FuelEconomy.Fill) -> String {
        var s = String(format: "Refuel detected: level %@ → %.1f L (%@)",
                       f.from.map { String(format: "%.1f", $0) } ?? "unknown", f.to,
                       f.full ? "float reading (C4) at its top stop, taken as full" : "from the float reading (C4)")
        if let o = f.odometer { s += String(format: ", odometer %.0f km", o) }
        return s + String(format: ", fuel burned so far %.2f L", f.burned)
    }

    /// One stop's observation of the float / sender (C4), for the recording.
    static func stopText(_ o: FuelLevel.Observation) -> String {
        let what: String
        switch o.kind {
        case .first: what = "first level found"
        case .assumedFull: what = "level unknown before, float reading (C4) at its top stop: taken as full"
        case .updated: what = "used as a correction"
        case .same: what = "same place and same reading as before the ignition was switched off: not counted twice"
        case .outlier: what = "too far from the estimate, only once so far: not used yet"
        case .reset: what = "three stops in a row below the estimate and agreeing: estimate moved to the float reading (C4)"
        case .outOfRange: what = "outside the calibrated float reading (C4) range, or tilted too far: only recorded"
        case .pinned: what = "float reading (C4) at its top stop, and so is the estimate"
        case .held: what = "float reading (C4) at its top stop but the estimate is lower: raised to the least that stop stands for"
        case .refuelFull: what = "float reading (C4) at its top stop, 10 L or more above the estimate: refuelled, taken as full"
        case .refuelPartial: what = "reads 10 L or more above the estimate: refuelled"
        case .refuelAgreed: what = "three stops in a row above the estimate and agreeing: refuelled"
        }
        func l(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "—" }
        var s = String(format: "Stop observation%@: float reading (C4) raw mean %.1f, voltage %.2f V, corrected to 13.5 V %.1f (%d readings, engine running), lateral %+.3f g fore-aft %+.3f g → %@ L; estimate %@ → %@ L (%@)",
                       o.restored ? " (the stop before the app was stopped, written afterwards)" : "", o.c4, o.volts, o.corrected, o.readings, o.lat, o.lon,
                       l(o.observed), l(o.before), l(o.after), what)
        // The size of the top of the tank, measured: litres used between the fill and the float coming off its stop.
        if let to = o.topTo {
            s += String(format: ". Float reading (C4) came off its top stop: %@–%.1f L used since the fill", o.topFrom.map { String(format: "%.1f", $0) } ?? "0", to)
        }
        return s
    }
}
