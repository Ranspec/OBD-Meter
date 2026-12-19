import Foundation

func gearTests() async {
    section("Car without 21 85: gear estimated from rpm÷road speed")
    do {
        let link = SimLink()
        link.emu.support2185 = false
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 900
        await engine.runForever()
        check(engine.gearBlockOK == false, "21 85 detected unsupported")
        let derived = sink.vals.filter { $0.name == "gear" }.map(\.value)
        let set = Set(derived)
        print("  gears estimated: \(set.sorted().joined(separator: " ")); K=\(String(format: "%.2f", engine.gearEstimator.k)) calibrated=\(engine.gearEstimator.calibrated)")
        check(set.isSuperset(of: ["D2", "D4", "D6"]), "derived gears")
        check(sink.raws.filter { $0.cmd == "010C0D" }.count >= Int(1.8 * 890), "rpm + speed twice a second for the estimate")
    }

    section("Gear read from the engine computer's 21 22 block; fallbacks when it or 21 85 does not answer (daily plan)")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        func run(support22: Bool, support85: Bool) async -> (engine: VehicleEngine, sink: TestSink, shown: [(t: Double, text: String?, derived: Bool)]) {
            let link = SimLink()
            link.emu.support2122 = support22
            link.emu.support2185 = support85
            let engine = VehicleEngine(link: link, store: nil)
            let sink = TestSink(link.clock)
            engine.setSink(sink)
            var shown: [(t: Double, text: String?, derived: Bool)] = []
            engine.onState = { st in shown.append((link.clock.t, st.gearText, st.gearDerived)) }
            engine.stopAt = 360
            await engine.runForever()
            return (engine, sink, shown)
        }
        func loopTime(_ t: Double) -> Double { t.truncatingRemainder(dividingBy: 180) }
        func cruise(_ shown: [(t: Double, text: String?, derived: Bool)]) -> [(t: Double, text: String?, derived: Bool)] {
            shown.filter { $0.t > 180 && loopTime($0.t) > 90 && loopTime($0.t) < 128 }      // the second lap, at 100 km/h
        }
        func gaps(_ sink: TestSink, _ ecu: String, _ cmd: String) -> Double? {
            let ts = sink.raws.filter { $0.ecu == ecu && $0.cmd == cmd && $0.t > 180 && loopTime($0.t) > 60 && loopTime($0.t) < 150 }.map(\.t)
            return median(zip(ts.dropFirst(), ts).map { $0 - $1 })
        }
        // 1. The transmission ECU does not answer 21 85: the gear still comes from 21 22, nothing is estimated.
        let a = await run(support22: true, support85: false)
        let aGears = Set(cruise(a.shown).map { $0.text ?? "—" })
        print("  without 21 85: at steady speed shows \(aGears.sorted().joined(separator: " ")), estimated: \(a.shown.contains { $0.derived } ? "yes" : "no"); \(a.sink.events.first { $0.contains("21 85") } ?? "")")
        check(a.engine.gear22OK == true && a.engine.gearBlockOK == false, "21 22 answers, 21 85 found unsupported")
        check(aGears == ["D6"] && !a.shown.contains { $0.derived }, "gear from 21 22, never estimated")
        check(a.sink.events.contains { $0.contains("gear read from 7E0 21 22 only") } && !a.sink.events.contains { $0.contains("estimated") },
              "said once in the recording, without falling back to the estimate")
        check(!a.sink.raws.contains { $0.ecu == "7E1" && $0.cmd == "2185" && $0.t > 120 }, "21 85 is not asked for any more")
        // 2. The engine computer does not answer 21 22: back to 21 85 once a second.
        let b = await run(support22: false, support85: true)
        let bGears = Set(cruise(b.shown).map { $0.text ?? "—" })
        print("  without 21 22: at steady speed shows \(bGears.sorted().joined(separator: " ")), 21 85 every \(f1(gaps(b.sink, "7E1", "2185"))) s; \(b.sink.events.first { $0.contains("21 22") } ?? "")")
        check(b.engine.gear22OK == false && b.engine.gearBlockOK == true, "21 22 found unsupported, 21 85 answers")
        check(bGears == ["D6"] && !b.shown.contains { $0.derived }, "gear from 21 85")
        check((gaps(b.sink, "7E1", "2185") ?? 9) < 1.15 && (gaps(b.sink, "7E1", "2185") ?? 0) > 0.85, "21 85 once a second again")
        check(!b.sink.raws.contains { $0.ecu == "7E0" && $0.cmd == "2122" && $0.t > 120 }, "21 22 is not asked for any more")
        // 3. Neither: estimated from rpm ÷ speed.
        let c = await run(support22: false, support85: false)
        let cGears = Set(cruise(c.shown).map { $0.text ?? "—" })
        print("  neither: at steady speed shows \(cGears.sorted().joined(separator: " ")), estimated: \(c.shown.contains { $0.derived } ? "yes" : "no")")
        check(c.engine.gear22OK == false && c.engine.gearBlockOK == false && cruise(c.shown).allSatisfy { $0.derived }, "neither answers: the gear is estimated")
        check(cGears == ["D6"] && c.sink.events.filter { $0.contains("estimated") }.count == 1, "sixth at 100 km/h from rpm ÷ speed, said once")
        // 4. Both (this car): 21 22 decides. The values of the two are never mixed on the screen: every gear of the
        //    way up is shown once, in order.
        let d = await run(support22: true, support85: true)
        let up = d.sink.vals.filter { $0.name == "gear" && $0.t > 180 && loopTime($0.t) > 25 && loopTime($0.t) < 80 }.map(\.value)
        print("  both: the second acceleration goes through \(up.joined(separator: " "))")
        check(up == ["D1", "D2", "D3", "D4", "D5", "D6"] || up == ["D2", "D3", "D4", "D5", "D6"], "no flipping between the two sources (got \(up))")
        check(Dash.gear22([0x00, 0x7A, 0x00, 0x03, 0x20, 0x21, 0x00]) == 4 && Dash.gear22([0x00, 0x7A, 0x00, 0x06]) == nil && Dash.gear22([0x00]) == nil,
              "21 22: 4th byte + 1; anything above 5 is not a gear")
    }

    section("Switching off: the engine computer's last answers carry no P/R/N/D, the gear does not become 1")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let link = SimLink()
        // The emulated car stands in P from 170 s of its loop on. From 192 s the answers carry no position, at
        // 195 s the ignition is off (no answers), at 230 s the car is back and driving (D).
        link.emu.blankSelector = { $0 >= 192 && $0 < 195 }
        link.emu.engineOff = { $0 >= 195 && $0 < 230 }
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        var shown: [(t: Double, text: String?, selector: String?)] = []
        engine.onState = { st in shown.append((link.clock.t, st.gearText, st.selector)) }
        engine.stopAt = 300
        await engine.runForever()
        let blanks = sink.raws.filter { $0.ecu == "7E0" && ($0.cmd == "2125" || $0.cmd == "213C25") && $0.t >= 192 && $0.t < 195 }.count
        let gears = sink.vals.filter { $0.name == "gear" }
        let parked = gears.filter { $0.t >= 185 && $0.t < 230 }.map(\.value)
        let atOff = shown.last { $0.t < 229 }
        print("  answers without a selector position: \(blanks) times; 185–230 s recorded gear changes: \(parked.isEmpty ? "none" : parked.joined(separator: " ")); "
              + "shown while off: \(atOff?.text ?? "—"); afterwards \(gears.filter { $0.t >= 230 }.prefix(3).map(\.value).joined(separator: " "))")
        check(blanks >= 1, "the car answered 21 25 without a position while it was being switched off (\(blanks))")
        check(gears.last { $0.t < 192 }?.value == "P", "parked before that: P")
        check(parked.allSatisfy { $0 == "P" } && atOff?.text == "P" && atOff?.selector == "P",
              "the gear stays P through the blank answers and while the ignition is off (not the bare number)")
        check(gears.contains { $0.t >= 230 && $0.value.hasPrefix("D") }, "back on the road: D with the gear again")
    }
}
