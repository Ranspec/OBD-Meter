import Foundation

func islandTests() async {
    // MARK: - 4b. The Dynamic Island: what it shows, which item is worst, when it pops open

    section("Dynamic Island: which figures, which one matters most, when it pops open")
    do {
        /// A warmed-up car in order, read at `now`.
        func dash(now: Double, coolant: Double? = 90, atf: Double? = 80, volts: Double? = 13.8, battery: BatteryLevel? = .ok,
                  rpm: Double? = 700, fuel: Double? = 40) -> DashState {
            var d = DashState()
            d.phase = .live
            d.coolant = coolant.map { Reading(value: $0, at: now) }
            d.atf = atf.map { Reading(value: $0, at: now) }
            d.voltage = volts
            d.voltageAt = volts == nil ? nil : now
            d.battery = battery
            d.rpm = rpm.map { Reading(value: $0, at: now) }
            d.fuel = fuel.map { Reading(value: $0, at: now) }
            return d
        }

        // — the face —
        var f = IslandFace.make(dash: dash(now: 100), now: 100)
        check(f.live && f.engineRunning && f.worst == nil && f.coolant == 90 && f.atf == 80 && f.volts == 13.8,
              "a car in order: live, nothing out of range")
        check(f.usableKm == 270 && f.reserveKm == 70, "40 L at 12 L/100km: 270 + 70 km as on the main screen (\(f.usableKm ?? -1)+\(f.reserveKm ?? -1))")

        f = IslandFace.make(dash: dash(now: 100, coolant: 106, atf: 116), now: 100)
        check(f.level(.coolant) == .warn && f.level(.atf) == .alarm, "coolant 106 °C is a warning, ATF 116 °C an alarm (the main screen's stops)")
        check(f.worst?.item == .atf && f.worst?.level == .alarm, "the alarm goes before the warning")
        f = IslandFace.make(dash: dash(now: 100, coolant: 107, atf: 106, battery: .warn), now: 100)
        check(f.worst?.item == .coolant && f.worst?.level == .warn, "equally bad: coolant before ATF before voltage")

        // fuel: the warning goes by the range above the reserve, the reserve itself is the alarm
        check(IslandFace.fuelLevel(litres: 20.1, l100: 12) == .none && IslandFace.fuelLevel(litres: 20, l100: 12) == .warn,
              "12 L above the reserve at 12 L/100km = 100 km: the warning starts there")
        check(IslandFace.fuelLevel(litres: 23, l100: 16) == .warn && IslandFace.fuelLevel(litres: 17, l100: 8) == .none,
              "it follows the consumption the range is worked out with")
        check(IslandFace.fuelLevel(litres: 8.1, l100: 12) == .warn && IslandFace.fuelLevel(litres: 8, l100: 12) == .alarm,
              "only the reserve left: alarm")
        check(Dash.fuelAlert(litres: 12) == .none, "the main screen keeps its own rule (orange from the lamp level)")

        check(IslandFace.gearGlyph(selector: "P", number: nil) == "P" && IslandFace.gearGlyph(selector: "R", number: 1) == "R"
              && IslandFace.gearGlyph(selector: "N", number: nil) == "N" && IslandFace.gearGlyph(selector: "S", number: 3) == "S",
              "P, R, N and S show the letter")
        check(IslandFace.gearGlyph(selector: "D", number: 4) == "4" && IslandFace.gearGlyph(selector: "D", number: nil) == nil,
              "D shows the gear alone (no D), and nothing before a gear is known")
        check(IslandFace.gearGlyph(selector: nil, number: 6) == "6" && IslandFace.gearGlyph(selector: nil, number: 9) == nil,
              "a car that does not report the selector: the gear alone")
        check(IslandFace.make(dash: dash(now: 100), now: 100).gear == nil, "no gear reading: nothing is shown")
        var g = dash(now: 100)
        g.selector = "D"; g.gearNumber = 5; g.gearText = "D5"; g.gearAt = 99; g.lockup = true
        f = IslandFace.make(dash: g, now: 100)
        check(f.gear == "5" && f.locked, "D, fifth gear, locked up: 5 in a box")
        g.lockup = false
        f = IslandFace.make(dash: g, now: 100)
        check(f.gear == "5" && !f.locked, "not locked up: 5 without the box")
        g.lockup = true; g.gearDerived = true
        check(!IslandFace.make(dash: g, now: 100).locked, "an estimated gear gets no box (as on the main screen)")
        g.gearDerived = false; g.selector = "P"; g.gearNumber = nil; g.gearText = "P"
        f = IslandFace.make(dash: g, now: 100)
        check(f.gear == "P" && !f.locked, "P never gets the box")
        f = IslandFace.make(dash: g, now: 99 + IslandFace.gearStaleAfter + 0.1)
        check(f.gear == nil && !f.locked && f.coolant == 90, "ignition off: the gear goes after 5 s, the temperatures stay for now")

        // stale readings
        var old = dash(now: 100)
        old.voltage = 12.6
        old.voltageAt = 195
        f = IslandFace.make(dash: old, now: 200)
        check(!f.live && f.coolant == nil && f.atf == nil && f.volts == 12.6 && !f.engineRunning,
              "temperatures older than 90 s are gone and the island is not live; a fresh voltage still shows")
        f = IslandFace.make(dash: DashState(), now: 5)
        check(!f.live && f.worst == nil && f.usableKm == nil, "nothing read yet: not live")

        // — pops —
        func face(_ t: Double, coolant: Double = 90, atf: Double = 80, volts: Double = 13.8, battery: BatteryLevel = .ok,
                  rpm: Double? = 700, fuel: Double = 40) -> IslandFace {
            IslandFace.make(dash: dash(now: t, coolant: coolant, atf: atf, volts: volts, battery: battery, rpm: rpm, fuel: fuel), now: t)
        }
        var a = IslandAlerts()
        var pops: [(t: Double, p: IslandAlerts.Pop)] = []
        func run(_ from: Int, _ to: Int, _ make: (Double) -> IslandFace) {
            for s in from..<to {
                let t = Double(s)
                if let p = a.check(make(t), now: t) { pops.append((t, p)) }
            }
        }
        run(0, 600) { face($0) }
        check(pops.isEmpty, "ten minutes in order: nothing pops")

        // coolant over the limit for 3 minutes: at once, then every minute; back in order and over again: at once
        run(600, 780) { face($0, coolant: 108) }
        check(pops.map(\.t) == [600, 660, 720] && pops.allSatisfy { $0.p == .init(item: .coolant, level: .warn) },
              "coolant 108 °C: pops at once and then once a minute (\(pops.map(\.t)))")
        pops = []
        run(780, 800) { face($0) }
        run(800, 830) { face($0, coolant: 113) }
        check(pops.map(\.t) == [800] && pops.first?.p == .init(item: .coolant, level: .alarm), "in order for a while, then over again: pops at once")

        // coolant and ATF over together: one pop a minute, for the worse of the two
        a = IslandAlerts()
        pops = []
        run(0, 130) { face($0, coolant: 107, atf: 117) }
        check(pops.map(\.t) == [0, 60, 120] && pops.allSatisfy { $0.p.item == .atf && $0.p.level == .alarm },
              "two items over: one pop a minute, naming the alarm (\(pops.map { "\($0.t) \($0.p.item)" }))")

        // voltage: only with the engine running, only at the red level, and only once it has lasted 5 s
        a = IslandAlerts()
        pops = []
        run(0, 120) { face($0, volts: 11.9, battery: .low, rpm: 0) }
        check(pops.isEmpty, "ignition on, engine stopped, 11.9 V: colour only, no pop")
        run(120, 124) { face($0, volts: 9.6, battery: .low) }     // just started: the reading from the starter's run
        run(124, 200) { face($0) }
        check(pops.isEmpty, "the low reading left over from cranking does not pop")
        run(200, 300) { face($0, volts: 12.9, battery: .warn) }
        check(pops.isEmpty, "running at the yellow level: no pop")
        run(300, 400) { face($0, volts: 12.5, battery: .low) }
        check(pops.map(\.t) == [305, 365] && pops.allSatisfy { $0.p == .init(item: .voltage, level: .alarm) },
              "running and not charging: pops after 5 s and then once a minute (\(pops.map(\.t)))")

        // fuel: once at 100 km, then every 5 minutes on the reserve; armed again after a fill
        a = IslandAlerts()
        pops = []
        run(0, 100) { face($0, fuel: 21) }
        check(pops.isEmpty && !a.fuelWarned, "108 km above the reserve: nothing")
        run(100, 1000) { face($0, fuel: 19) }
        check(pops.map(\.t) == [100] && pops.first?.p == .init(item: .fuel, level: .warn) && a.fuelWarned,
              "down to 100 km: one pop, and no more for 15 minutes")
        var again = IslandAlerts(fuelWarned: a.fuelWarned)      // the app was closed and opened again
        check(again.check(face(2000, fuel: 18), now: 2000) == nil, "the same tank after a relaunch: not warned again")
        pops = []
        run(1000, 1700) { face($0, fuel: 8) }
        check(pops.map(\.t) == [1000, 1300, 1600] && pops.allSatisfy { $0.p == .init(item: .fuel, level: .alarm) },
              "only the reserve left: at once and every 5 minutes (\(pops.map(\.t)))")
        pops = []
        run(1700, 1710) { face($0, fuel: 70) }
        check(pops.isEmpty && !a.fuelWarned, "filled up: nothing pops, the warning is armed again")
        run(1710, 1720) { face($0, fuel: 19.5) }
        check(pops.map(\.t) == [1710], "the next tank gets its own warning")

        // nothing pops while the car is not being read
        a = IslandAlerts()
        pops = []
        for s in 0..<400 {
            var d = dash(now: 0, coolant: 110, fuel: 5)     // read at 0, never again
            d.voltage = 12.6
            d.voltageAt = Double(s)
            if let p = a.check(IslandFace.make(dash: d, now: Double(s)), now: Double(s)) { pops.append((Double(s), p)) }
        }
        check(pops.map(\.t) == [0, 60], "the car stops answering: pops end when the readings are 90 s old (\(pops.map(\.t)))")

        // the simulated car can be made hot (simulator demo of the island)
        let hot = ELMEmulator(clock: { 0 })
        hot.coolantTemp = { _ in 108 }
        hot.atfTemp = { _ in 117 }
        check(hot.car(at: 30).coolant == 108 && hot.car(at: 30).atf == 117 && ELMEmulator(clock: { 0 }).car(at: 30).coolant < 92,
              "emulator: coolant and ATF can be set")
    }
}
