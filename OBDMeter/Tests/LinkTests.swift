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

    section("A scan or a listen asked for while the car is silent is refused, not kept for the next ignition on")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let link = SimLink()
        // Silent from the app's start until 300 s; ignition off again 600–2000 s; the Bluetooth link down 2200–2230 s.
        link.emu.engineOff = { $0 < 300 || ($0 >= 600 && $0 < 2000) }
        link.downWindows = [(2200, 2230)]
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        // (Asked at, what); the last one the moment the link is gone.
        var toAsk: [(at: Double, scan: Bool)] = [(20, true), (200, false), (610, true), (1500, true), (1520, true), (2200, true)]
        var asked: [Double] = []
        var refused: [(t: Double, text: String)] = []
        var cleared = true, scanningAt: [Double] = []
        engine.onState = { st in
            let t = link.clock.t
            if let next = toAsk.first, t >= next.at {
                toAsk.removeFirst()
                asked.append(t)
                next.scan ? engine.requestScan() : engine.requestListen()
            }
            if st.phase == .scanning { scanningAt.append(t) }
            // The main screen shows a result when it is new: `scan` was nil or unfinished in between.
            if let r = st.scan?.result { if cleared { refused.append((t, r.title + ": " + (r.detail ?? ""))) }; cleared = false } else { cleared = true }
        }
        engine.stopAt = 2400
        await engine.runForever()
        for (a, r) in zip(asked, refused) { print("  asked at \(f1(a)) s, \(f1(r.t - a)) s later: \(r.text)") }
        check(refused.count == 6, "every request is answered on the screen, the same answer twice included (got \(refused.count) of 6)")
        check(zip(asked, refused).allSatisfy { $1.t - $0 >= 0 && $1.t - $0 < 10 }, "the answer comes within 10 s")
        check(refused.map { $0.text.hasPrefix("Scan not started") } == [true, false, true, true, true, true] && refused.dropFirst().first?.text.hasPrefix("Listen not started") == true,
              "the answer names what was asked for")
        check(refused.prefix(5).allSatisfy { $0.text.contains("The car does not answer") } && refused.last?.text.contains("The adapter is not ready") == true, "and why")
        check(scanningAt.isEmpty && !engine.scanRequested && !engine.listenRequested, "no scan begins later by itself (\(scanningAt.count) states in scan)")
        check(sink.events.filter { $0.contains("not started: ") }.count == 6, "the refusals are in the recording")
        let live = sink.raws.filter { $0.cmd.hasPrefix("010C0D") && $0.data.hasPrefix("7E8") }
        check(live.contains { $0.t > 300 && $0.t < 320 } && live.contains { $0.t > 2000 && $0.t < 2020 }, "reading starts as usual at the next ignition on")
        let quietBus = sink.raws.filter { $0.ecu != "ELM" && $0.t > 750 && $0.t < 1990 }
        print("  requests to the car while it was silent (750–1990 s, asked twice): \(quietBus.count)")
        check(quietBus.count <= 4, "the car is asked once more per request, nothing else")
    }

    section("The fuel accounting is saved when the car goes silent, when the link is lost and when the app is closed")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        func same(_ a: FuelEconomy, _ b: FuelEconomy?) -> Bool {
            guard let b = b else { return false }
            return abs(a.burned - b.burned) < 1e-6 && abs(a.tripKm - b.tripKm) < 1e-6 && abs(a.tripLitres - b.tripLitres) < 1e-6
        }
        for (name, at, cut) in [("ignition off", 620.0, false), ("ignition off", 655, false), ("link lost", 620, true), ("link lost", 655, true)] {
            let dir = "eco-\(cut)-\(Int(at))"
            let link = SimLink()
            let store = RecordingStore(documents: tmp.appendingPathComponent("d" + dir), support: tmp.appendingPathComponent("s" + dir))
            let engine = VehicleEngine(link: link, store: store)
            engine.setSink(TestSink(link.clock))
            if cut { link.downWindows = [(at, 9999)] } else { link.emu.engineOff = { $0 >= at } }
            engine.stopAt = at + 20
            await engine.runForever()
            let file = store.loadEconomy()
            print(String(format: "  %@ at %.0f s: burned %.4f L, in the file %.4f L; trip %.3f km, in the file %.3f km", name, at,
                         engine.economy.burned, file?.burned ?? -1, engine.economy.tripKm, file?.tripKm ?? -1))
            check(engine.economy.burned > 0.1 && same(engine.economy, file), "\(name) at \(Int(at)) s: the file has everything")
        }
        // The app closed in the middle of a drive: only `saveBeforeExit` is called, from another thread.
        let link = SimLink()
        let store = RecordingStore(documents: tmp.appendingPathComponent("deco-exit"), support: tmp.appendingPathComponent("seco-exit"))
        let engine = VehicleEngine(link: link, store: store)
        engine.setSink(TestSink(link.clock))
        var behind = false, saved = false, checked = false
        engine.onState = { _ in
            guard !checked, link.clock.t >= 655 else { return }
            checked = true
            behind = !same(engine.economy, store.loadEconomy())
            engine.saveBeforeExit()
            saved = same(engine.economy, store.loadEconomy())
        }
        engine.stopAt = 660
        await engine.runForever()
        check(checked && behind && saved, "app closed while driving: the file was behind (\(behind)) and has everything after `saveBeforeExit` (\(saved))")
    }

    section("Which message the top line of the main screen shows")
    do {
        let mil = Notice("Check engine", level: .alarm), signing = Notice("App expires", level: .warning), storage = Notice("Storage", level: .warning)
        let done = Notice("Scan finished"), refused = Notice("Scan not started", level: .warning)
        func titles(_ s: [Notice], _ m: Notice?, _ fresh: Bool) -> [String] { Notice.ordered(s, message: m, fresh: fresh).map(\.title) }
        check(titles([signing, storage, mil], nil, false) == ["Check engine", "App expires", "Storage"], "the most serious first, equal ones in the order given")
        check(titles([signing, mil], done, true) == ["Scan finished", "Check engine", "App expires"], "a message that has just come up goes in front of everything")
        check(titles([signing, mil], done, false) == ["Check engine", "App expires", "Scan finished"], "a few seconds later it takes its own place")
        check(titles([signing, mil], refused, false) == ["Check engine", "Scan not started", "App expires"], "in front of the standing ones of the same level")
        check(titles([], nil, true).isEmpty && titles([], done, false) == ["Scan finished"], "nothing to show; only the message")
    }

    section("The reason of a lost Bluetooth link in words")
    do {
        func cb(_ code: Int) -> NSError { NSError(domain: "CBErrorDomain", code: code) }
        check(LinkLoss.text(cb(6)) == "the adapter fell silent: out of range or without power (CBErrorDomain 6)", "timeout: \(LinkLoss.text(cb(6)))")
        check(LinkLoss.text(cb(7)) == "the adapter ended the connection (CBErrorDomain 7)", "ended by the adapter: \(LinkLoss.text(cb(7)))")
        check(LinkLoss.text(cb(99)) == "CBErrorDomain 99" && LinkLoss.text(NSError(domain: "CBATTErrorDomain", code: 6)) == "CBATTErrorDomain 6", "an unknown number or domain is given as it is")
        check(LinkLoss.text(nil) == "ended by the app", "no error: the app ended it")
    }
}
