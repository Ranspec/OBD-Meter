import Foundation

func fuelTests() async {
    section("Consumption, tank model, lock-up, battery colours, fuel blocks")
    do {
        // Fuel flow from air flow and fuel system status.
        let cl = FuelEconomy.litresPerHour(maf: 10, status: 2, load: 30)
        check(abs(cl - 10 / 14.7 / 745 * 3600) < 1e-9 && FuelEconomy.litresPerHour(maf: 4, status: 4, load: 22) == 0
              && abs(FuelEconomy.litresPerHour(maf: 30, status: 4, load: 80) - 30 / 14.7 / 745 * 3600 * 1.12) < 1e-9
              && abs(FuelEconomy.litresPerHour(maf: 10, status: 1, load: 30) - cl * 1.05) < 1e-9, "fuel flow: closed loop, fuel cut, enrichment, cold")
        print(String(format: "  air flow 10 g/s closed loop = %.2f L/h; fuel cut = 0", cl))

        // 6000 km of stop-and-go: 2 km at 60 km/h burning 6 L/h, 30 s idling at 0.9 L/h; 13 % of the drives unseen.
        // Looked at after 40 km, 900 km, 1200 km and at the end.
        var e = FuelEconomy()
        var odo = 123_000.0, t = 0.0, trueBurn = 0.0, unseenSeen = 0.0, unseenDrives = 0
        var at40: Double?? = nil, at900: Double?? = nil
        var at1200: (average: Double?, window: Double, burned: Double, trueBurn: Double, unseenSeen: Double, unseenDrives: Int)?
        e.sessionStarted()
        e.odometer(odo)
        for seg in 1...3000 {
            for i in 0..<120 {                          // 2 km, speed every second, fuel flow every 2 s, odometer every 30 s
                e.speed(60, at: t)
                if i % 2 == 0 { e.flow(6, at: t) }
                if i % 30 == 0 { e.odometer(odo.rounded(.down)) }
                odo += 60 / 3600.0; trueBurn += 6 / 3600.0
                t += 1
            }
            for i in 0..<30 { e.speed(0, at: t); if i % 2 == 0 { e.flow(0.9, at: t) }; trueBurn += 0.9 / 3600; t += 1 }
            if at40 == nil && Double(seg) * 2 >= 40 { at40 = .some(e.average) }
            if at900 == nil && Double(seg) * 2 >= 900 { at900 = .some(e.average) }
            if seg == 600 { at1200 = (e.average, e.windowKm, e.burned, trueBurn, unseenSeen, unseenDrives) }
            if seg % 15 == 0 {                          // engine off; sometimes driven without the app
                if seg % 45 == 0 { odo += 30; unseenSeen += 30; unseenDrives += 1 }
                t += 3600
                e.sessionStarted()
                for ev in e.odometer(odo.rounded(.down)) { if case .unseenDriving(let km, _) = ev { unseenSeen -= km } }
            }
        }
        let expectL100 = (6 * 120 + 0.9 * 30) / 3600 / 2 * 100
        if let a = at1200 {
            print("  simulated stop-and-go, at 1200 km: long-term mean \(f1(a.average)) L/100km (expected \(f1(expectL100))), App measured \(f1(a.window)) km, fuel burned \(f1(a.burned)) / \(f1(a.trueBurn)) L")
            check(abs((a.average ?? 0) - expectL100) < 0.05, "long-term average from the burned fuel")
            check(a.window >= 1000 && a.window <= 1200, "everything measured counts until there are 5000 km (\(f1(a.window)) km)")
            check(abs(a.burned - a.trueBurn) < 0.3, "every litre counted while connected")
            check(a.unseenDrives > 0 && abs(a.unseenSeen) < 1.5 * Double(a.unseenDrives), "driving without the app found from the odometer (\(f1(a.unseenSeen)) km off over \(a.unseenDrives) drives)")
        } else {
            check(false, "the 1200 km snapshot was taken")
        }
        print("  at 6000 km: long-term mean \(f1(e.average)) L/100km, window \(f1(e.windowKm)) km")
        check(at40 == .some(nil) && at900 == .some(nil), "no average of its own before 1000 km: 12 L/100km is used (40 km and 900 km)")
        check(e.windowKm >= 5000 && e.windowKm < 5030 && abs((e.average ?? 0) - expectL100) < 0.05, "later the newest 5000 km (\(f1(e.windowKm)) km)")

        do {
            let savedClock = FuelEconomy.wallClock
            var wall = 1_800_000_000.0
            FuelEconomy.wallClock = { wall }
            defer { FuelEconomy.wallClock = savedClock }
            var tr = FuelEconomy(), tt = 0.0
            func hop(_ x: inout FuelEconomy, km: Double, lph: Double) {
                for _ in 0..<Int(km * 60) { x.speed(60, at: tt); x.flow(lph, at: tt); tt += 1; wall += 1 }
            }
            tr.sessionStarted(at: tt)
            check(tr.tripL100 == nil, "trip: nothing shown before the first km")
            hop(&tr, km: 3, lph: 6)
            let first = tr.tripL100
            wall += 600; tt += 600                      // ten minutes in a shop
            tr.sessionStarted(at: tt)
            hop(&tr, km: 3, lph: 9)
            let both = tr.tripL100, kmBoth = tr.tripKm
            // The app is closed and opened again 20 minutes later.
            var reopened = (try? JSONDecoder().decode(FuelEconomy.self, from: JSONEncoder().encode(tr))) ?? FuelEconomy()
            wall += 1200; tt = 0
            reopened.sessionStarted(at: tt)
            hop(&reopened, km: 2, lph: 6)
            let kmAfterReopen = reopened.tripKm
            wall += 3700                                // parked for over an hour
            reopened.sessionStarted(at: tt)
            let fresh = reopened.tripKm
            hop(&reopened, km: 2, lph: 12)
            print("  trip: first leg \(f1(first)) L/100km, after a stop of 10 minutes both legs \(f1(both)) (\(f1(kmBoth)) km), App opened again \(f1(kmAfterReopen)) km; over 1 hour parked starts a new trip: \(f1(reopened.tripL100))")
            check(abs((first ?? 0) - 10) < 0.3, "trip: the first hop alone (10 L/100km)")
            check(abs(kmBoth - 6) < 0.1 && abs((both ?? 0) - 12.5) < 0.3, "trip: a ten-minute stop does not end it (6 km, 12.5 L/100km)")
            check(abs(kmAfterReopen - 8) < 0.1, "trip: nor does closing the app (8 km)")
            check(fresh == 0 && abs((reopened.tripL100 ?? 0) - 20) < 0.5 && abs(reopened.tripKm - 2) < 0.1, "trip: a new one after more than an hour parked")
        }

        // Fuel flow from the injection volume: mL per 10 injections × rpm × 0.018.
        check(abs(FuelEconomy.litresPerHour(injected: 0.25, rpm: 2000, status: 2, load: 30) - 9) < 1e-9
              && FuelEconomy.litresPerHour(injected: 0.25, rpm: 2000, status: 4, load: 12) == 0, "fuel flow from the injection volume; nothing during the fuel cut")

        // Tank level: the float / sender (7C0 21 C4) while standing in P + the fuel burned × 1.07. The car stands
        // on a slope of one step of 21 05 each way (lat −0.0146 g, lon +0.0146 g): C4 reads 3.9 lower than on level
        // ground, and the float comes off its top stop at 67.7 L instead of 68.8.
        let slopeLat = ELMEmulator.fineG(-0.02), slopeLon = ELMEmulator.fineG(0.02)
        /// The raw reading for a tank level on this slope at this supply voltage (the table is at 13.5 V).
        func rawFor(_ litres: Double, lat: Double = ELMEmulator.fineG(-0.02), lon: Double = ELMEmulator.fineG(0.02), volts: Double = 13.5) -> Int {
            let v = FuelLevel.reading(level: FuelLevel.c4(litres: litres), lat: lat, lon: lon)
            return v < FuelLevel.offStop ? 12 : Int((v * volts / FuelLevel.refVolts).rounded())
        }
        var clock = 0.0
        /// Standing: in P (`inP`), in D (not), or with the gear unknown (`loose`: speed 0 taken for P). The engine
        /// idles (`rpm`; 0: ignition on, engine stopped) and the adapter reads `volts` every second (nil: never).
        func stand(_ e: inout FuelEconomy, seconds: Int, tank: Double, lph: Double = 0, inP: Bool = true, loose: Bool = false,
                   rpm: Double = 700, volts: Double? = 13.5, raw: ((Int, Double) -> Int)? = nil) -> [FuelEconomy.Event] {
            var ev: [FuelEconomy.Event] = []
            var level = tank
            for i in 0..<seconds {
                e.rpm(rpm, at: clock)
                ev += e.speed(0, at: clock)
                ev += e.parked(inP, loose: loose, at: clock)
                e.flow(lph, at: clock)
                e.tilt(lat: slopeLat, lon: slopeLon, fine: true, at: clock)
                if let v = volts { e.voltage(v, at: clock) }
                ev += e.sender(c4: raw?(i, level) ?? rawFor(level, volts: volts ?? 13.5), at: clock)
                level -= lph * FuelEconomy.receiptFactor / 3600
                clock += 1
            }
            return ev
        }
        func drive(_ e: inout FuelEconomy, seconds: Int, lph: Double) -> [FuelEconomy.Event] {
            var ev: [FuelEconomy.Event] = []
            for _ in 0..<seconds {
                e.rpm(1500, at: clock)
                ev += e.speed(60, at: clock); ev += e.parked(false, at: clock); e.flow(lph, at: clock); clock += 1
            }
            return ev
        }
        func kinds(_ ev: [FuelEconomy.Event]) -> [FuelLevel.Observation.Kind] {
            ev.compactMap { if case .stop(let o) = $0 { return o.kind } else { return nil } }
        }
        func refuels(_ ev: [FuelEconomy.Event]) -> [FuelEconomy.Fill] {
            ev.compactMap { if case .refuel(let f) = $0 { return f } else { return nil } }
        }
        func stops(_ ev: [FuelEconomy.Event]) -> [FuelLevel.Observation] {
            ev.compactMap { if case .stop(let o) = $0 { return o } else { return nil } }
        }
        // The table (C4 corrected to 13.5 V): level-ground C4 ↔ litres (70 at
        // click-off), and back.
        check(abs(FuelLevel.litres(c4: 24) - 69.14) < 1e-9 && abs(FuelLevel.litres(c4: 56) - 60.51) < 1e-9
              && abs(FuelLevel.litres(c4: 97) - 49.44) < 1e-9 && abs(FuelLevel.pinLitres - 69.14) < 1e-9,
              "C4 table: the rows of the fit (24 → 69.1 L, 56 → 60.5 L, 97 → 49.4 L)")
        check(abs(FuelLevel.litres(c4: 36) - (70 - (3.02 + 5.18) / 2)) < 1e-9 && abs(FuelLevel.litres(c4: 92.5) - (70 - (18.13 + 20.56) / 2)) < 1e-9,
              "C4 table: evenly shared out between two rows")
        check(abs(FuelLevel.litres(c4: 105) - (70 - 20.56 - 8 * 2.43 / 9)) < 1e-9 && abs(FuelLevel.litres(c4: 16) - (70 - 0.86 + 8 * 2.16 / 8)) < 1e-9,
              "C4 table: the nearest pair of rows continues beyond the ends")
        check([10.0, 24, 30, 56, 80, 97, 110].allSatisfy { abs(FuelLevel.c4(litres: FuelLevel.litres(c4: $0)) - $0) < 1e-9 },
              "C4 table: litres → C4 is the inverse")
        check(abs(FuelLevel.c4PerLitre(at: 50) - 8 / 2.16) < 1e-9, "C4 per litre: 3.7")
        // The tilt: 407.7 C4 per g sideways (5.97 a step of 21 05), 107.7 fore-aft (1.58).
        var worst = 0.0
        for v in stride(from: 10.0, through: 120, by: 1.5) {
            for lat in stride(from: -0.1, through: 0.1, by: 0.01) {
                for lon in [-0.07, 0, 0.06] { worst = max(worst, abs(FuelLevel.level(c4: FuelLevel.reading(level: v, lat: lat, lon: lon), lat: lat, lon: lon) - v)) }
            }
        }
        let byHand = FuelLevel.level(c4: 50, lat: -5 * 0.014639, lon: -1 * 0.014639)
        check(worst < 1e-9 && abs(byHand - (50 + 5 * 5.968 + 1.576)) < 0.01,
              "a C4 reading on any slope leads back to its level-ground value (50 at −5/−1 steps → \(f1(byHand)))")
        let floorHome = FuelLevel.floor(lat: -5 * 0.014639, lon: -1 * 0.014639)
        check(abs(FuelLevel.floor(lat: 0, lon: 0) - 69.14) < 1e-9 && abs(floorHome - 60.66) < 0.1 && FuelLevel.floor(lat: 0.04, lon: 0) == 70,
              "the top stop means ≥ 69.1 L on level ground, ≥ \(f1(floorHome)) L leaning 4° to the left")
        // The two blocks: 21 05 counts from 128 in steps of 0.0146 g, 21 47 from 0 in steps of 0.02 g.
        let fine = Dash.fineTilt([123, 128, 3, 209]), coarse = Dash.tilt([252, 0, 128])
        check(fine != nil && abs(fine!.lat + 0.0732) < 1e-4 && fine!.lon == 0 && coarse?.lat == -0.08 && Dash.fineTilt([1]) == nil,
              "tilt from 21 05 and 21 47 at the same spot: −0.073 and −0.08 g")
        // On this slope the float at its top stop means at least 67.7 L.
        let floor = FuelLevel.floor(lat: slopeLat, lon: slopeLon)
        // The burned fuel lowers the level by 1.07 × what was injected; the consumption figures keep the injection.
        var kf = FuelEconomy()
        kf.sessionStarted(at: clock)
        _ = stand(&kf, seconds: 12, tank: 62)
        let k0 = kf.level.litres ?? 0, b0 = kf.burned
        _ = drive(&kf, seconds: 360, lph: 10)
        check(abs((kf.burned - b0) - 1) < 0.01 && abs((k0 - (kf.level.litres ?? 0)) - 1.07) < 0.01,
              "1 L injected: burned 1.00 L, the tank level 1.07 L lower")
        var g = FuelEconomy()
        g.sessionStarted(at: clock)
        g.odometer(1000)
        _ = stand(&g, seconds: 12, tank: 66)
        check(abs((g.level.litres ?? 0) - 66) < 0.3 && g.level.display == 66, "first level from the float on a slope (\(f1(g.level.litres)))")
        _ = drive(&g, seconds: 900, lph: 20)          // 5 L injected, 5.35 L from the tank
        check(abs((g.level.litres ?? 0) - 60.65) < 0.35, "fuel burned lowers the level (\(f1(g.level.litres)))")
        var ev = stand(&g, seconds: 30, tank: 59.85) + drive(&g, seconds: 5, lph: 6)   // the float says 0.8 L less
        let l1 = g.level.litres ?? 0
        check(l1 < 60.6 && l1 > 59.85 && kinds(ev) == [.updated], "a stop in P pulls the estimate towards the float, not all the way (\(f1(l1)))")
        ev = stand(&g, seconds: 30, tank: 53.5) + drive(&g, seconds: 5, lph: 6)       // 6.6 L off: ignored
        check(abs((g.level.litres ?? 0) - l1) < 0.1 && kinds(ev) == [.outlier], "an observation far off is ignored")
        for _ in 0..<2 { ev = stand(&g, seconds: 30, tank: 53.5) + drive(&g, seconds: 5, lph: 6) }
        check(abs((g.level.litres ?? 0) - 53.5) < 0.5 && kinds(ev) == [.reset] && refuels(ev).isEmpty,
              "three stops in a row below the estimate move it there (\(f1(g.level.litres)))")
        // Standing in D (a red light, the car creeping against the brake): read as if driving, no observation.
        let beforeD = g.level.litres ?? 0
        ev = stand(&g, seconds: 40, tank: 50, inP: false) + drive(&g, seconds: 5, lph: 0)
        check(kinds(ev).isEmpty && abs((g.level.litres ?? 0) - beforeD) < 0.01, "standing in D gives no observation (\(kinds(ev)), \(f1(beforeD)) → \(f1(g.level.litres)))")
        // The first seconds in P do not count (the fuel still moving: 16 off in the recordings).
        var st = FuelEconomy()
        st.sessionStarted(at: clock)
        _ = stand(&st, seconds: 12, tank: 60) + drive(&st, seconds: 5, lph: 0)
        ev = stand(&st, seconds: 30, tank: 59, raw: { i, l in i < 9 ? rawFor(l) + 16 : rawFor(l) }) + drive(&st, seconds: 5, lph: 0)
        check(kinds(ev) == [.updated] && abs((stops(ev).first?.observed ?? 0) - 59) < 0.3,
              "readings in the first 10 s of P are left out (\(f1(stops(ev).first?.observed)) L)")
        // Without the gear (speed 0 taken for P) a stop counts with a larger error.
        var ls = FuelEconomy()
        ls.sessionStarted(at: clock)
        _ = drive(&ls, seconds: 2, lph: 0)
        ev = stand(&ls, seconds: 30, tank: 60, inP: true, loose: true) + drive(&ls, seconds: 5, lph: 0)
        check(kinds(ev) == [.first] && abs(ls.level.variance - FuelLevel.looseVariance) < 0.01, "gear unknown: the stop counts, variance 4 L² instead of 1.44")
        // Below the range the float was seen in (level-ground C4 97 = 48.9 L) its reading is only recorded: the low
        // end of the tank runs on the fuel burned alone until the table reaches there.
        var lowEnd = FuelEconomy()
        lowEnd.sessionStarted(at: clock)
        _ = stand(&lowEnd, seconds: 12, tank: 50) + drive(&lowEnd, seconds: 1800, lph: 20)      // 10.7 L → 39.3
        ev = stand(&lowEnd, seconds: 30, tank: 38) + drive(&lowEnd, seconds: 5, lph: 6)
        check(kinds(ev) == [.outOfRange] && abs((lowEnd.level.litres ?? 0) - 39.3) < 0.4, "below 48.9 L the float is only recorded (\(f1(lowEnd.level.litres)))")

        // Refuelled while the car was off: the float is at its top stop when it answers again, more than 10 L above
        // the estimate. Nothing is entered: found at once, taken as full, kept in the fill log.
        ev = g.sessionStarted(at: clock) + stand(&g, seconds: 10, tank: 70)
        var rf = refuels(ev)
        check(g.level.display == FuelLevel.clickOffLitres && rf.count == 1 && rf[0].full && rf[0].to == FuelLevel.clickOffLitres
              && abs((rf[0].from ?? 0) - 53.5) < 0.6 && rf[0].odometer == 1000 && g.fills == rf,
              "float at the top stop, more than 10 L above the estimate: refuelled, taken as full, reported once")
        // Top phase: the float says nothing, the level is 70 L minus the fuel burned.
        _ = drive(&g, seconds: 180, lph: 20)          // 1.07 L
        ev = stand(&g, seconds: 20, tank: 69) + drive(&g, seconds: 5, lph: 6)
        check(abs((g.level.litres ?? 0) - 68.9) < 0.3 && kinds(ev) == [.pinned] && refuels(ev).isEmpty,
              "top phase: 70 L minus the fuel burned while the float sits at its stop")
        // The fill was 2 L more than a usual one: 4.3 L used, the float is still at its stop → held at what the stop means.
        ev = drive(&g, seconds: 540, lph: 20) + stand(&g, seconds: 20, tank: 68.5) + drive(&g, seconds: 5, lph: 6)
        check(abs((g.level.litres ?? 0) - floor) < 0.2 && kinds(ev) == [.held] && refuels(ev).isEmpty,
              "the float still at its stop holds the estimate up (\(f1(g.level.litres)), stop means ≥ \(f1(floor)))")
        // The float comes off the stop: its reading pulls the estimate, and how much was used since the fill is noted.
        _ = drive(&g, seconds: 360, lph: 20)          // 2.14 L
        let beforeFloat = g.level.litres ?? 0
        ev = stand(&g, seconds: 30, tank: 66.4) + drive(&g, seconds: 5, lph: 6)
        let off = stops(ev).first
        print("  float reading (C4) off its top stop: estimate \(f1(beforeFloat)) → \(f1(g.level.litres)) L (C4 says 66.4), used since the fill \(f1(off?.topFrom))–\(f1(off?.topTo)) L in all")
        let seen = off?.observed ?? 0      // 66.4 L in whole raw readings: 66.3
        check(kinds(ev) == [.updated] && abs(seen - 66.4) < 0.15 && abs((g.level.litres ?? 0) - seen) < abs(beforeFloat - seen) * 0.55,
              "first float reading after the top phase: the estimate moves about half way or more to it (\(f1(beforeFloat)) → \(f1(g.level.litres)), C4 says \(f1(seen)))")
        check(abs((off?.topFrom ?? 0) - 4.28) < 0.2 && abs((off?.topTo ?? 0) - 6.42) < 0.2 && g.level.sinceFull == nil
              && VehicleEngine.stopText(off!).contains("came off its top stop"), "litres used between the fill and the float coming off its stop are noted")

        // One stop 8 L above the estimate is not a refuel (≤ 10 L: could be an error) …
        _ = drive(&g, seconds: 2340, lph: 20) + stand(&g, seconds: 30, tank: 52) + drive(&g, seconds: 5, lph: 6)   // 13.9 L
        let l2 = g.level.litres ?? 0
        ev = stand(&g, seconds: 30, tank: 60) + drive(&g, seconds: 5, lph: 6)
        check(abs(l2 - 52) < 0.6 && abs((g.level.litres ?? 0) - l2) < 0.1 && kinds(ev) == [.outlier] && refuels(ev).isEmpty,
              "one stop 8 L above the estimate: not a refuel, the estimate stays (\(f1(g.level.litres)))")
        // … three in a row that agree are one.
        ev = []
        for _ in 0..<2 { ev += stand(&g, seconds: 30, tank: 60) + drive(&g, seconds: 5, lph: 6) }
        rf = refuels(ev)
        check(kinds(ev) == [.outlier, .refuelAgreed] && rf.count == 1 && !rf[0].full && abs(rf[0].to - 60) < 0.5
              && abs((g.level.litres ?? 0) - 60) < 0.5 && g.fills.count == 2, "three stops in a row 8 L above and agreeing: refuelled (\(f1(g.level.litres)))")
        // More than 10 L above with a float that can be read: a refuel at once, to the float's level.
        _ = drive(&g, seconds: 1680, lph: 20) + stand(&g, seconds: 30, tank: 50) + drive(&g, seconds: 5, lph: 6)    // 10 L
        ev = g.sessionStarted(at: clock) + stand(&g, seconds: 10, tank: 64)
        rf = refuels(ev)
        check(rf.count == 1 && !rf[0].full && abs(rf[0].to - 64) < 0.4 && abs((g.level.litres ?? 0) - 64) < 0.4 && g.fills.count == 3,
              "14 L above the estimate, float readable: refuelled to the float's level at once (\(f1(g.level.litres)))")

        // Float at the top stop but less than 10 L above the estimate: not a refuel; the estimate is held up to
        // what the stop means, not set to full.
        var h = FuelEconomy()
        h.sessionStarted(at: clock)
        _ = stand(&h, seconds: 12, tank: 62) + drive(&h, seconds: 5, lph: 6)
        ev = stand(&h, seconds: 20, tank: 68.5) + drive(&h, seconds: 5, lph: 6)
        check(kinds(ev) == [.held] && refuels(ev).isEmpty && h.fills.isEmpty && abs((h.level.litres ?? 0) - floor) < 0.2,
              "float at the top stop 6 L above the estimate: held up to \(f1(floor)) L, no refuel")
        // No level known and the float at its top stop: taken as full (the main screen shows 70, not a lower bound).
        var n = FuelEconomy()
        n.sessionStarted(at: clock)
        ev = stand(&n, seconds: 10, tank: 68.5)
        check(n.level.display == FuelLevel.clickOffLitres && refuels(ev).isEmpty && n.fills.isEmpty, "level unknown, float at the top: 70 L, not a refuel")
        ev += drive(&n, seconds: 5, lph: 6)
        check(kinds(ev) == [.assumedFull], "…recorded as taken for full")
        // It was not full: 3 L later the float is off its stop and pulls the estimate down.
        ev = drive(&n, seconds: 540, lph: 20) + stand(&n, seconds: 30, tank: 64) + drive(&n, seconds: 5, lph: 6)
        check(abs((n.level.litres ?? 0) - 64) < 1.5 && kinds(ev) == [.updated] && stops(ev).first?.topTo == nil,
              "the float comes off the stop: it decides most; no 'litres since the fill' without a fill seen (\(f1(n.level.litres)))")
        // Which tilt counts: the fine readings (21 05) as soon as there is one, the coarse ones (21 47) without them.
        func tilted(_ tilts: [(lat: Double, fine: Bool)], tank: Double, lat: Double) -> (o: FuelLevel.Observation?, e: FuelEconomy) {
            var x = FuelEconomy()
            x.sessionStarted(at: clock)
            let raw = Int(FuelLevel.reading(level: FuelLevel.c4(litres: tank), lat: lat, lon: 0).rounded())
            for i in 0..<12 {
                x.rpm(700, at: clock)
                x.voltage(13.5, at: clock)
                _ = x.speed(0, at: clock)
                if i < tilts.count { x.tilt(lat: tilts[i].lat, lon: 0, fine: tilts[i].fine, at: clock) }
                _ = x.sender(c4: raw, at: clock)
                clock += 1
            }
            return (stops(drive(&x, seconds: 5, lph: 0)).first, x)
        }
        let mixed = tilted([(-0.06, false), (-0.044, true), (-0.06, false), (-0.044, true)], tank: 60, lat: -0.044)
        let coarseOnly = tilted([(-0.04, false), (-0.04, false)], tank: 60, lat: -0.04)
        check(mixed.o?.lat == -0.044 && abs((mixed.e.level.litres ?? 0) - 60) < 0.3, "fine and coarse tilt readings: only the fine ones count (\(f1(mixed.e.level.litres)) L)")
        check(coarseOnly.o?.lat == -0.04 && abs((coarseOnly.e.level.litres ?? 0) - 60) < 0.3, "no fine readings: the coarse ones do (\(f1(coarseOnly.e.level.litres)) L)")
        // The car leaning further than it was ever seen (6 steps of 21 05 to the left): recorded, the estimate left alone.
        var lean = FuelEconomy()
        lean.sessionStarted(at: clock)
        _ = stand(&lean, seconds: 12, tank: 60) + drive(&lean, seconds: 5, lph: 0)
        let upright = lean.level.litres ?? 0
        for _ in 0..<30 {
            lean.rpm(700, at: clock)
            lean.voltage(13.5, at: clock)
            _ = lean.speed(0, at: clock)
            _ = lean.parked(true, at: clock)
            lean.tilt(lat: -0.13, lon: 0, fine: true, at: clock)
            _ = lean.sender(c4: 30, at: clock)
            clock += 1
        }
        ev = drive(&lean, seconds: 5, lph: 0)
        check(kinds(ev) == [.outOfRange] && abs((lean.level.litres ?? 0) - upright) < 1e-9, "leaning more than ever seen: the stop is only recorded")
        // Half an hour idling in P: the fuel idled away is counted, the float readings agree with it.
        var idl = FuelEconomy()
        idl.sessionStarted(at: clock)
        _ = stand(&idl, seconds: 1800, tank: 60, lph: 1.3)
        check(abs((idl.level.litres ?? 0) - (60 - 0.65 * 1.07)) < 0.3, "idling for half an hour: the level follows (\(f1(idl.level.litres)))")
        ev = idl.sessionStarted(at: clock) + stand(&idl, seconds: 10, tank: 60 - 0.65 * 1.07) + drive(&idl, seconds: 5, lph: 6)
        check(kinds(ev).last == .same, "same place and same float after a restart: not counted twice (\(kinds(ev)))")
        // Driving the app did not see, from the odometer (its litres × 1.07 for the tank).
        let b4 = g.level.litres ?? 0
        g.sessionStarted(at: clock)
        check(g.odometer(1040) == [.unseenDriving(km: 40, litres: 4.8)] && abs((g.level.litres ?? 0) - (b4 - 4.8 * 1.07)) < 1e-6, "driving the app did not see lowers the level")
        var rg = FuelEconomy()
        rg.sessionStarted(at: 0)
        check(rg.recentL100 == 12 && rg.rangeL100(litres: 60) == 12 && rg.rangeL100(litres: 5) == 12 && rg.rangeL100(litres: nil) == 12,
              "range uses 12 L/100km without data")
        for i in 0...1500 { rg.speed(60, at: Double(i)); rg.flow(4.8, at: Double(i)) }
        check(abs(rg.recentL100 - 8) < 0.2, "short-term consumption: the last 25 km (\(f1(rg.recentL100)))")
        check(rg.average == nil && rg.rangeL100(litres: 65) == 12 && rg.rangeL100(litres: 70.0 / 3) == 12,
              "range above a third of the tank: the long-term figure")
        check(abs(rg.rangeL100(litres: 17.5) - rg.recentL100) < 1e-9 && abs(rg.rangeL100(litres: 6) - rg.recentL100) < 1e-9,
              "range below a quarter of the tank: the last 25 km")
        let midway = (70.0 / 3 + 17.5) / 2
        check(abs(rg.rangeL100(litres: midway) - (12 + rg.recentL100) / 2) < 1e-9
              && FuelEconomy.shortShare(litres: 22) > 0 && FuelEconomy.shortShare(litres: 22) < FuelEconomy.shortShare(litres: 19),
              "in between the range slides from one to the other (\(f1(rg.rangeL100(litres: midway))) at \(f1(midway)) L)")

        // A chunk that makes no sense (nothing burned over 25 km) is not counted.
        var r = FuelEconomy()
        r.sessionStarted()
        var rejected = false
        for i in 0...1600 { for ev in r.speed(60, at: Double(i)) { if case .rejected = ev { rejected = true } } }
        check(rejected && r.chunks.isEmpty, "implausible chunk rejected")

        var rn = FuelLevel()
        rn.rpm(700, at: 0)
        let r0 = rn.running(at: 0), r29 = rn.running(at: 2.9)
        rn.rpm(700, at: 1.5); rn.rpm(700, at: 3)
        let r3 = rn.running(at: 3), rStale = rn.running(at: 4.6)
        rn.rpm(300, at: 4)
        let rLow = rn.running(at: 4)
        rn.rpm(700, at: 5); rn.rpm(700, at: 6)
        let rAgain = rn.running(at: 7.5)
        rn.rpm(700, at: 8)
        check(!r0 && !r29 && r3 && !rStale && !rLow && !rAgain && rn.running(at: 8),
              "engine running: 400 rpm or more, the reading at most 1.5 s old, for 3 s in a row")
        var ign = FuelEconomy()
        ign.sessionStarted(at: clock)
        ev = stand(&ign, seconds: 40, tank: 60, rpm: 0, volts: 12.2) + drive(&ign, seconds: 5, lph: 0)
        check(kinds(ev).isEmpty && ign.level.litres == nil, "ignition on, engine stopped: the float gives no observation")
        // The voltage correction: a reading × 13.5 ÷ the adapter's voltage within 3 s of it. At 14.1 V the float reads
        // 4 % higher; corrected, the level comes out right.
        var hv = FuelEconomy()
        hv.sessionStarted(at: clock)
        _ = drive(&hv, seconds: 5, lph: 0)
        ev = stand(&hv, seconds: 30, tank: 60, volts: 14.1) + drive(&hv, seconds: 5, lph: 0)
        let hvo = stops(ev).first
        let uncorrected = FuelLevel.litres(c4: FuelLevel.level(c4: hvo?.c4 ?? 0, lat: slopeLat, lon: slopeLon))
        print("  14.1 V: raw mean \(f1(hvo?.c4)), corrected \(f1(hvo?.corrected)) → \(f1(hvo?.observed)) L (uncorrected it would be \(f1(uncorrected)) L); stop observation: \(hvo.map(VehicleEngine.stopText) ?? "—")")
        check(kinds(ev) == [.first] && abs((hv.level.litres ?? 0) - 60) < 0.3 && abs((hvo?.volts ?? 0) - 14.1) < 1e-9
              && abs((hvo?.corrected ?? 0) - (hvo?.c4 ?? 0) * 13.5 / 14.1) < 1e-9 && uncorrected < 59.5,
              "at 14.1 V the reading is corrected to 13.5 V: 60 L, not \(f1(uncorrected)) L")
        check(hvo.map(VehicleEngine.stopText)?.contains("raw mean") == true && hvo.map(VehicleEngine.stopText)?.contains("voltage 14.10 V") == true
              && hvo.map(VehicleEngine.stopText)?.contains("corrected to 13.5 V") == true, "the stop's line has the raw mean, the voltage, the corrected value and the count")
        for (v, label) in [(nil as Double?, "no voltage read"), (15.2, "15.2 V"), (12.3, "12.3 V")] {
            var x = FuelEconomy()
            x.sessionStarted(at: clock)
            _ = drive(&x, seconds: 5, lph: 0)
            ev = stand(&x, seconds: 30, tank: 60, volts: v) + drive(&x, seconds: 5, lph: 0)
            check(kinds(ev).isEmpty && x.level.litres == nil, "\(label): the readings are not used")
        }
        // A reading takes a voltage read up to 3 s before or after it: one voltage 15 s into a 30 s stop pairs with
        // the seven readings from 12 to 18 s.
        var one = FuelEconomy()
        one.sessionStarted(at: clock)
        _ = drive(&one, seconds: 5, lph: 0)
        ev = []
        for i in 0..<30 {
            one.rpm(700, at: clock)
            ev += one.speed(0, at: clock) + one.parked(true, at: clock)
            one.tilt(lat: slopeLat, lon: slopeLon, fine: true, at: clock)
            if i == 15 { one.voltage(13.5, at: clock) }
            ev += one.sender(c4: rawFor(60), at: clock)
            clock += 1
        }
        ev += drive(&one, seconds: 5, lph: 0)
        check(stops(ev).first?.readings == 7, "a voltage within 3 s before or after a reading pairs with it (\(stops(ev).first?.readings ?? 0) readings)")
        // The top stop and the left-out values are judged on the corrected reading: a 13 at 12.6 V (13.9) is at the
        // top stop; a 16 at 13.5 V is neither (left out).
        var top = FuelEconomy()
        top.sessionStarted(at: clock)
        _ = drive(&top, seconds: 5, lph: 0)
        ev = stand(&top, seconds: 30, tank: 70, volts: 12.6, raw: { _, _ in 13 }) + drive(&top, seconds: 5, lph: 0)
        var gap = FuelEconomy()
        gap.sessionStarted(at: clock)
        _ = drive(&gap, seconds: 5, lph: 0)
        let evGap = stand(&gap, seconds: 30, tank: 66, raw: { _, _ in 16 }) + drive(&gap, seconds: 5, lph: 0)
        check(kinds(ev) == [.assumedFull] && kinds(evGap).isEmpty, "top stop at ≤ 14 corrected (13 at 12.6 V); 14–22.5 left out")
        // The stop in P has read enough (the P turns grey): 10 s in P and five readings for an observation; at the top
        // stop too. Over as soon as the car drives off.
        var re = FuelEconomy()
        re.sessionStarted(at: clock)
        _ = drive(&re, seconds: 5, lph: 0)
        _ = stand(&re, seconds: 10, tank: 60)
        let at9 = re.level.readEnough
        _ = stand(&re, seconds: 5, tank: 60)
        let at14 = re.level.readEnough
        _ = drive(&re, seconds: 1, lph: 0)
        let driving = re.level.readEnough
        _ = stand(&re, seconds: 15, tank: 70)
        check(!at9 && at14 && !driving && re.level.readEnough, "read enough: not after 9 s, after 14 s (five readings from 10 s on), not when driving, at the top stop too")
        // The stop in progress is saved with the rest: the app stopped in the middle of a stop, its observation is
        // written when the car answers next, the same as if the app had not been stopped.
        var sp = FuelEconomy()
        sp.sessionStarted(at: clock)
        _ = drive(&sp, seconds: 5, lph: 0)
        _ = stand(&sp, seconds: 20, tank: 60) + drive(&sp, seconds: 600, lph: 20)      // 3.57 L
        _ = stand(&sp, seconds: 40, tank: 55.9)                                         // the app is stopped here
        var twin = sp
        let normal = stops(twin.sessionStarted(at: clock + 300))
        let json = (try? JSONEncoder().encode(sp)) ?? Data()
        let text = String(decoding: json, as: UTF8.self)
        var reopened = (try? JSONDecoder().decode(FuelEconomy.self, from: json)) ?? FuelEconomy()
        let wasStanding = reopened.level.standing
        let later = stops(reopened.sessionStarted(at: 12))           // another day: the clock starts again
        print("  stop in progress, saved and restored: \(later.first.map(VehicleEngine.stopText) ?? "—")")
        check(text.contains("\"version\":7") && text.contains("\"stop\"") && wasStanding, "the stop in progress is in the saved state (version 7)")
        check(later.count == 1 && later[0].restored && later[0].kind == normal.first?.kind && later[0].kind == .updated
              && abs((reopened.level.litres ?? 0) - (twin.level.litres ?? -1)) < 1e-9
              && VehicleEngine.stopText(later[0]).contains("written afterwards"), "…and after a restart its observation is written, marked as made up for, with the same result")
        let v6json = #"{"version":6,"chunks":[{"km":25,"litres":3}],"burned":20,"session":5,"fills":[],"level":{"litres":61.5,"variance":0.9,"shown":62,"parked":{"c4":44,"lat":0.0146,"lon":0},"outliers":[]}}"#
        let v6 = try? JSONDecoder().decode(FuelEconomy.self, from: Data(v6json.utf8))
        check(v6 != nil && FuelEconomy.canRead(Data(v6json.utf8)) && v6!.level.litres == 61.5 && v6!.level.variance == 0.9
              && v6!.level.parked == nil && !v6!.level.standing && v6!.chunks.count == 1, "version 6 state is kept; its raw-C4 place is dropped")

        // Saved state.
        let saved = try! JSONEncoder().encode(g)
        let back = try! JSONDecoder().decode(FuelEconomy.self, from: saved)
        check(back.fills == g.fills && back.fills.count == 3 && back.burned == g.burned && back.level.litres == g.level.litres
              && back.level.display == g.level.display && back.chunks == g.chunks, "fuel state, level and the refuels found survive a restart")
        // Version 4 turned float units into litres along one line (62 units = 63 L). Its state is kept; a level
        // that came from the float moves to what the same float position means in the table (61 L → 65 L), a
        // level still counted down from a fill stays.
        func v4(_ level: String) -> FuelEconomy? {
            let json = #"{"version":4,"chunks":[{"km":25,"litres":3.98}],"burned":12,"session":4,"fills":[],"level":"# + level + "}"
            return try? JSONDecoder().decode(FuelEconomy.self, from: Data(json.utf8))
        }
        let m1 = v4(#"{"litres":60.96,"variance":0.4,"shown":61,"outliers":[4.4,4.6]}"#)
        let m2 = v4(#"{"litres":68.2,"variance":20,"shown":68,"outliers":[]}"#)
        let m3 = v4(#"{"litres":62.5,"variance":20,"shown":63,"sinceFull":7.5,"pinnedAt":7.5,"outliers":[]}"#)
        let m4 = v4(#"{"litres":40.3,"variance":0.4,"shown":40,"outliers":[]}"#)
        print("  old saved state converted: 60.96 → \(f1(m1?.level.litres)) L (shown \(f1(m1?.level.display))), 40.30 → \(f1(m4?.level.litres)) L")
        check(m1 != nil && abs((m1!.level.litres ?? 0) - 65.0) < 0.1 && m1!.level.display == 65 && m1!.chunks.count == 1 && m1!.burned == 12,
              "version 4 state is kept; a level from the float is carried over to the table (61 → 65 L)")
        check(m2?.level.litres == 68.2 && m3?.level.litres == 62.5 && m3?.level.sinceFull == 7.5 && abs((m4?.level.litres ?? 0) - 40) < 0.1,
              "a level still counted down from a fill is left alone; low in the tank the two scales agree")
        if var m = m1 {
            // The stops that follow agree with the carried-over level: no refuel is made up.
            m.sessionStarted(at: clock)
            ev = stand(&m, seconds: 12, tank: 65) + drive(&m, seconds: 5, lph: 6)
            check(kinds(ev) == [.updated] && refuels(ev).isEmpty && abs((m.level.litres ?? 0) - 65) < 0.3,
                  "after the carry-over the float agrees: no refuel made up (\(kinds(ev)))")
        }
        let v5json = #"{"version":5,"chunks":[{"km":25,"litres":3.1}],"burned":30,"session":9,"fills":[{"at":1000000000,"full":true,"burned":10,"to":70}],"#
            + #""tripKm":3,"tripLitres":0.4,"level":{"litres":66.2,"variance":0.3,"shown":66,"parked":{"float":31.5,"lat":-0.0146,"lon":0.0146},"outliers":[3.1,3.3]}}"#
        let v5 = try? JSONDecoder().decode(FuelEconomy.self, from: Data(v5json.utf8))
        check(v5 != nil && FuelEconomy.canRead(Data(v5json.utf8)) && v5!.level.litres == 66.2 && v5!.level.display == 66
              && v5!.level.parked == nil && v5!.level.variance == FuelLevel.migratedVariance && v5!.chunks.count == 1 && v5!.fills.count == 1 && v5!.burned == 30,
              "version 5 state is kept (level 66.2 L, fills, consumption); its 21 29 place is dropped, the level taken as known to 2 L")
        if var m = v5 {
            m.sessionStarted(at: clock)
            ev = stand(&m, seconds: 12, tank: 63.5) + drive(&m, seconds: 5, lph: 0)
            check(kinds(ev) == [.updated] && abs((m.level.litres ?? 0) - 63.5) < 0.8 && refuels(ev).isEmpty,
                  "the first stop in P after the update: 2.7 L lower, taken (\(kinds(ev)), \(f1(m.level.litres)) L), not an outlier")
        }
        let old = #"{"chunks":[{"km":51,"litres":6}],"chunkKm":12.5,"chunkLitres":1,"best":2,"session":4}"#
        let fresh = try? JSONDecoder().decode(FuelEconomy.self, from: Data(old.utf8))
        // Version 3 counted the level from 61 L at click-off: its litres mean something else, so it starts over too.
        let v3 = #"{"version":3,"chunks":[{"km":51,"litres":6}],"burned":12,"session":4,"level":{"litres":52,"variance":1,"outliers":[],"partialPending":false}}"#
        let fresh3 = try? JSONDecoder().decode(FuelEconomy.self, from: Data(v3.utf8))
        check(fresh != nil && fresh!.chunks.isEmpty && fresh!.fills.isEmpty && fresh!.burned == 0 && fresh!.level.litres == nil
              && fresh3 != nil && fresh3!.chunks.isEmpty && fresh3!.level.litres == nil, "economy.json from an older version starts over")

        // Lock-up from the slip.
        var lk = LockupDetector()
        let a1 = lk.update(turbine: 1450, engineRPM: 1470, speed: 55, gear: 4)
        let a2 = lk.update(turbine: 1450, engineRPM: 1480, speed: 55, gear: 4)
        let a3 = lk.update(turbine: 1450, engineRPM: 1530, speed: 56, gear: 4)   // 80 rpm: kept
        let a4 = lk.update(turbine: 1400, engineRPM: 1650, speed: 50, gear: 4)   // 250 rpm: released
        check(!a1 && a2 && a3 && !a4, "lock-up after two close readings, kept at 80 rpm, released at 250 rpm")
        var lk2 = LockupDetector()
        let low = [lk2.update(turbine: 1000, engineRPM: 1010, speed: 35, gear: 4), lk2.update(turbine: 1000, engineRPM: 1010, speed: 35, gear: 4),
                   lk2.update(turbine: 1300, engineRPM: 1310, speed: 50, gear: 3), lk2.update(turbine: 1300, engineRPM: 1310, speed: 50, gear: 3),
                   lk2.update(turbine: 0, engineRPM: 700, speed: 60, gear: 5)]
        check(!low.contains(true), "no lock-up below 40 km/h, below 4th, or without turbine speed")

        // This car charges at 13.3–13.5 V once warm (single readings of 13.2): in order down to 13.0 V.
        check(BatteryLevel.classify(volts: 14.1, engineRunning: true) == .ok
              && BatteryLevel.classify(volts: 13.2, engineRunning: true) == .ok
              && BatteryLevel.classify(volts: 13.0, engineRunning: true) == .ok
              && BatteryLevel.classify(volts: 12.9, engineRunning: true) == .warn
              && BatteryLevel.classify(volts: 12.5, engineRunning: true) == .low
              && BatteryLevel.classify(volts: 15.4, engineRunning: true) == .low
              && BatteryLevel.classify(volts: 12.6, engineRunning: false) == .ok
              && BatteryLevel.classify(volts: 12.2, engineRunning: false) == .warn
              && BatteryLevel.classify(volts: 11.8, engineRunning: false) == .low, "battery thresholds")
        var bm = BatteryMonitor()
        let seq = [bm.update(volts: 12.6, engineRunning: false), bm.update(volts: 10.4, engineRunning: false),
                   bm.update(volts: 14.2, engineRunning: true), bm.update(volts: 11.7, engineRunning: false),
                   bm.update(volts: 11.8, engineRunning: false), bm.update(volts: 12.5, engineRunning: false)]
        check(seq == [.ok, .ok, .ok, .ok, .low, .ok], "one cranking dip ignored, two low readings turn red, recovery at once (\(seq))")

        print("  fuel bar: \(Dash.fuelBlockCount) blocks of \(f1(Dash.litresPerFuelBlock)) L")
        check(Dash.fuelBlockCount == 14 && Dash.litresPerFuelBlock == 5, "fuel bar: 14 blocks of 5 L, whatever the consumption")
        func fills(_ l: Double) -> [Double] { (0..<Dash.fuelBlockCount).map { Dash.fuelBlockFill(litres: l, index: $0) } }
        check(fills(70).allSatisfy { $0 == 1 } && fills(0).allSatisfy { $0 == 0 }
              && fills(68) == Array(repeating: 1.0, count: 13) + [0.6]
              && fills(33) == Array(repeating: 1.0, count: 6) + [0.6] + Array(repeating: 0.0, count: 7)
              && fills(75).allSatisfy { $0 == 1 }, "a full tank (70 L) fills all 14 blocks; each block is 5 L")
        check(abs(Dash.rangeKm(litres: 52, l100: 12) - 433.3) < 0.1, "range")

        // The reserve (8 L) is shown apart: "57 L +8 L", "480+70 km".
        let p65 = Dash.fuelParts(litres: 65), p5 = Dash.fuelParts(litres: 5), p8 = Dash.fuelParts(litres: 8)
        check(p65.usable == 57 && p65.reserve == 8 && p8.usable == 0 && p8.reserve == 8 && p5.usable == 0 && p5.reserve == 5
              && Dash.fuelParts(litres: 0).reserve == 0, "fuel in two parts: above the reserve + the reserve")
        let r65 = Dash.rangeParts(litres: 65, l100: 12), r5 = Dash.rangeParts(litres: 5, l100: 15.9)
        print("  65 L at 12 L/100km: range \(r65.usable)+\(r65.reserve) km; 5 L at 15.9 L/100km: \(r5.usable)+\(r5.reserve) km")
        check(r65.usable == 480 && r65.reserve == 70 && r5.usable == 0 && r5.reserve == 30, "range in the same two parts, each rounded to 10 km")
        // Colours and blinking: orange from the lamp level (10 L) down, red with only the reserve left.
        check(Dash.fuelAlert(litres: 11) == .none && Dash.fuelAlert(litres: 10) == .warn && Dash.fuelAlert(litres: 9) == .warn
              && Dash.fuelAlert(litres: 8) == .alarm && Dash.fuelAlert(litres: 0) == .alarm, "fuel: orange at 10 L, red at 8 L")
        check(Dash.tempAlert(100, warn: Dash.coolantWarn, alarm: Dash.coolantAlarm) == .none
              && Dash.tempAlert(106, warn: Dash.coolantWarn, alarm: Dash.coolantAlarm) == .warn
              && Dash.tempAlert(112, warn: Dash.coolantWarn, alarm: Dash.coolantAlarm) == .alarm
              && Dash.tempAlert(104, warn: Dash.atfWarn, alarm: Dash.atfAlarm) == .none
              && Dash.tempAlert(110, warn: Dash.atfWarn, alarm: Dash.atfAlarm) == .warn
              && Dash.tempAlert(115, warn: Dash.atfWarn, alarm: Dash.atfAlarm) == .alarm, "temperatures: warn at the orange stop, alarm at the red one")
        check(BatteryLevel.ok.alert == .none && BatteryLevel.warn.alert == .warn && BatteryLevel.low.alert == .alarm
              && AlertLevel.none.blinkPeriod == nil && AlertLevel.warn.blinkPeriod == 300 && AlertLevel.alarm.blinkPeriod == 60,
              "voltage levels blink too; every 5 minutes at warn, every minute at alarm")
        // A burst is three dips of 0.4 s, 0.4 s apart, at once and then at the start of every period.
        func dims(_ from: Double, _ to: Double, period: Double) -> Int {
            var n = 0, was = false
            for k in Int(from / 0.4)...Int(to / 0.4) {       // the moments the screen asks at
                let d = Dash.blinkDimmed(elapsed: Double(k) * 0.4, period: period)
                if d && !was { n += 1 }
                was = d
            }
            return n
        }
        check(Dash.blinkDimmed(elapsed: 0, period: 60) && !Dash.blinkDimmed(elapsed: 0.4, period: 60) && Dash.blinkDimmed(elapsed: 0.8, period: 60)
              && !Dash.blinkDimmed(elapsed: 2.4, period: 60) && !Dash.blinkDimmed(elapsed: 30, period: 60) && !Dash.blinkDimmed(elapsed: -1, period: 60),
              "blinking: dimmed, lit, dimmed …, then steady")
        check(dims(0, 59.6, period: 60) == 3 && dims(0, 299.6, period: 60) == 15 && dims(0, 299.6, period: 300) == 3 && dims(0, 899.6, period: 300) == 9,
              "three blinks a burst: every minute at alarm, every 5 minutes at warn")
    }

}
