import Foundation

func linkTests() async {
    section("Lost link, ignition off, and recovery")
    do {
        let link = SimLink()
        link.downWindows = [(200, 230)]
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 400
        await engine.runForever()
        let before = sink.raws.filter { $0.cmd == "010C0D" && $0.t < 200 }.count
        let afterR = sink.raws.filter { $0.cmd == "010C0D" && $0.t > 240 }.count
        check(before > 170 && afterR > 140, "reads before (\(before)) and after (\(afterR)) the disconnect")
        check(sink.events.contains { $0.contains("disconnected") }, "disconnect event recorded")
    }

    section("After switching off only the voltage is watched, nothing is sent to the car")
    do {
        let link = SimLink()
        link.emu.engineOff = { $0 >= 200 && $0 < 1000 }
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 1200
        await engine.runForever()
        let quietBus = sink.raws.filter { $0.ecu != "ELM" && $0.t > 330 && $0.t < 1000 }.count
        let atrv = sink.raws.filter { $0.cmd == "ATRV" && $0.t > 330 && $0.t < 1000 }.count
        let resumedAt = sink.raws.first { $0.cmd == "010C0D" && $0.t >= 1000 && !$0.data.contains("NO DATA") }?.t
        print("  ignition off 330–1000 s: requests to the car \(quietBus) in all, voltage read \(atrv) times; reading again \(f1(resumedAt.map { $0 - 1000 })) s after ignition on")
        check(quietBus == 0, "no bus requests while the engine is off (after 2 min)")
        check(atrv > 100, "adapter voltage watched while off")
        check(resumedAt != nil && resumedAt! - 1000 < 12, "reading resumes within ~10 s after engine start")
        check(sink.events.contains { $0.contains("only the adapter voltage is watched") }, "quiet-mode event recorded")
    }

    section("Voltage: also read while waiting and with the engine not started; the engine computer's own reading; unanswered 0A is asked once per connection")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let link = SimLink()
        // Ignition off until 40 s, on with the engine stopped until 55 s, running until 1500 s, off for a minute, running again.
        link.emu.engineOff = { $0 < 40 || ($0 >= 1500 && $0 < 1560) }
        link.emu.engineStopped = { $0 >= 40 && $0 < 55 }
        link.emu.support0A = false
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 1800
        await engine.runForever()
        func volts(_ from: Double, _ to: Double) -> [(t: Double, v: Double)] {
            sink.vals.filter { $0.name == "voltage" && $0.t >= from && $0.t < to }.compactMap { x in Double(x.value).map { (x.t, $0) } }
        }
        func longestGap(_ a: [(t: Double, v: Double)]) -> Double { zip(a.dropFirst(), a).map { $0.t - $1.t }.max() ?? 99 }
        let waiting = volts(3, 40), stopped = volts(42, 55), running = volts(80, 1500), off = volts(1502, 1560)
        print("  waiting (3–40 s) voltage read \(waiting.count) times, longest gap \(f1(longestGap(waiting))) s, \(f1(waiting.first?.v)) V; ignition on, not started (42–55 s) \(stopped.count) times, \(f1(stopped.first?.v)) V")
        print("  running (80–1500 s) \(running.count) times, median interval \(f1(median(zip(running.dropFirst(), running).map { $0.t - $1.t }))) s; after switching off (1502–1560 s) \(off.count) times")
        check(waiting.count >= 8 && longestGap(waiting) < 5 && waiting.allSatisfy { $0.v < 13 },
              "battery voltage read while waiting for the car (ignition off): the resting voltage is recorded")
        check(stopped.count >= 4 && longestGap(stopped) < 4 && stopped.allSatisfy { $0.v < 12.5 },
              "ignition on, engine not running: the voltage every 2 s")
        func loopTime(_ t: Double) -> Double { t.truncatingRemainder(dividingBy: 180) }
        let drivingV = running.filter { loopTime($0.t) > 25 && loopTime($0.t) < 165 }
        let parkedV = running.filter { loopTime($0.t) > 173 || loopTime($0.t) < 18 }
        let runGaps = zip(drivingV.dropFirst(), drivingV).map { $0.t - $1.t }
        let parkGaps = zip(parkedV.dropFirst(), parkedV).map { $0.t - $1.t }.filter { $0 < 20 }
        print("  engine running: median interval while moving \(f1(median(runGaps))) s (\(drivingV.count) times), in P \(f1(median(parkGaps))) s (\(parkedV.count) times)")
        check((median(runGaps) ?? 0) > 25 && (median(runGaps) ?? 99) < 35 && drivingV.count < 60, "engine running, driving: every 30 s as before, nothing extra")
        check((median(parkGaps) ?? 0) > 1.7 && (median(parkGaps) ?? 99) < 2.3, "engine running, in P: every 2 s")
        check(off.count >= 12, "after switching off: the voltage keeps being read")
        let ecuV = sink.vals.filter { $0.name == "ecu_voltage" }
        print("  voltage measured by the engine computer: recorded \(ecuV.count) times, e.g. \(ecuV.last?.value ?? "—") V (request \(PlanBuilder.mode01Command(Catalog.fuelFocusDashPIDs)))")
        check(ecuV.count >= 40 && ecuV.allSatisfy { $0.value == "13.60" }, "the engine computer's own voltage (01 42) is recorded every 30 s")
        // Service 0A: the car stays silent. Asked by the one-time reads of a recording and once by the plan, per ECU;
        // then not again while this connection lasts (the link stays up through the engine-off minute here).
        // 03 and 07 keep being asked every 10 minutes.
        func asked(_ cmd: String, _ from: Double, _ to: Double) -> Int { sink.raws.filter { $0.cmd == cmd && $0.t >= from && $0.t < to }.count }
        let early0A = asked("0A", 40, 100), later0A = asked("0A", 100, 1800), all03 = asked("03", 40, 1500)
        print("  0A: asked \(early0A) times at first, then \(later0A) times; 03 in the same time \(all03) times; stats \(sink.stats.last ?? "—")")
        check(early0A == 4 && later0A == 0 && all03 >= 6, "service 0A not answered: not asked again on this connection (03 still every 10 min)")
        check(sink.stats.last?.contains("disabled=2") == true, "the two 0A reads are counted as switched off")
    }
}
