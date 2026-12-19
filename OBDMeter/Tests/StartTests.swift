import Foundation

func startTests() async {
    section("Engine start: once the voltage dips, rpm and voltage are read in quick succession and the cranking time is recorded")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let mixCmdStart = PlanBuilder.mode01Command(Catalog.mixturePIDs)
        let link = SimLink()
        // Off until 40 s, then the starter turns for 2.5 s (a long crank) before the engine runs. Off again
        // 300–360 s (the link stays up), then a normal start: 0.8 s of cranking.
        link.emu.engineOff = { $0 < 40 || ($0 >= 300 && $0 < 360) }
        link.emu.cranking = { ($0 >= 40 && $0 < 42.5) || ($0 >= 360 && $0 < 360.8) }
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 480
        await engine.runForever()
        let starts = sink.events.filter { $0.hasPrefix("Engine start") }
        for e in starts { print("  " + e) }
        func seconds(_ e: String?) -> Double? {
            guard let e = e, let a = e.range(of: "cranking about "), let b = e.range(of: " s (from the first") else { return nil }
            return Double(e[a.upperBound..<b.lowerBound])
        }
        func during(_ name: String, _ from: Double, _ to: Double, _ ok: (Double) -> Bool) -> Int {
            sink.vals.filter { $0.name == name && $0.t >= from && $0.t < to && (Double($0.value).map(ok) ?? false) }.count
        }
        let rpmReads = during("rpm", 40, 42.5) { $0 == 220 }, lowReads = during("voltage", 40, 42.5) { $0 < 10.5 }
        let seen = sink.raws.first { $0.cmd == "010C" && $0.t >= 40 }?.t
        print("  long crank (40–42.5 s): rpm first read at \(f1(seen)) s; while cranking, rpm read \(rpmReads) times, voltage \(lowReads) times")
        check(starts.count == 2, "each start leaves one line in the recording (\(starts.count))")
        check(seen != nil && seen! - 40 < 1.0, "the starter is caught within a second: the voltage step makes the app ask at once")
        check(rpmReads >= 6 && lowReads >= 6, "cranking speed and voltage are read several times a second while the starter turns")
        let long = seconds(starts.first), short = seconds(starts.last)
        check(long != nil && long! > 1.9 && long! <= 2.6 && starts[0].contains("about 220 rpm") && starts[0].contains("lowest voltage 10.0 V")
              && starts[0].contains("before the start 12.5 V"), "a 2.5 s crank: its length, the cranking speed, the lowest voltage, the voltage before")
        check(short != nil && short! > 0.3 && short! <= 0.9, "a normal 0.8 s crank after a stop with the link up (\(f1(short)) s)")
        // Nothing else is read before the starter's run has been recorded: engine speed, voltage, and on every
        // third round what the engine computer injects.
        let early = sink.raws.filter { $0.t >= 40 && $0.t < 42.4 && $0.ecu != "ELM" && !["010C", "0100", "213C"].contains($0.cmd) }
        let earlyInjection = sink.raws.filter { $0.t >= 40 && $0.t < 42.4 && $0.cmd == "213C" }.count
        check(early.isEmpty && earlyInjection >= 2 && earlyInjection * 2 < rpmReads + 2,
              "only engine speed, voltage and the injection block while the starter turns (\(Set(early.map(\.cmd)).sorted()), 21 3C \(earlyInjection) times)")
        // The record goes on for 2 s after the engine has caught, still several readings a second.
        let tailReads = sink.raws.filter { $0.cmd == "010C" && $0.t >= 42.5 && $0.t < 44.5 }.count
        check(tailReads >= 8, "and for 2 s after the engine has caught (\(tailReads) readings)")
        // Ignition on for 20 s first (nothing turning), then the starter: the float is read meanwhile, and the
        // starter's run is still recorded. Switching off (the engine spinning down) is not taken for a start.
        let link3 = SimLink()
        link3.emu.engineOff = { $0 < 30 || ($0 >= 200 && $0 < 260) }
        link3.emu.engineStopped = { $0 >= 30 && $0 < 50 }
        link3.emu.cranking = { $0 >= 50 && $0 < 51.5 }
        let engine3 = VehicleEngine(link: link3, store: nil)
        let sink3 = TestSink(link3.clock)
        engine3.setSink(sink3)
        engine3.stopAt = 200
        await engine3.runForever()
        let later = sink3.events.filter { $0.hasPrefix("Engine start") }
        for e in later { print("  started 20 s after ignition on: " + e) }
        let floatAt = sink3.raws.first { $0.ecu == "7C0" && $0.cmd == "21C4" && $0.t >= 30 }?.t
        check(floatAt != nil && floatAt! - 30 < 8, "ignition on without starting (in P): the float C4 is read within a few seconds (\(f1(floatAt.map { $0 - 30 })) s)")
        // With the ignition on the voltage is watched ten times a second, also between the reads of the plan: the
        // record begins within a few tenths of a second of the starter engaging, and gives the crank its full length.
        let caught = sink3.raws.first { $0.cmd == "010C" && $0.t >= 50 }?.t
        print("  ignition on, the starter engages at 50.00 s, quick reads begin at \(f1(caught)) s")
        check(caught != nil && caught! - 50 < 0.5, "ignition on: the starter is caught within a few tenths of a second (\(f1(caught.map { $0 - 50 })) s)")
        check(later.count == 1 && (seconds(later.first) ?? 0) > 1.2 && (seconds(later.first) ?? 9) <= 1.6 && later[0].contains("about 220 rpm")
              && later[0].contains("before the start 12.0 V"),
              "the starter turning 20 s after ignition-on is recorded too, at its full 1.5 s (\(later))")
        let stoppedReads = sink3.vals.filter { $0.name == "voltage" && $0.t >= 36 && $0.t < 50 }
        check(stoppedReads.count >= 6 && stoppedReads.count <= 10, "a steady voltage is written every 2 s only, however often it is read (\(stoppedReads.count) lines in 14 s)")
        // Started straight from "off", and the engine computer does not answer until the engine runs: the voltage
        // alone gives the starter's run (the dip, then the alternator charging).
        let link4 = SimLink()
        link4.emu.engineOff = { $0 < 30 }
        link4.emu.cranking = { $0 >= 30 && $0 < 31.5 }
        link4.emu.silent = { $0 >= 30 && $0 < 33 }
        let engine4 = VehicleEngine(link: link4, store: nil)
        let sink4 = TestSink(link4.clock)
        engine4.setSink(sink4)
        engine4.stopAt = 60
        await engine4.runForever()
        let blind = sink4.events.filter { $0.hasPrefix("Engine start") }
        for e in blind { print("  start without an answer from the engine computer: " + e) }
        func dipSeconds(_ e: String?) -> Double? {
            guard let e = e, let a = e.range(of: "voltage dip lasted about "), let b = e.range(of: " s, then back to") else { return nil }
            return Double(e[a.upperBound..<b.lowerBound])
        }
        let dipReads = sink4.vals.filter { $0.name == "voltage" && $0.t >= 30 && $0.t < 31.5 && $0.value == "10.0" }.count
        check(blind.count == 1 && (dipSeconds(blind.first) ?? 0) > 1.2 && (dipSeconds(blind.first) ?? 9) < 1.9 && blind[0].contains("lowest voltage 10.0 V")
              && blind[0].contains("before the start 12.5 V"), "no answer from the car while cranking: the voltage alone times the start (\(blind))")
        check(dipReads >= 6, "the voltage is read several times a second through it (\(dipReads) readings at 10 V)")
        check(link4.emu.timeoutLog.isEmpty && link.emu.timeoutLog.isEmpty && link3.emu.timeoutLog.isEmpty,
              "the adapter's timeout is never changed (\(link4.emu.timeoutLog))")
        // What the battery had before the start is where the voltage stood, not the last reading before the dip:
        // here it sags to 11.5 V for a moment first (seen on the car: 12.0 → 11.5 → 8.7 V), and then falls in
        // steps of less than 1 V, which still counts as the starter.
        let link5 = SimLink()
        link5.emu.engineOff = { $0 < 30 }
        link5.emu.engineStopped = { $0 >= 30 && $0 < 50.9 }
        link5.emu.cranking = { $0 >= 50.9 && $0 < 51.9 }
        link5.emu.voltage = { t in
            if t >= 50 && t < 50.3 { return 11.5 }
            if t >= 50.3 && t < 50.6 { return 10.8 }
            if t >= 50.6 && t < 50.9 { return 10.1 }
            return nil
        }
        let engine5 = VehicleEngine(link: link5, store: nil)
        let sink5 = TestSink(link5.clock)
        engine5.setSink(sink5)
        engine5.stopAt = 70
        await engine5.runForever()
        let sagged = sink5.events.filter { $0.hasPrefix("Engine start") }
        for e in sagged { print("  voltage sagging before the crank: " + e) }
        check(sagged.count == 1 && sagged[0].contains("before the start 12.0 V"), "the voltage before the start is the level it stood at (12.0 V), not a reading on its way down")
        check((seconds(sagged.first) ?? 0) > 1.0 && (seconds(sagged.first) ?? 9) < 1.9,
              "a voltage falling in small steps is still taken for the starter (\(f1(seconds(sagged.first))) s from the first 1 V below the level)")
        check(sink4.raws.contains { $0.cmd == mixCmdStart && $0.t > 35 && $0.data.hasPrefix("7E8") }, "and the session then runs as usual")
        check(blind.count == 1, "one line for the start, none added when the car answers a moment later")
        let link6 = SimLink()
        link6.emu.engineOff = { $0 < 30 }
        link6.emu.engineStopped = { $0 >= 30 && $0 < 50 }
        link6.emu.cranking = { $0 >= 50 && $0 < 51.5 }
        link6.emu.restartAt = 50.3
        let engine6 = VehicleEngine(link: link6, store: nil)
        let sink6 = TestSink(link6.clock)
        engine6.setSink(sink6)
        engine6.stopAt = 210
        link6.emu.drop = ("21C6", 175, 180)
        await engine6.runForever()
        let restarted = sink6.events.filter { $0.contains("The OBD adapter reset itself") }
        let startLine = sink6.events.filter { $0.hasPrefix("Engine start") }
        let lostCar = sink6.events.filter { $0.hasPrefix("No answer from the car (") && $0.contains("switched off") }
        let firstEcho = sink6.raws.first { $0.t >= 50.3 && ($0.data.hasPrefix("ATRV") || $0.data.hasPrefix("010C")) }?.t
        let backAt = sink6.raws.first { $0.t > (firstEcho ?? 99) && $0.cmd.hasPrefix("010C") && $0.data.hasPrefix("7E8") }?.t
        print("  OBD adapter resets while cranking (50.30 s): first echoed answer \(f1(firstEcho)) s, rpm read again \(f1(backAt)) s; " + restarted.joined(separator: "; "))
        for e in startLine { print("  " + e) }
        check(restarted.count == 1 && restarted[0].contains("; set up again"), "the adapter restarting by itself is noticed once and it is set up again (\(restarted))")
        check(firstEcho != nil && backAt != nil && backAt! - firstEcho! < 1.0, "engine speed is read again within a second of the first echoed answer (\(f1(backAt.map { $0 - (firstEcho ?? 0) })) s)")
        check(lostCar.isEmpty, "the car is not taken for switched off (\(lostCar))")
        check(startLine.count == 1 && startLine[0].contains("about 220 rpm"), "the start is still recorded with its cranking speed (\(startLine))")
        let late = sink6.raws.filter { $0.t >= 52 && $0.ecu != "ELM" }
        check(!late.isEmpty && late.allSatisfy { $0.data.hasPrefix(String(format: "%03X", (Int($0.ecu, radix: 16) ?? 0) + 8)) || $0.data == "NO DATA" },
              "after that every answer comes with its CAN ID again (\(late.filter { !$0.data.hasPrefix("7E8") }.prefix(3).map(\.data)))")
        let c6After = sink6.raws.filter { $0.ecu == "7C0" && $0.cmd == "21C6" && $0.t >= 180 && $0.t < 205 && $0.data.hasPrefix("7C8") }.count
        check(c6After >= 3 && !sink6.events.contains { $0.contains("does not answer 7C0 21C6") },
              "a block under study that has answered is still read after a few silent reads (\(c6After) answers 180–205 s)")
        // The engine already running when the app connects: said so, no crank time made up.
        let link2 = SimLink()
        let engine2 = VehicleEngine(link: link2, store: nil)
        let sink2 = TestSink(link2.clock)
        engine2.setSink(sink2)
        engine2.stopAt = 60
        await engine2.runForever()
        let running = sink2.events.filter { $0.hasPrefix("Engine start") }
        check(running.count == 1 && running[0].contains("already running") && !running[0].contains("cranking about"), "engine already running: no crank time made up (\(running))")
    }
}
