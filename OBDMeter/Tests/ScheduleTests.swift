import Foundation

func scheduleTests() async {
    section("Scheduling (default plan, virtual 20 minutes, command times as measured on the car)")
    do {
        let link = SimLink()
        let store = RecordingStore(documents: tmp.appendingPathComponent("d1"), support: tmp.appendingPathComponent("s1"))
        let engine = VehicleEngine(link: link, store: store)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 1200
        var shownFuel: [(t: Double, shown: Double, tank: Double)] = []   // shown fuel against the emulator's tank
        engine.onState = { st in
            let t = link.clock.t
            if t > 60, let f = st.fuel?.value, t - (st.fuel?.at ?? 0) < 1 { shownFuel.append((t, f, link.emu.tank(at: t))) }
        }
        await engine.runForever()
        // The full plan (research) does not read the float / sender C4 often enough, if at all, for a stop's
        // observation, and the meter's 21 29 no longer feeds the level: no tank level here.
        print("  full plan: tank level shown \(shownFuel.count) times (should be 0)")
        check(shownFuel.isEmpty, "the full plan gives no tank level (accepted)")
        let dur = 1200.0 - 5
        let rt = sink.raws.filter { $0.cmd == "010C0D" }.count
        let gearReads = sink.raws.filter { $0.ecu == "7E1" && $0.cmd == "2185" }.count
        let load = link.busy / 1200
        print(String(format: "  rpm/speed %.2f times/s, gear %.2f times/s, adapter busy %.0f%%", Double(rt) / dur, Double(gearReads) / dur, load * 100))
        check(Double(rt) / dur >= 0.9 && Double(rt) / dur <= 1.05, "rpm + speed once a second")
        check(load <= 0.71, "adapter busy ≤ 70 % (got \(load))")
        check(Double(gearReads) / dur >= 0.45, "gear block 7E1 21 85 read every 2 s")
        let warm = 120.0
        let checksList: [(String, String, String, Double)] = [
            ("7E0", "2125", "P/R/N/D", 2.6), ("7E0", "010411", "load/throttle/pedal", 2.6),
            ("7E0", "011003", "air flow + fuel status", 2.6), ("7E1", "2181", "turbine speed", 2.6),
            ("7E1", "2182", "ATF temperature", 12), ("ELM", "ATRV", "voltage", 12), ("7C0", "2164", "outside temperature (meter)", 150),
            ("7C0", "2129", "panel fuel reading (recorded only)", 5.5), ("7B0", "2147", "ABS acceleration/yaw/steering", 75), ("7E0", "2101", "21 01 data block", 75), ("7B0", "2146", "ABS 21 46 (zero points, slows down while constant)", 150),
        ]
        for (ecu, cmd, label, limit) in checksList {
            let realCmd = cmd == "010411" ? (sink.raws.first { $0.ecu == "7E0" && $0.cmd.hasPrefix("010411") }?.cmd ?? cmd) : cmd
            let m = median(sink.intervals(ecu, realCmd, after: warm))
            print("  \(label) (\(ecu) \(realCmd)) median interval \(f1(m)) s")
            check(m != nil && m! <= limit, "\(label) interval \(f1(m)) ≤ \(limit)")
        }
        if ProcessInfo.processInfo.environment["BW_TABLE"] != nil { bandwidthTable(sink, from: 120, to: 1200, title: "default plan") }
        let coolantCmd = sink.raws.first { $0.ecu == "7E0" && $0.cmd.hasPrefix("01") && $0.cmd.contains("05") && $0.cmd.count > 4 && $0.cmd != "010C0D" }?.cmd
        if let c = coolantCmd { print("  request with the coolant temperature \(c), median interval \(f1(median(sink.intervals("7E0", c, after: warm)))) s") }
        let s = engine.state
        check(s.rpm != nil && s.coolant != nil && s.atf != nil && s.fuel == nil && s.gearText != nil, "all dashboard values present (the tank level not in the full plan)")
        print("  last state: gear \(s.gearText ?? "—") rpm \(f1(s.rpm?.value)) coolant \(f1(s.coolant?.value)) ATF \(f1(s.atf?.value)) fuel \(f1(s.fuel?.value)) voltage \(f1(s.voltage))")
        let gearsSeen = Set(sink.vals.filter { $0.name == "gear" }.map(\.value))
        print("  gears shown: \(gearsSeen.sorted().joined(separator: " "))")
        check(gearsSeen.isSuperset(of: ["P", "D1", "D3", "D6"]), "gear display covers P, D1…D6")
        let absReads = sink.raws.filter { $0.ecu == "7B0" && $0.cmd == "2103" }
        let absGaps = sink.intervals("7B0", "2103")
        let absPeriod = engine.scheduler?.entry("7B0:2103")?.period
        print("  constant block (ABS 21 03) read \(absReads.count) times, median interval \(f1(median(absGaps))) s, interval now \(f1(absPeriod)) s")
        check(absReads.count >= 10 && absPeriod == 600, "unchanging block slows to 10 min")
        print("  per-minute line, e.g.: \(sink.stats.last ?? "—")")
        check(!sink.stats.isEmpty, "stat lines written")
        let unsupported = sink.events.filter { $0.contains("split") }
        check(unsupported.isEmpty, "no multi-PID split needed")
        let sels = Set(sink.vals.filter { $0.name == "gear" }.map(\.value)).compactMap(\.first).map(String.init)
        check(s.selector != nil && (s.selector == "P" || s.gearNumber != nil) && Set(sels).isSuperset(of: ["P", "D"]),
              "selector letter and gear number published separately")
        check(s.battery == .ok, "battery level ok at 14.1 V with the engine running")
        // Fuel burned: the engine's air flow, compared with the emulator's own consumption over the same time.
        let flows = sink.vals.filter { $0.name == "fuel_lph" }
        let t0 = flows.first?.t ?? 0, t1 = flows.last?.t ?? 0
        let trueBurn = ELMEmulator.fuelUsed(at: t1) - ELMEmulator.fuelUsed(at: t0)
        let burned = engine.economy.burned
        let km = engine.economy.tripKm
        let dist = sink.vals.filter { $0.name == "odometer_km" }.compactMap { Double($0.value) }
        print("  fuel burned: engine says \(f1(burned)) L, simulated car \(f1(trueBurn)) L; trip \(f1(km)) km, \(f1(s.tripL100)) L/100km")
        check(trueBurn > 0.3 && abs(burned - trueBurn) / trueBurn < 0.03, "fuel burned from the scaled air flow within 3 %")
        check(km > 10 && s.tripL100 != nil, "trip distance and consumption")
        check(dist.first == ELMEmulator.odometerStart && (dist.last ?? 0) > dist.first! + 10, "odometer 7E0 21 28 decoded")
        check((median(sink.intervals("7E0", "2128", after: warm)) ?? 99) <= 30.5, "odometer read every 30 s")
        // No refuel in these 20 minutes: none is found (the float is thrown about while driving and shifted by the slope).
        check(!sink.events.contains { $0.contains("Refuel detected") } && (store.loadEconomy()?.fills ?? []).isEmpty && s.lastFill == nil,
              "no refuel found where there was none")
        // Lock-up from the turbine slip (the emulator never sets the 21 85 flag).
        let lockOn = sink.vals.filter { $0.name == "lockup" && $0.value == "1" }.map(\.t)
        let wrong = lockOn.filter { t in !link.emu.car(at: t).lockup && !link.emu.car(at: t - 2.5).lockup }
        print("  lock-up: seen as locked \(lockOn.count) times, of these not locked in the simulated car \(wrong.count) times")
        check(!lockOn.isEmpty && wrong.isEmpty, "lock-up detected from the slip, only when the converter is locked")
        let plan = sink.infos.first { $0.hasPrefix("plan") } ?? ""
        check(plan.contains("gear 7E1 21 85"), "plan reads the gear on 7E1 (\(plan))")
    }
}
