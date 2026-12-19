import Foundation

let dailyBusyLimit = 0.55

func dailyTests() async {
    section("Daily plan (virtual 10 minutes, command times as measured on the car; 340–365 s ignition off, refuelled to click-off meanwhile)")
    // Turns are 0.5 s. Both modes: rpm/speed/…, and the injection block with P/R/N/D (one request, 21 3C 25) on
    // every turn. Driving (also standing in D): the gear once a second. P mode: the float / sender C4 and the tilt
    // 21 05 once a second, the adapter's voltage every 2 s.
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let link = SimLink()
        link.emu.engineOff = { $0 >= 340 && $0 < 365 }
        link.emu.refuel = (at: 350, to: 70)
        // Cylinder 3 misfired seven times in the first drive (A1: the count for all cylinders together). Like the
        // real car, the counters are at 0 again once the engine has been started anew (365 s).
        link.emu.misfireCount = { mid, t in (mid == 0xA1 || mid == 0xA4) && t < 365 ? 7 : 0 }
        let store = RecordingStore(documents: tmp.appendingPathComponent("df"), support: tmp.appendingPathComponent("sf"))
        let engine = VehicleEngine(link: link, store: store)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 600
        var shownFuel: [(t: Double, shown: Double, tank: Double)] = []
        var gearShown: [(t: Double, text: String?, derived: Bool)] = []
        engine.onState = { st in
            let t = link.clock.t
            if let f = st.fuel?.value { shownFuel.append((t, f, link.emu.tank(at: t))) }
            gearShown.append((t, st.gearText, st.gearDerived))
        }
        await engine.runForever()
        let fuelCmd = PlanBuilder.mode01Command(Catalog.fuelFocusPIDs)
        let dashCmd = PlanBuilder.mode01Command(Catalog.fuelFocusDashPIDs)
        let mixCmd = PlanBuilder.mode01Command(Catalog.mixturePIDs)
        // The emulator's 3-minute loop: in P for the first 20 s and the last 10 s, standing in D 20–25 s and
        // 160–170 s, moving in between.
        func loopTime(_ t: Double) -> Double { t.truncatingRemainder(dividingBy: 180) }
        let online = { (t: Double) in t >= 20 && (t < 334 || t > 375) }
        let moving = { (t: Double) in online(t) && loopTime(t) > 29 && loopTime(t) < 158 }
        let pMode = { (t: Double) in online(t) && (loopTime(t) > 171.5 || loopTime(t) < 19) }
        let driving = { (t: Double) in online(t) && loopTime(t) > 21 && loopTime(t) < 169.5 }
        func gaps(_ ecu: String, _ cmd: String, _ when: (Double) -> Bool) -> [Double] {
            let ts = sink.raws.filter { $0.ecu == ecu && $0.cmd == cmd }.map(\.t)
            return zip(ts.dropFirst(), ts).filter { when($0.0) && when($0.1) }.map { $0 - $1 }.filter { $0 < 45 }
        }
        func count(_ ecu: String, _ cmd: String, _ when: (Double) -> Bool) -> Int {
            sink.raws.filter { $0.ecu == ecu && $0.cmd == cmd && when($0.t) }.count
        }
        if ProcessInfo.processInfo.environment["BW_TABLE"] != nil {
            print("    " + sink.raws.filter { $0.t > 156 && $0.t < 176 }.map { "\(f1($0.t)) \($0.ecu) \($0.cmd)" }.joined(separator: "\n    "))
        }
        let expected: [(String, String, String, (Double) -> Bool, Double)] = [
            ("7E0", fuelCmd, "rpm/speed/fuel system status/air flow/load (moving)", driving, 0.5),
            ("7E0", fuelCmd, "rpm/speed/fuel system status/air flow/load (P)", pMode, 0.5),
            ("7E0", "213C25", "injection + P/R/N/D, combined read (moving)", driving, 0.5), ("7E0", "213C25", "injection + P/R/N/D, combined read (P)", pMode, 0.5),
            ("7E0", "2122", "gear (engine computer, moving)", driving, 1),
            ("7E1", "2185", "transmission gear block (fallback, moving)", driving, 2), ("7E1", "2181", "turbine speed (moving)", driving, 2),
            ("7C0", "21C4", "float reading C4 (P)", pMode, 1), ("7B0", "2105", "tilt 21 05 (P)", pMode, 1),
            ("7C0", "21C6", "21 C6 (research, P)", pMode, 2), ("7C0", "2129", "panel fuel reading (recorded only, P)", pMode, 5),
            ("7E0", mixCmd, "fuel trims / lambda (recorded only)", online, 2),
            ("7E0", "012E", "purge valve duty (recorded only)", online, 2),
            ("7E0", dashCmd, "coolant/intake temperature/MIL", online, 30), ("7E1", "2182", "ATF", online, 30), ("ELM", "ATRV", "voltage (moving)", moving, 30), ("ELM", "ATRV", "voltage (P)", pMode, 2),
            ("7E0", "2128", "odometer", online, 30), ("7E0", "2151", "outside temperature / trip distance (21 51)", online, 30),
            ("7E0", "2152", "21 52 (recorded only)", online, 30),
        ]
        for (ecu, cmd, label, when, period) in expected {
            let g = gaps(ecu, cmd, when)
            // The meter and the ABS are read at the end of one turn and the start of the next (each turn starts with
            // the ECU the last one ended on): their intervals may alternate around 1 s, so the mean is what counts.
            let alternating = cmd == "21C4" || cmd == "2105"
            let m = alternating ? (g.isEmpty ? nil : g.reduce(0, +) / Double(g.count)) : median(g)
            print("  \(label) (\(ecu) \(cmd)) interval \(alternating ? "mean" : "median") \(f1(m)) s, expected \(f1(period)) s")
            check(m != nil && m! <= period * 1.15 && m! >= period * 0.85, "\(label) every \(period) s (got \(f1(m)))")
            if alternating {
                print("    \(cmd) shortest interval \(f1(g.min())) s, longest \(f1(g.max())) s")
                if ProcessInfo.processInfo.environment["FLOAT_GAPS"] != nil {
                    let ts = sink.raws.filter { $0.ecu == ecu && $0.cmd == cmd }.map(\.t)
                    for (a, b) in zip(ts.dropFirst(), ts) where when(a) && when(b) && (a - b < 0.45 || a - b > 1.55) && a - b < 45 {
                        print("    interval \(f1(a - b)) s: " + sink.raws.filter { $0.t >= b - 0.05 && $0.t <= a + 0.05 }.map { "\(f1($0.t)) \($0.ecu) \($0.cmd)" }.joined(separator: " | "))
                    }
                }
                // (FLOAT_GAPS=1 prints what was read around an interval far from 1 s.)
                check((g.min() ?? 0) > 0.3 && (g.max() ?? 9) < 1.8, "\(cmd) intervals between 0.3 and 1.8 s")
            }
        }
        // P mode: the float and the tilt; driving (standing in D too): the gear. Never the other way round.
        let meterDriving = sink.raws.filter { driving($0.t) && ($0.ecu == "7B0" || ($0.ecu == "7C0" && $0.cmd != "2164")) }.count
        let gearInP = count("7E1", "2185", pMode) + count("7E1", "2181", pMode) + count("7E0", "2122", pMode)
        let dStand = { (t: Double) in online(t) && ((loopTime(t) > 161 && loopTime(t) < 169.5) || (loopTime(t) > 21 && loopTime(t) < 24.5)) }
        print("  meter/ABS read while moving (stops in D included): \(meterDriving) times, gear read in P: \(gearInP) times (both should be 0); 21 22 read while standing in D: \(count("7E0", "2122", dStand)) times")
        check(meterDriving == 0 && gearInP == 0, "float and tilt only in P mode, gear only in driving mode")
        check(count("7E0", "2122", dStand) >= 10 && count("7C0", "21C4", dStand) == 0, "standing in D is read like driving")
        // One P stretch (170–200 s): C4 and 21 05 once a second from its first turn, 21 47 never (21 05 answers).
        let stop1 = { (t: Double) in t >= 170 && t < 200 }
        let c4s = sink.raws.filter { $0.ecu == "7C0" && $0.cmd == "21C4" && stop1($0.t) }.map(\.t)
        let t05 = sink.raws.filter { $0.ecu == "7B0" && $0.cmd == "2105" && stop1($0.t) }.map(\.t)
        print("  one stretch in P (170–200 s): C4 \(c4s.count) times, the first at \(f1(c4s.first)) s; 21 05 \(t05.count) times; 21 47 over the whole run \(count("7B0", "2147", online)) times")
        check(c4s.count >= 27 && t05.count >= 27 && (c4s.first ?? 99) < 171.5 && count("7B0", "2147", online) == 0,
              "C4 and the tilt every second from the first turn in P; 21 47 not read")
        // The speed is never left unread: twice a second in both modes.
        for (label, when, period) in [("moving", moving, 0.5), ("P", pMode, 0.5)] {
            let g = gaps("7E0", fuelCmd, when)
            let regular = g.filter { $0 >= period * 0.6 && $0 <= period * 1.5 }.count
            let meanGap = g.reduce(0, +) / Double(max(1, g.count))
            print(String(format: "  speed etc. (%@) mean interval %.2f s, %.0f%% within the %.2f–%.2f s range, longest %.2f s", label, meanGap,
                         100 * Double(regular) / Double(max(1, g.count)), period * 0.6, period * 1.5, g.max() ?? 0))
            check(meanGap > period * 0.95 && meanGap < period * 1.12 && Double(regular) >= 0.9 * Double(g.count) && (g.max() ?? 9) < period * 2 + 0.3,
                  "rpm/speed every \(period) s while \(label)")
        }
        // The injection block goes out right after rpm/speed: with the adapter budget there is no idle between them.
        let injections = sink.raws.filter { $0.ecu == "7E0" && $0.cmd == "213C25" && online($0.t) }.map(\.t)
        let injGap = injections.compactMap { t in sink.raws.last { $0.ecu == "7E0" && $0.cmd == fuelCmd && $0.t < t && $0.t > t - 1 }.map { t - $0.t } }
        print("  injection right after rpm: median gap \(f1(median(injGap))) s, longest \(f1(injGap.max())) s")
        check(!injections.isEmpty && injGap.count == injections.count && (median(injGap) ?? 9) < 0.11 && (injGap.max() ?? 9) < 0.3,
              "injection block right after rpm/speed")
        // Header switches (the ECU of two successive bus reads differs): while standing two a second, not four.
        func switches(_ when: (Double) -> Bool) -> Double {
            let bus = sink.raws.filter { $0.ecu != "ELM" && when($0.t) }
            let n = zip(bus.dropFirst(), bus).filter { $0.0.ecu != $0.1.ecu && $0.0.t - $0.1.t < 2 }.count
            let span = Double(Set(bus.map { Int($0.t) }).count)
            return Double(n) / max(1, span)
        }
        print(String(format: "  ECU switches: moving %.2f per s, P %.2f per s", switches(moving), switches(pMode)))
        // (The misfire counters, twelve reads a minute on the engine ECU, add a switch now and then.)
        // Three in P: 7E0 → 7C0 → 7B0 → 7E0.
        check(switches(pMode) < 3.4, "three header switches a second in P mode (each turn starts on the last ECU)")
        check(switches(moving) < 1.3, "one header switch a second while moving (one visit to the transmission ECU every 2 s)")
        check(count("7E0", "2137", online) == 0, "21 37 (the fuel-cut flag) is no longer read")
        // The gear on the screen comes from 21 22: sixth at 100 km/h (80–130 s of the loop), and no flipping back to
        // what 21 85 said half a second earlier.
        let cruise = gearShown.filter { $0.t > 20 && online($0.t) && loopTime($0.t) > 84 && loopTime($0.t) < 128 }
        let shifts = sink.vals.filter { $0.name == "gear" && moving($0.t) && loopTime($0.t) < 80 && $0.t < 180 }.map(\.value)
        print("  gears shown at steady speed: \(Set(cruise.map { $0.text ?? "—" }).sorted().joined(separator: " ")); in the first acceleration \(shifts.joined(separator: " "))")
        check(!cruise.isEmpty && cruise.allSatisfy { $0.text == "D6" && !$0.derived }, "sixth gear shown at 100 km/h, read not estimated")
        check(shifts == ["D1", "D2", "D3", "D4", "D5", "D6"].suffix(shifts.count) && shifts.count >= 5, "each gear once on the way up, in order (got \(shifts))")
        check(engine.gear22OK == true && engine.gearBlockOK == true, "both the engine computer's gear and the transmission's block answer")
        // Nothing else.
        let allowed: Set<String> = Set(expected.map { "\($0.0) \($0.1)" })
            .union(["7B0 2147", "7B0 2105", "7E0 03", "7E0 07", "7E0 0A", "7E1 03", "7E1 07", "7E1 0A"])
            .union((0xA1...0xA7).map { "7E0 06" + Hex.h2(UInt8($0)) })
            .union(["7E0 011F"])                 // the engine's run time, with the misfire counters
            .union(PlanBuilder.studying.map { "\($0.ecu.key) \($0.command)" })     // not understood yet
            .union(["7C0 2164"])                 // the outside temperature as the meter shows it
        let extra = Set(sink.raws.filter { $0.t > 20 && online($0.t) }.map { "\($0.ecu) \($0.cmd)" }).subtracting(allowed)
        print("  reads outside the plan: \(extra.isEmpty ? "none" : extra.sorted().joined(separator: ", "))")
        check(extra.isEmpty, "only the daily plan's data is read")
        let firstAnswer = sink.raws.first { $0.ecu == "7E0" && $0.cmd == "2128" }?.t ?? 0          // the odometer: dashboard data
        let outside = sink.raws.filter { $0.ecu == "7C0" && $0.cmd == "2164" }
        let outsideGaps = zip(outside.dropFirst(), outside).map { $0.t - $1.t }.filter { $0 < 90 }     // not across the engine-off stretch
        let outsideVals = sink.vals.filter { $0.name == "outside_temp" }
        print("  outside temperature from the meter (7C0 2164): first at \(f1(outside.first?.t)) s (odometer first at \(f1(firstAnswer)) s), then median interval \(f1(median(outsideGaps))) s, in all \(outside.count) reads")
        check(outside.first.map { abs($0.t - firstAnswer) < 10 } ?? false, "the meter's outside temperature is read within seconds of the first dashboard data, not up to a minute later")
        check(median(outsideGaps).map { $0 > 54 && $0 < 66 } ?? false, "and once a minute after that (median \(f1(median(outsideGaps))) s)")
        check(outside.filter { online($0.t) }.count >= 8 && outside.filter { online($0.t) }.count <= 11, "nine or ten reads in ten minutes, not more (\(outside.filter { online($0.t) }.count))")
        check(!outsideVals.isEmpty && outsideVals.allSatisfy { $0.value == "16.5" }, "written as outside_temp, 16.5 °C (\(outsideVals.first?.value ?? "none"))")
        print("  times of the reads: " + outside.map { f1($0.t) }.joined(separator: " "))
        // Mixture: fuel trims of both banks and the lambda of both air-fuel sensors, as values in the recording.
        let trims = sink.vals.filter { $0.name == "fuel_trim" }, lambdas = sink.vals.filter { $0.name == "lambda" }
        print("  fuel trims recorded \(trims.count) times, e.g. \(trims.last?.value ?? "—"); lambda \(lambdas.count) times, e.g. \(lambdas.last?.value ?? "—")")
        check(trims.count > 200 && trims.allSatisfy { $0.value.split(separator: "/").count == 4 } && trims.contains { !$0.value.hasPrefix("+0.0/") }
              && trims.contains { $0.value.contains("/+7.0/") && $0.value.hasSuffix("/+5.5") },
              "fuel trims recorded every 2 s: short / long term, bank 1 / bank 2")
        check(lambdas.count == trims.count && lambdas.allSatisfy { $0.value == "1.000/1.000" }, "lambda of both air-fuel sensors recorded with them")
        let purges = sink.vals.filter { $0.name == "purge" }
        let purgeReads = sink.raws.filter { $0.ecu == "7E0" && $0.cmd == "012E" && online($0.t) }.map(\.t)
        let mixReads = sink.raws.filter { $0.ecu == "7E0" && $0.cmd == mixCmd && online($0.t) }.map(\.t)
        let purgeAfterMix = purgeReads.compactMap { t in mixReads.last { $0 < t && $0 > t - 2.5 }.map { t - $0 } }
        let purgeMoving = purges.filter { moving($0.t) }, purgeStanding = purges.filter { pMode($0.t) }
        print("  purge valve recorded \(purges.count) times (fuel trims \(trims.count) times), delay after the trims \(f1(median(purgeAfterMix))) s; "
              + "moving \(purgeMoving.last?.value ?? "—") %, standing \(purgeStanding.last?.value ?? "—") %")
        check(abs(purges.count - trims.count) <= 12, "the purge valve is recorded as often as the trims (\(purges.count) / \(trims.count))")
        check(median(purgeAfterMix).map { $0 > 0.7 && $0 < 1.3 } ?? false, "on the turn a second after the mixture request, not on the same one")
        check(purgeMoving.count > 100 && purgeMoving.allSatisfy { $0.value == "20.0" } && purgeStanding.count > 10
              && purgeStanding.allSatisfy { $0.value == "0.0" }, "written as purge in percent: 20.0 moving, 0.0 in P")
        // Misfire counters: the count for all cylinders every 10 s, each cylinder's monitor about once a minute;
        // cylinder 3 shows its seven misfires.
        let misfire = sink.vals.filter { $0.name == "misfire" }
        let perMonitor = (0xA1...0xA7).map { m in sink.raws.filter { $0.cmd == "06" + Hex.h2(UInt8(m)) && online($0.t) }.count }
        print("  misfire counts: each monitor read \(perMonitor) times; e.g. \(misfire.first { $0.value.hasPrefix("3:") }?.value ?? "—"), \(misfire.first { $0.value.hasPrefix("0:") }?.value ?? "—")")
        check(perMonitor[0] >= 48 && perMonitor[0] <= 62, "the misfire count of all cylinders (A1) is read every 10 s (\(perMonitor[0]) times)")
        check(perMonitor.dropFirst().allSatisfy { $0 >= 8 && $0 <= 12 }, "the cylinders' monitors A2 … A7 about once a minute")
        check(misfire.contains { $0.value == "3:0B=0,0C=7" } && misfire.contains { $0.value == "1:0B=0,0C=0" }
              && misfire.contains { $0.value == "0:0B=0,0C=7" }, "misfire counts per cylinder go into the recording (cylinder 3: 7)")
        check(engine.misfires.totals == [0: 7, 3: 7], "and are added up by the app, once per drive however often they are read (\(engine.misfires.totals))")
        // Engine off for 25 s and back.
        let resumed = sink.raws.first { $0.cmd == fuelCmd && $0.t >= 365 && $0.data.hasPrefix("7E8") }?.t
        print("  365 s ignition back on, reading again after \(f1(resumed.map { $0 - 365 })) s")
        check(resumed != nil && resumed! - 365 < 12, "reading resumes after the engine restarts")
        // Dashboard.
        let s = engine.state
        print("  main screen: coolant \(f1(s.coolant?.value)) ATF \(f1(s.atf?.value)) fuel \(f1(s.fuel?.value)) range at \(f1(s.rangeL100)) L/100km voltage \(f1(s.voltage)) gear \(s.gearText ?? "(none)")")
        check(s.coolant != nil && s.atf != nil && s.fuel != nil && s.voltage != nil && s.gearText != nil, "dashboard values present, gear included")
        let gearsSeen = Set(sink.vals.filter { $0.name == "gear" }.map(\.value))
        check(gearsSeen.isSuperset(of: ["P", "D1", "D3", "D6"]), "gear display covers P, D1…D6 (\(gearsSeen.sorted()))")
        // Fuel burned (injection volume × rpm, nothing during the fuel cut) against the emulator.
        let flows = sink.vals.filter { $0.name == "fuel_lph" }.filter { $0.t < 330 }
        let t0 = flows.first?.t ?? 0, t1 = flows.last?.t ?? 0
        let burnedTrue = ELMEmulator.fuelUsed(at: t1) - ELMEmulator.fuelUsed(at: t0)
        var burned = 0.0
        for (a, b) in zip(flows, flows.dropFirst()) where b.t - a.t <= 6 {
            burned += ((Double(a.value) ?? 0) + (Double(b.value) ?? 0)) / 2 * (b.t - a.t) / 3600
        }
        print("  fuel burned (injection, 0–330 s): \(f1(burned)) L, simulated car \(f1(burnedTrue)) L")
        check(burnedTrue > 0.05 && abs(burned - burnedTrue) / burnedTrue < 0.03, "fuel burned within 3 %")
        check(sink.vals.contains { $0.name == "maf_lph" }, "the air-flow figure is still recorded")
        // Tank level: from the float / sender C4 in P, then the fuel burned × 1.07 (standing in D, where the
        // emulator's C4 reads 8 too high, gives nothing); the refuel while the engine was off is found from C4 alone
        // (nothing is entered) and taken as full.
        let before = shownFuel.filter { $0.t > 30 && $0.t < 335 }
        let errBefore = before.map { abs($0.shown - $0.tank) }.max()
        let after = shownFuel.filter { $0.t > 380 }
        print("  shown level against the simulated car before the fill: off by at most \(f1(errBefore)) L (\(before.count) times); after the fill \(f1(after.first?.shown)) → \(f1(after.last?.shown)) L")
        check(before.count > 50 && (errBefore ?? 99) <= 1.0, "shown level follows the tank before the refuel")
        check(!after.isEmpty && after.allSatisfy { $0.shown >= FuelLevel.clickOffLitres - 1.5 && $0.shown <= FuelLevel.clickOffLitres
                                                     && abs($0.shown - $0.tank) <= 1.0 },
              "after the refuel the level is 70 L minus what was burned")
        let refuelEvents = sink.events.filter { $0.contains("Refuel detected") }
        for e in refuelEvents { print("  " + e) }
        let autoFills = store.loadEconomy()?.fills ?? []
        check(refuelEvents.count == 1 && refuelEvents[0].contains("taken as full") && refuelEvents[0].contains("odometer"),
              "one refuel found from the float, taken as full")
        check(autoFills.count == 1 && autoFills[0].full && autoFills[0].to == FuelLevel.clickOffLitres && autoFills[0].odometer != nil
              && (autoFills[0].from ?? 0) < 57 && s.lastFill == autoFills[0], "the refuel is kept by itself, with odometer and the level before")
        let stopsLogged = sink.events.filter { $0.hasPrefix("Stop observation") }
        print("  stop observations: \(stopsLogged.count) lines, e.g. \(stopsLogged.first ?? "—")")
        check(stopsLogged.count >= 3, "each stop's float observation is written into the recording")
        check(sink.vals.contains { $0.name == "c4" } && sink.vals.contains { $0.name == "panel_fuel" } && sink.vals.contains { $0.name == "tilt_fine" }
              && sink.vals.contains { $0.name == "fuel_est" } && !sink.vals.contains { $0.name == "float" || $0.name == "fuel_gauge" || $0.name == "fuel_l" },
              "recorded values carry their real names (c4, panel_fuel)")
        let load = link.busy / 600
        let busyP = link.busyShare(pMode), busyDrive = link.busyShare(moving)
        print(String(format: "  adapter busy %.0f%% (P %.0f%%, moving %.0f%%), reads %.2f times/s; per minute: %@", load * 100, busyP * 100, busyDrive * 100,
                     Double(sink.raws.count) / 600, sink.stats.last ?? "—"))
        check(load <= 0.71, "adapter busy ≤ 70 %")
        check(busyP <= dailyBusyLimit && busyDrive <= dailyBusyLimit, "adapter busy at most \(f1(dailyBusyLimit)) in either mode (P \(f1(busyP)), driving \(f1(busyDrive)))")
        // The injection block and P/R/N/D in one request: decoded as before (fuel flow, P/D), the two on their own
        // not read at all, nothing given up.
        let combinedReads = count("7E0", "213C25", online)
        let combinedWhole = sink.raws.filter { $0.cmd == "213C25" && online($0.t) && $0.data.hasPrefix("7E810") }.count
        print("  combined read 21 3C 25: \(combinedReads) times, whole \(combinedWhole) times; 21 3C alone \(count("7E0", "213C", online)) times, 21 25 alone \(count("7E0", "2125", online)) times")
        // (The record of a start reads 21 3C on its own, as before.)
        check(combinedReads > 1000 && combinedWhole == combinedReads && count("7E0", "213C", online) == 0 && count("7E0", "2125", { _ in true }) == 0
              && !sink.events.contains { $0.contains("combined read") }, "21 3C and 21 25 are read in one request, whole every time; the two alone never")
        if ProcessInfo.processInfo.environment["BW_TABLE"] != nil {
            bandwidthTable(sink, from: 30, to: 155, title: "daily plan, moving")
            bandwidthTable(sink, from: 162, to: 204, title: "daily plan, standing")
        }
    }

    section("Daily plan: extra recorded blocks, the meter's long answers, response-count suffix (from a scan result, virtual 7 minutes)")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        // Each turn: one ECU after the other, starting with the one the adapter is set to.
        let i1 = PollItem(.engine, "010C0D", .realtime), i2 = PollItem(.engine, "213C", .realtime)
        let i3 = PollItem(.trans, "2185", .realtime), i4 = PollItem(.meter, "2129", .realtime)
        check(Scheduler.ordered([i1, i2, i3, i4], from: .meter).map(\.command) == ["2129", "010C0D", "213C", "2185"], "turn starts with the current ECU")
        check(Scheduler.ordered([i1, i3, i2], from: nil).map(\.command) == ["010C0D", "213C", "2185"], "reads grouped by ECU, plan order kept")
        check(Scheduler.ordered([i1, i2], from: .abs).map(\.command) == ["010C0D", "213C"], "current ECU not in the turn: plan order")

        func blocks(_ lids: [UInt8]) -> [ScanBlock] { lids.map { ScanBlock(command: "21" + Hex.h2($0), length: 8, frames: 2) } }
        let scan = ScanSummary(date: Date(), adapter: "test", mode01: [:], mode06: [], mode09: [], busyIDs: [],
                               ecus: [ScanECU(ecu: .engine, blocks: blocks((Catalog.reference21[0x7E0] ?? []) + [0x22, 0x33, 0x55, 0xAD])),
                                      ScanECU(ecu: .trans, blocks: blocks([0x81, 0x82, 0x85])),
                                      ScanECU(ecu: .abs, blocks: blocks([0x05, 0x47])),
                                      ScanECU(ecu: .meter, blocks: blocks([0x29, 0xC1, 0xC4, 0xC6]))], notes: [])
        let plan = PlanBuilder.buildDaily(scan: scan, mode01: [:], includeGearBlock: true)
        func rtItem(_ id: String) -> PollItem? { plan.realtime.first { $0.id == id } }
        func slow(_ id: String) -> PollItem? { plan.items.first { $0.id == id } }
        check(plan.realtimePeriod == 0.5, "daily plan: a realtime turn every 0.5 s")
        check(rtItem("7E0:213C25")?.stride == 1 && rtItem("7E0:213C25")?.stoppedStride == 1, "injection and P/R/N/D in one request: every turn in both modes")
        check(rtItem("7E0:213C")?.fallbackFor == "7E0:213C25" && rtItem("7E0:2125")?.fallbackFor == "7E0:213C25"
              && rtItem("7E0:213C")?.stride == 1 && rtItem("7E0:2125")?.stoppedStride == 1,
              "21 3C and 21 25 on their own only stand in for it, every turn")
        check(rtItem(PlanBuilder.voltsInPID).map { $0.isVoltage && $0.stride == 0 && $0.stoppedStride == 4 } == true
              && slow("ELM:ATRV")?.tier == .s30, "the adapter voltage every 2 s in P, every 30 s otherwise")
        let partial = ScanSummary(date: Date(), adapter: "test", mode01: [:], mode06: [], mode09: [], busyIDs: [],
                                  ecus: [ScanECU(ecu: .engine, blocks: blocks([0x3C, 0x22]))], notes: [])
        let planPartial = PlanBuilder.buildDaily(scan: partial, mode01: [:], includeGearBlock: false)
        check(!planPartial.realtime.contains { $0.command == "213C25" } && planPartial.realtime.contains { $0.command == "213C" && $0.fallbackFor == nil },
              "a car without 21 25: 21 3C alone, no combined request")
        check(rtItem("7E0:2122")?.stride == 2 && rtItem("7E0:2122")?.stoppedStride == 0 && plan.gear22?.id == "7E0:2122",
              "gear from the engine computer's 21 22: once a second, only while moving")
        check(rtItem("7E1:2185")?.stride == 4 && rtItem("7E1:2181")?.stride == 4 && rtItem("7E1:2185")?.phase == rtItem("7E1:2181")?.phase,
              "the transmission's gear block and the turbine speed every 2 s, on the same turn")
        check(rtItem("7E0:2137") == nil, "21 37 is not in the plan any more")
        // A car whose scan shows no 21 22, or one that turned out not to answer it: the gear block once a second.
        let no22 = ScanSummary(date: Date(), adapter: "test", mode01: [:], mode06: [], mode09: [], busyIDs: [],
                               ecus: [ScanECU(ecu: .engine, blocks: blocks(Catalog.reference21[0x7E0] ?? [])),
                                      ScanECU(ecu: .trans, blocks: blocks([0x81, 0x82, 0x85]))], notes: [])
        let planNo22 = PlanBuilder.buildDaily(scan: no22, mode01: [:], includeGearBlock: true)
        let planOff22 = PlanBuilder.buildDaily(scan: scan, mode01: [:], includeGearBlock: true, includeGear22: false)
        check(planNo22.gear22 == nil && planNo22.gear?.stride == 2 && planOff22.gear22 == nil && planOff22.gear?.stride == 2,
              "without 21 22 the transmission's gear block is read once a second")
        check(PlanBuilder.buildDaily(scan: nil, mode01: [:], includeGearBlock: true).gear22 != nil, "without a scan 21 22 is simply asked for")
        check(slow("7E0:2152")?.tier == .s30, "research: engine 21 52")
        let study = PlanBuilder.studying
        check(study.allSatisfy { s in
            guard let it = rtItem("\(s.ecu.key):\(s.command)") else { return false }
            return it.stride == (s.moving == nil ? 0 : s.movingEvery) && it.phase == (s.moving ?? 0)
                && it.stoppedStride == (s.standing == nil ? 0 : s.standingEvery)
        }, "every block under study is read as often as listed")
        let every2 = ["7E0:2155", "7E0:213A", "7E0:2133"].compactMap(rtItem)
        check(rtItem("7E0:21AD")?.stride == 2 && rtItem("7E0:2139")?.stride == 2 && every2.count == 3
              && every2.allSatisfy { $0.stride == 4 && $0.stoppedStride == 0 }
              && Set(every2.map(\.phase)).count == 3 && !every2.contains { $0.phase == rtItem("7E1:2185")?.phase },
              "driving: 21 AD and 21 39 once a second, 21 55 / 21 3A / 21 33 every 2 s on three different turns, not with 7E1")
        check(rtItem("7C0:21C6")?.stoppedStride == 4 && study.filter { $0.standing != nil }.map(\.command) == ["21C6"],
              "P mode: of the blocks under study only 21 C6")
        check(rtItem("7C0:21C4")?.stoppedStride == 2 && rtItem("7C0:21C4")?.stride == 0 && rtItem("7C0:21C6")?.stoppedStride == 4
              && rtItem("7C0:2129")?.stoppedStride == 10 && rtItem("7C0:2129")?.stride == 0 && rtItem("7B0:2105")?.stoppedStride == 2
              && rtItem("7B0:2105")?.stoppedPhase == 1 && rtItem("7B0:2147")?.fallbackFor == "7B0:2105",
              "in P: C4 once a second, 21 C6 every 2 s, 21 29 every 5 s, 21 05 on the other turn, 21 47 only standing in for it")
        check(!PlanBuilder.studying.contains { $0.command == "21C4" || $0.command == "21C1" }
              && !PlanBuilder.studyWaiting.contains { $0.0 == .engine && ($0.1 == "213A" || $0.1 == "2133") },
              "21 C4 is no longer under study, 21 C1 not back; 21 3A and 21 33 have left the waiting list")
        let noScan = PlanBuilder.buildDaily(scan: nil, mode01: [:], includeGearBlock: true)
        check(study.allSatisfy { s in noScan.realtime.contains { $0.ecu == s.ecu && $0.command == s.command } }, "they need no vehicle scan")
        check(Set(study.map { $0.ecu.key + $0.command }).isDisjoint(with: PlanBuilder.studyWaiting.map { $0.0.key + $0.1 }), "a block is either studied or waiting")
        PlanBuilder.research = false
        let plain = PlanBuilder.buildDaily(scan: scan, mode01: [:], includeGearBlock: true)
        PlanBuilder.research = true
        check(!(plain.realtime + plain.items).contains { ["2137", "2139", "213A", "2133", "21AD", "2152", "2155", "21C1", "21C6"].contains($0.command) }
                  && plain.gear22 != nil && plain.realtime.contains { $0.id == "7C0:21C4" },
              "research blocks can be switched off (the gear's 21 22 and the float C4 are not among them)")

        let link = SimLink()
        let store = RecordingStore(documents: tmp.appendingPathComponent("dr"), support: tmp.appendingPathComponent("sr"))
        store.saveScan(scan, documentsName: "scan-test.json", asLatest: true)
        let engine = VehicleEngine(link: link, store: store)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 420
        await engine.runForever()
        func loopTime(_ t: Double) -> Double { t.truncatingRemainder(dividingBy: 180) }
        let moving = { (t: Double) in t >= 20 && loopTime(t) > 29 && loopTime(t) < 158 }
        func gaps(_ ecu: String, _ cmd: String, _ when: (Double) -> Bool = { $0 >= 20 }) -> [Double] {
            let ts = sink.raws.filter { $0.ecu == ecu && $0.cmd == cmd }.map(\.t)
            return zip(ts.dropFirst(), ts).filter { when($0.0) && when($0.1) }.map { $0 - $1 }.filter { $0 < 100 }
        }
        print("  gear 21 22 while moving every \(f1(median(gaps("7E0", "2122", moving)))) s; recorded-only blocks: meter 21 C4 every \(f1(median(gaps("7C0", "21C4")))) s")
        check((median(gaps("7E0", "2122", moving)) ?? 9) < 1.15 && (median(gaps("7E0", "2122", moving)) ?? 0) > 0.85, "21 22 once a second while moving")
        let pMode = { (t: Double) in t >= 20 && (loopTime(t) > 171.5 || loopTime(t) < 19) }
        for s in PlanBuilder.studying {
            for (label, on, when) in [("moving", s.moving != nil, moving), ("P", s.standing != nil, pMode)] {
                let g = gaps(s.ecu.key, s.command, when).filter { $0 < 45 }
                if !on { check(!sink.raws.contains { $0.ecu == s.ecu.key && $0.cmd == s.command && when($0.t) }, "\(s.command) not read: \(label)"); continue }
                let m = g.isEmpty ? 99 : g.reduce(0, +) / Double(g.count)
                let want = Double(label == "moving" ? s.movingEvery : s.standingEvery) / 2
                print("  research \(s.ecu.key) \(s.command) (\(label)) mean interval \(f1(m)) s, longest \(f1(g.max())) s")
                check(m > want * 0.85 && m < want * 1.15, "\(s.command) every \(want) s (\(label), got \(f1(m)))")
            }
        }
        let rpmMoving = gaps("7E0", PlanBuilder.mode01Command(Catalog.fuelFocusPIDs), moving)
        print("  rpm interval while moving: median \(f1(median(rpmMoving))) s, longest \(f1(rpmMoving.max())) s")
        check((median(rpmMoving) ?? 9) < 0.56, "rpm and injection still twice a second with the blocks under study")
        if ProcessInfo.processInfo.environment["BW_TABLE"] != nil {
            bandwidthTable(sink, from: 30, to: 155, title: "with research blocks, moving")
            bandwidthTable(sink, from: 162, to: 204, title: "with research blocks, standing")
            for (n, a, b) in [("moving", 30.0, 155.0), ("standing", 162.0, 204.0)] {
                let k = Double(sink.raws.filter { $0.t >= a && $0.t < b }.count) / (b - a)
                print("  \(n): \(f1(k)) reads per second")
            }
        }
        let c1 = sink.raws.filter { $0.ecu == "7C0" && $0.cmd == "21C1" }
        print("  meter 21 C1 read \(c1.count) times; adaptive timing switched off \(link.emu.adaptiveTimingLog.filter { $0 == "AT0" }.count) times")
        check(c1.isEmpty && !(plan.items + plan.realtime).contains { $0.command == "21C1" }, "the meter's refuel records are not read")
        check(!link.emu.adaptiveTimingLog.contains("AT0"), "adaptive timing is never switched off")
        let fuelCmd = PlanBuilder.mode01Command(Catalog.fuelFocusPIDs)
        // Every request goes out with the number of frames its answer has (learned from the first answer).
        let counts = ["2129", "2128", fuelCmd, "213C25"].map { c in "\(c)→\(link.emu.lastCount[c] ?? -1)" }
        print("  response-count suffixes: " + counts.joined(separator: " "))
        check(link.emu.lastCount["2129"] == 1 && link.emu.lastCount["2128"] == 1, "single-frame reads carry 1")
        check(link.emu.lastCount[fuelCmd] == 3, "multi-frame reads carry their number of frames")
        check(engine.scheduler?.frames("7E0:213C25").map { $0 == 3 && $0 == link.emu.lastCount["213C25"] } == true, "the combined request too (three frames)")
        check(!sink.raws.contains { $0.t > 30 && ["2129", fuelCmd, "213C25"].contains($0.cmd) && $0.data.contains("7") && ISOTP.shape(ELMParser.parse($0.data.replacingOccurrences(of: " ", with: "\r")).frames, from: nil).map { $0.got < $0.needed } == true },
              "no answer cut short by a response count")
        let load = link.busy / 420
        let busyP = link.busyShare(pMode), busyDrive = link.busyShare(moving)
        print(String(format: "  adapter busy %.0f%% (with the extra blocks; P %.0f%%, moving %.0f%%)", load * 100, busyP * 100, busyDrive * 100))
        check(load <= 0.71, "adapter busy ≤ 70 % with the research blocks")
        check(busyP <= dailyBusyLimit && busyDrive <= dailyBusyLimit, "with them at most \(f1(dailyBusyLimit)) in either mode (P \(f1(busyP)), driving \(f1(busyDrive)))")
    }

    section("Ignition on after a long stop without starting: the float reading C4 is read first (20–520 s off, 520–535 s ignition on, engine not started)")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let link = SimLink()
        link.emu.engineOff = { $0 >= 20 && $0 < 520 }
        link.emu.engineStopped = { $0 >= 520 && $0 < 535 }
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 560
        await engine.runForever()
        let quietBus = sink.raws.filter { $0.ecu != "ELM" && $0.t > 150 && $0.t < 519 }.count
        let firstFloat = sink.raws.first { $0.ecu == "7C0" && $0.cmd == "21C4" && $0.t >= 520 && $0.data.hasPrefix("7C8") }?.t
        let floatsBeforeStart = sink.raws.filter { $0.ecu == "7C0" && $0.cmd == "21C4" && $0.t >= 520 && $0.t < 535 && $0.data.hasPrefix("7C8") }.count
        let tiltBeforeStart = sink.raws.filter { $0.ecu == "7B0" && $0.cmd == "2105" && $0.t >= 520 && $0.t < 535 && $0.data.hasPrefix("7B8") }.count
        print("  requests sent to the car while off: \(quietBus) in all; C4 read \(f1(firstFloat.map { $0 - 520 })) s after ignition on; before the start, C4 read \(floatsBeforeStart) times, tilt \(tiltBeforeStart) times")
        check(quietBus == 0, "no bus requests while the ignition is off (after 2 min)")
        check(firstFloat != nil && firstFloat! - 520 < 8, "the float C4 is read within a few seconds of ignition-on")
        check(floatsBeforeStart >= 5 && tiltBeforeStart >= 3, "float and tilt read before the engine starts")
        check(sink.events.contains { $0.contains("Car answering again") }, "the car is found again from the voltage step")
    }

    section("P greys out: once this stop has read enough (10 s in P, 5 usable readings) P turns grey, stays grey after switching off, turns back when driving off or when the adapter is connected anew")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        // First 20 s in P (the emulator's loop; the session begins a few seconds in), the engine stopped with the
        // ignition on from 18 to 30 s (still P), then running and driving off; P again from 170 s. Second run: the
        // Bluetooth link gone from 17 to 19 s.
        func run(_ setup: (SimLink) -> Void, until: Double) -> (states: [(t: Double, done: Bool, sel: String?)], events: [String]) {
            var out: [(t: Double, done: Bool, sel: String?)] = []
            let link = SimLink()
            setup(link)
            let engine = VehicleEngine(link: link, store: nil)
            let sink = TestSink(link.clock)
            engine.setSink(sink)
            engine.stopAt = until
            engine.onState = { st in out.append((link.clock.t, st.parkDone, st.selector)) }
            let done = DispatchSemaphore(value: 0)
            Task { await engine.runForever(); done.signal() }
            done.wait()
            return (out, sink.events)
        }
        let a = run({ $0.emu.engineStopped = { t in t >= 18 && t < 30 } }, until: 215)
        let firstDone = a.states.first { $0.done }?.t
        let offStretch = a.states.filter { $0.t > 18 && $0.t < 25 }     // (the emulator's car rolls from 25 s on)
        let movingDone = a.states.filter { $0.t > 35 && $0.t < 165 && $0.done }.count
        let secondDone = a.states.first { $0.t > 165 && $0.done }?.t
        print("  first grey at \(f1(firstDone)) s; engine off (ignition on): grey \(offStretch.filter(\.done).count)/\(offStretch.count) times; grey after driving off \(movingDone) times; back in P (about 171.5 s), grey at \(f1(secondDone)) s")
        check(firstDone.map { $0 > 10 && $0 < 18 } == true, "grey once the stop has read enough (10 s, five readings)")
        check(!offStretch.isEmpty && offStretch.allSatisfy { $0.done && $0.sel == "P" }, "stays grey with the engine switched off")
        check(movingDone == 0, "coloured again once the car drives off")
        check(secondDone.map { $0 > 181 && $0 < 188 } == true, "the next stop in P: coloured first, grey once it has read enough")
        let b = run({ $0.downWindows = [(17, 19)] }, until: 24)
        let beforeDrop = b.states.filter { $0.t > 16 && $0.t < 17 }
        let afterLink = b.states.filter { $0.t > 19 && $0.t < 22 }
        print("  Bluetooth down 17–19 s: grey before \(beforeDrop.contains { $0.done }), grey after reconnecting \(afterLink.contains { $0.done }); events \(b.events.filter { $0.contains("Bluetooth") })")
        check(beforeDrop.contains { $0.done } && !afterLink.isEmpty && !afterLink.contains { $0.done }, "connected anew: coloured again")
        check(b.events.contains("Waiting for the Bluetooth link") && b.events.contains("Bluetooth connected")
              && b.events.firstIndex(of: "Waiting for the Bluetooth link")! < b.events.firstIndex(of: "Bluetooth connected")!, "waiting for and getting the Bluetooth link are written into the recording")
    }

    // The combined request failing: refused (7F 21 13), no answer (NO DATA), or cut short. Three in a row while the
    // engine computer answers the rest: the two blocks on their own for the rest of the session, one line in the
    // recording. Nothing else is given up, the adapter is not taken for hung.
    for (mode, label) in [(ELMEmulator.Combined.refused, "negative answer"), (.silent, "no answer"), (.cut, "incomplete answer")] {
        section("Combined read 21 3C 25, \(label): after 3 in a row, back to separate reads for this connection (virtual 60 s)")
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let link = SimLink()
        link.emu.combined = mode
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 60
        await engine.runForever()
        let tries = sink.raws.filter { $0.cmd == "213C25" }
        let switched = sink.events.filter { $0.contains("combined read") }
        let after = tries.last?.t ?? 99
        let inj = sink.raws.filter { $0.cmd == "213C" && $0.t > after && $0.data.hasPrefix("7E8") }.count
        let sel = sink.raws.filter { $0.cmd == "2125" && $0.t > after && $0.data.hasPrefix("7E8") }.count
        print("  combined read tried \(tries.count) times (last at \(f1(tries.last?.t)) s); events: \(switched); then 21 3C alone \(inj) times, 21 25 alone \(sel) times; gear \(engine.state.gearText ?? "—")")
        check(tries.count == 3 && switched.count == 1 && switched[0].contains(label) && after < 15, "three tries, then one line in the recording (\(label))")
        check(inj > 80 && sel > 80 && sink.vals.contains { $0.name == "gear" && $0.t > after } && sink.vals.contains { $0.name == "fuel_lph" && $0.t > after },
              "then 21 3C and 21 25 on their own, twice a second: fuel flow and the gear go on")
        check(engine.consecutiveTimeouts == 0 && !sink.events.contains { $0.contains("Adapter not answering") || $0.contains("does not answer") },
              "nothing else is given up")
    }
}
