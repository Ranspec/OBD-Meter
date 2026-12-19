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
        link.emu.startShape = ELMEmulator.startFlare(crankEnd: 360.8)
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
        // The verdict at the end of the line: the long crank reaches 900 rpm only after 2.5 s (rough by the time
        // rule), the second start flares up as on the car (normal).
        check(starts.count == 2 && starts[0].hasSuffix(": rough") && starts[1].hasSuffix(": normal") && starts[1].contains(", 900 rpm after 0."),
              "each line ends with the verdict: the long crank rough, the normal start normal (\(starts.map { $0.suffix(40) }))")
        // The engine computer's record of each start (21 37) is read once, 10 s after the engine caught, outside
        // the plan's rounds; it is not read otherwise.
        let blocks = sink.raws.filter { $0.ecu == "7E0" && $0.cmd == "2137" }.map(\.t)
        let blockLines = sink.events.filter { $0.hasPrefix("Engine computer's record of this start (7E0 21 37)") }
        print("  21 37 read at \(blocks.map { f1($0) }.joined(separator: ", ")) s; " + blockLines.joined(separator: "; "))
        check(blocks.count == 2 && blocks[0] > 52.4 && blocks[0] < 53.5 && blocks[1] > 370.7 && blocks[1] < 371.8,
              "21 37 once per start, about 10 s after the engine caught (\(blocks.map { f1($0) }))")
        check(blockLines.count == 2 && blockLines[0].contains("engine off 540 min") && blockLines[1].contains("engine off 0 min")
              && blockLines.allSatisfy { $0.contains("intake air 30.0 °C") },
              "and one line each: the engine-off time before the start and the temperatures at it (\(blockLines))")
        // Nothing else is read before the starter's run has been recorded: engine speed, voltage, and on every
        // second round what the engine computer injects (voltage, speed, voltage, speed, injection).
        let early = sink.raws.filter { $0.t >= 40 && $0.t < 42.4 && $0.ecu != "ELM" && !["010C", "0100", "213C", "213C25"].contains($0.cmd) }
        let earlyInjection = sink.raws.filter { $0.t >= 40 && $0.t < 42.4 && ($0.cmd == "213C" || $0.cmd == "213C25") }.count
        let earlySpeed = sink.raws.filter { $0.t >= 40 && $0.t < 42.4 && $0.cmd == "010C" }.count
        check(early.isEmpty && earlyInjection >= 2 && earlyInjection * 2 <= earlySpeed + 1 && earlyInjection * 5 > earlySpeed * 2,
              "only engine speed, voltage and the injection block while the starter turns, the block on every second round (\(Set(early.map(\.cmd)).sorted()), injection \(earlyInjection) times, speed \(earlySpeed) times)")
        // The second start comes with the plan running, which reads injection and P/R/N/D in one request: the
        // start reads that same request, so the 21 25 block is on record while the starter turns.
        let crank2 = sink.raws.filter { $0.t >= 360.15 && $0.t < 360.8 }
        let both2 = crank2.filter { $0.cmd == "213C25" }, alone2 = crank2.filter { $0.cmd == "213C" }, speed2 = crank2.filter { $0.cmd == "010C" }
        print("  second start, while the starter turns (360.15–360.8 s): 21 3C 25 read \(both2.count) times, 21 3C alone \(alone2.count), speed \(speed2.count)")
        check(both2.count >= 2 && alone2.isEmpty && both2.allSatisfy { $0.data.contains("25") },
              "with the plan running the start reads the combined 21 3C 25, not 21 3C alone (\(both2.count) times)")
        check(both2.count * 2 <= speed2.count + 1 && both2.count * 5 > speed2.count * 2, "on every second round there too (\(both2.count) to \(speed2.count) speed reads)")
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
        check(running.first?.hasSuffix(": not judged (the engine already ran when the car began to answer)") == true
              && !sink2.raws.contains { $0.cmd == "2137" }, "and not judged, and 21 37 not read (no start was seen)")
    }
    await startVerdictTests()
    await startLogTests()
}

/// Readings of starts recorded on the car (seconds from the app's first sign of the starter, rpm), up to a little
/// past 900 rpm (as the start study's verdict.py rebuilds them).
private let coldNormal: [(t: Double, rpm: Double)] = [(0.06, 0), (0.15, 0), (0.23, 0), (0.33, 0), (0.41, 0), (0.49, 0), (0.66, 182),
                                                      (0.72, 262), (0.81, 871), (0.92, 1458), (0.99, 1538), (1.05, 1522)]
private let hotNormal: [(t: Double, rpm: Double)] = [(-0.21, 0), (-0.15, 0), (-0.09, 0), (-0.03, 0), (0.03, 0), (0.09, 0), (0.15, 0),
                                                     (0.21, 0), (0.27, 234), (0.33, 394), (0.39, 348), (0.45, 569), (0.51, 747),
                                                     (0.57, 970), (0.63, 972), (0.69, 1046)]
private let roughFallBack: [(t: Double, rpm: Double)] = [(-0.14, 0), (0.06, 0), (0.15, 0), (0.33, 0), (0.49, 211), (0.56, 214), (0.61, 236),
                                                         (0.73, 424), (0.80, 484), (0.85, 453), (0.99, 362), (1.06, 498), (1.12, 554),
                                                         (1.25, 625), (1.30, 782), (1.40, 980), (1.65, 1541), (1.75, 1538)]
private let slowCold: [(t: Double, rpm: Double)] = [(0.10, 0), (0.17, 0), (0.24, 0), (0.36, 0), (0.42, 156), (0.48, 182), (0.60, 188),
                                                    (0.66, 212), (0.72, 309), (0.82, 638), (0.89, 723), (0.94, 736), (1.05, 942),
                                                    (1.12, 1071), (1.19, 1170)]

func startVerdictTests() async {
    section("Start verdict: normal or rough from the readings of the start's record (shapes recorded on the car)")
    do {
        let cold = StartVerdict.judge(began: 0, readings: coldNormal)
        check(cold.rough == false && cold.to500 == 0.81 && cold.to900 == 0.92 && cold.fallBack == 0 && cold.fallFrom == nil && cold.readings == 10,
              "a cold start: 500 rpm after 0.81 s, 900 rpm after 0.92 s, no fall-back: normal (\(cold))")
        check(cold.lineSuffix == ", 900 rpm after 0.92 s: normal", "its line: \(cold.lineSuffix)")
        let hot = StartVerdict.judge(began: 0, readings: hotNormal)
        check(hot.rough == false && hot.fallBack == 46 && hot.fallFrom == 394 && hot.fallTo == 348 && hot.to900 == 0.57,
              "a hot start with the largest fall-back of the normal ones (46 rpm): normal (\(hot))")
        check(hot.lineSuffix == ", 900 rpm after 0.57 s, fell back 46 rpm (394 → 348): normal", "its line: \(hot.lineSuffix)")
        let rough = StartVerdict.judge(began: 0, readings: roughFallBack)
        check(rough.rough == true && rough.fallBack == 122 && rough.fallFrom == 484 && rough.fallTo == 362 && rough.to900 == 1.40,
              "a rough start: fell back 122 rpm, 900 rpm after 1.40 s (\(rough))")
        check(rough.lineSuffix == ", 900 rpm after 1.40 s, fell back 122 rpm (484 → 362): rough", "its line: \(rough.lineSuffix)")
        // Only the fall-back, or only the time, is enough.
        let fastFall = StartVerdict.judge(began: 0, readings: roughFallBack.map { ($0.t * 0.6, $0.rpm) })
        check(fastFall.rough == true && fastFall.to900! < 1.2, "a fall-back of 122 rpm alone (900 rpm at \(f1(fastFall.to900)) s): rough")
        // A slow climb without any fall-back: the cold start above, stretched to 900 rpm at 1.37 s.
        let slow = StartVerdict.judge(began: 0, readings: slowCold.map { ($0.t * 1.3, $0.rpm) })
        check(slow.rough == true && slow.fallBack == 0 && slow.to900! > 1.3, "a slow climb without a fall-back (900 rpm at \(f1(slow.to900)) s): rough")
        let slowOK = StartVerdict.judge(began: 0, readings: slowCold)
        check(slowOK.rough == false && slowOK.to900 == 1.05, "the slowest normal start (900 rpm at 1.05 s): normal")
        // The limits themselves: a fall-back of 80 rpm is rough, 79 is not; 900 rpm at 1.20 s is normal, later is not.
        func shape(fall: Double, at900: Double) -> [(t: Double, rpm: Double)] {
            [(0, 0), (0.1, 0), (0.3, 200), (0.4, 450), (0.5, 450 - fall), (0.6, 600), (0.7, 800), (0.9, 850), (1.1, 880), (at900, 950)]
        }
        check(StartVerdict.judge(began: 0, readings: shape(fall: 80, at900: 0.8)).rough == true
              && StartVerdict.judge(began: 0, readings: shape(fall: 79, at900: 0.8)).rough == false
              && StartVerdict.judge(began: 0, readings: shape(fall: 0, at900: 1.2)).rough == false
              && StartVerdict.judge(began: 0, readings: shape(fall: 0, at900: 1.21)).rough == true,
              "the limits: 80 rpm of fall-back, 1.2 s to 900 rpm")
        // The time counts from the first sign of the starter, not from the first reading.
        check(StartVerdict.judge(began: -0.5, readings: coldNormal).rough == true, "900 rpm 1.42 s after the first sign: rough")
        // Not judged, and why.
        let none = StartVerdict.judge(began: 0, readings: [])
        let running = StartVerdict.judge(began: 0, readings: [(0.1, 720), (0.2, 730)])
        let noSign = StartVerdict.judge(began: nil, readings: coldNormal)
        let notCaught = StartVerdict.judge(began: 0, readings: [(0.1, 0), (0.2, 210), (0.3, 220), (0.4, 215)])
        let no900 = StartVerdict.judge(began: 0, readings: [(0.1, 0), (0.2, 210), (0.4, 620), (0.5, 700), (0.6, 720), (2.6, 690)])
        let gap = StartVerdict.judge(began: 0, readings: [(0.0, 0), (0.1, 0), (0.2, 180), (0.85, 960), (0.95, 1100)])
        let late = StartVerdict.judge(began: 0, readings: [(0.5, 350), (0.6, 640), (0.65, 700), (0.7, 910)])
        let few = StartVerdict.judge(began: 0, readings: [(0.0, 0), (0.3, 250), (0.6, 960)])
        check(none.notJudged == .noRpm && running.notJudged == .alreadyRunning && noSign.notJudged == .alreadyRunning
              && notCaught.notJudged == .notCaught && no900.notJudged == .no900 && gap.notJudged == .tooFew
              && late.notJudged == .noCrankReading && few.notJudged == .tooFew
              && [none, running, noSign, notCaught, no900, gap, late, few].allSatisfy { $0.rough == nil && !$0.judged && $0.word == "not judged" },
              "not judged: no rpm, already running, no sign of the starter, not caught, no 900 rpm, a gap of 0.65 s in the climb, no reading before it, too few readings")
        check(gap.lineSuffix == ", 900 rpm after 0.85 s: not judged (too few rpm readings)" && none.lineSuffix == ": not judged (no rpm answers)",
              "a start not judged says why (\(gap.lineSuffix))")
    }
    section("Start verdict on the emulator: a rough start (a fall-back after firing) and a normal one, both read end to end")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let link = SimLink()
        // Off until 40 s, a rough start (cranking 0.6 s, then 480 rpm, back to 360, 900 rpm only after 0.8 s).
        // Off again 300–1560 s, then a normal start.
        link.emu.engineOff = { $0 < 40 || ($0 >= 300 && $0 < 1560) }
        link.emu.cranking = { ($0 >= 40 && $0 < 40.6) || ($0 >= 1560 && $0 < 1560.7) }
        let rough = ELMEmulator.startFlare(crankEnd: 40.6, fallBack: true), normal = ELMEmulator.startFlare(crankEnd: 1560.7)
        link.emu.startShape = { $0 < 1000 ? rough($0) : normal($0) }
        let support = tmp.appendingPathComponent("s-starts1")
        let store = RecordingStore(documents: tmp.appendingPathComponent("d-starts1"), support: support)
        let engine = VehicleEngine(link: link, store: store)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 1600
        await engine.runForever()
        let lines = sink.events.filter { $0.hasPrefix("Engine start") }
        for e in lines { print("  " + e) }
        let blockLines = sink.events.filter { $0.hasPrefix("Engine computer's record") }
        for e in blockLines { print("  " + e) }
        check(lines.count == 2 && lines[0].hasSuffix(": rough") && lines[0].contains(", fell back ") && lines[1].hasSuffix(": normal"),
              "the rough start is called rough (with its fall-back), the normal one normal")
        let log = store.loadStartLog()
        let e = log?.entries ?? []
        if let a = e.first { print("  first entry: \(a)") }
        check(e.count == 2 && e[0].verdict == "rough" && e[0].what == "caught" && (e[0].fallBack ?? 0) >= 80 && e[0].fallFrom != nil
              && e[1].verdict == "normal" && (e[1].to900 ?? 9) < 1.2 && e[1].why == nil,
              "both are in the start log with their verdicts (\(e.map(\.verdict)))")
        check(e.count == 2 && e[0].voltageBefore == 12.5 && e[0].voltageLowest == 10.0 && e[0].crankingRpm != nil && e[0].rpmReadings >= 20
              && e[0].to500 != nil, "with the voltages, the cranking speed and the number of rpm readings")
        // 7E0 21 37: 9 h stood before the emulator's time 0 plus 40 s; then 1260 s off (10-minute steps).
        check(e.count == 2 && e[0].offMinutes == 540 && e[1].offMinutes == 20 && e[0].coolantAtStart != nil && e[1].intakeAtStart == 30,
              "and the engine computer's engine-off time and temperatures, once read (\(e.map { $0.offMinutes ?? -1 }))")
        check(blockLines.count == 2 && blockLines[1].contains("engine off 20 min"), "one line in the recording for each")
        let wallFirst = e.first.map { $0.at.timeIntervalSince1970 - SimLink.wallStart }
        check(wallFirst != nil && wallFirst! >= 39.9 && wallFirst! < 40.5, "the entry's time is the first sign of the starter (\(f1(wallFirst)) s)")
        // Written without a recording too, and kept over a new launch.
        let link2 = SimLink()
        link2.emu.engineOff = { $0 < 40 }
        link2.emu.cranking = { $0 >= 40 && $0 < 40.7 }
        link2.emu.startShape = ELMEmulator.startFlare(crankEnd: 40.7)
        let store2 = RecordingStore(documents: tmp.appendingPathComponent("d-starts1"), support: support)
        let engine2 = VehicleEngine(link: link2, store: store2)
        engine2.stopAt = 70
        await engine2.runForever()
        let after = RecordingStore(documents: tmp.appendingPathComponent("d-starts1"), support: support).loadStartLog()?.entries ?? []
        check(after.count == 3 && Array(after.prefix(2)) == e && after[2].verdict == "normal" && after[2].offMinutes == 540,
              "without a recording the start is logged too, after the ones before (\(after.map(\.verdict)))")
        // A car that refuses 21 37: asked once, then not again on this connection; the start is still logged.
        let link3 = SimLink()
        link3.emu.engineOff = { $0 < 40 || ($0 >= 100 && $0 < 130) }
        link3.emu.engineStopped = { $0 >= 130 && $0 < 140 }
        link3.emu.cranking = { ($0 >= 40 && $0 < 40.7) || ($0 >= 140 && $0 < 140.7) }
        link3.emu.startShape = ELMEmulator.startFlare(crankEnd: 40.7)
        link3.emu.drop = ("2137", 0, 1000)
        let store3 = RecordingStore(documents: tmp.appendingPathComponent("d-starts3"), support: tmp.appendingPathComponent("s-starts3"))
        let engine3 = VehicleEngine(link: link3, store: store3)
        let sink3 = TestSink(link3.clock)
        engine3.setSink(sink3)
        engine3.stopAt = 170
        await engine3.runForever()
        let asked = sink3.raws.filter { $0.cmd == "2137" }
        let e3 = store3.loadStartLog()?.entries ?? []
        print("  21 37 not answered: asked \(asked.count) times (\(asked.map(\.data))), log \(e3.map(\.verdict))")
        check(asked.count == 2 && e3.count == 2 && e3.allSatisfy { $0.offMinutes == nil } && !sink3.events.contains { $0.hasPrefix("Engine computer's record") },
              "no answer to 21 37: skipped quietly, once per start; the starts are logged without it")
    }
}

func startLogTests() async {
    section("Start log: starts.json in Application Support (capped, kept aside when unreadable); the 21 37 block decoded")
    do {
        // 21 37 as the car sends it: coolant byte A5 (63.1 °C), intake byte 8D (48.1 °C), off-time 5 (50 min).
        var m: [UInt8] = [0x61, 0x37] + [UInt8](repeating: 0, count: 17)
        m[2] = 0xA5
        m[3] = 0x8D
        m[13] = 0x05
        let b = StartBlock(m)
        check(b == StartBlock(offMinutes: 50, coolant: 63.1, intake: 48.1), "21 37: engine off 50 min, coolant 63.1 °C, intake 48.1 °C (\(String(describing: b)))")
        m[13] = 0xFE
        check(StartBlock(m)?.offMinutes == 2540 && StartBlock(m)!.line.contains("2540 min or more"), "at its limit (2540 min) the line says so")
        check(StartBlock(Array(m.prefix(13))) == nil && StartBlock([0x61, 0x38] + m.dropFirst(2)) == nil, "a short or other answer is not taken")

        let fm = FileManager.default
        let sup = tmp.appendingPathComponent("s-startlog")
        let st = RecordingStore(documents: tmp.appendingPathComponent("d-startlog"), support: sup)
        check(st.loadStartLog() == nil && st.unreadable.isEmpty, "no log yet: nothing loaded, nothing reported")
        var log = StartLog()
        let v = StartVerdict.judge(began: 0, readings: hotNormal)
        for i in 0..<(StartLog.cap + 10) {
            log.add(StartLog.entry(at: Date(timeIntervalSince1970: 1_000_000 + Double(i) * 3600), what: "caught", verdict: v, crankingRpm: 210,
                                   voltageBefore: 12.04, voltageLowest: 8.66, rpmReadings: 16))
        }
        check(log.entries.count == StartLog.cap && log.entries.first?.at == Date(timeIntervalSince1970: 1_000_000 + 10 * 3600),
              "at most \(StartLog.cap) entries, the oldest dropped")
        check(log.entries[0].voltageBefore == 12.0 && log.entries[0].voltageLowest == 8.7 && log.entries[0].to900 == 0.57 && log.entries[0].fallBack == 46,
              "values rounded to what the readings tell")
        let last = log.entries.last!.at
        check(log.engineComputer(StartBlock(offMinutes: 120, coolant: 80, intake: 35), forStartAt: last) && log.entries.last?.offMinutes == 120
              && !log.engineComputer(StartBlock(offMinutes: 10, coolant: 1, intake: 1), forStartAt: Date(timeIntervalSince1970: 5)),
              "the engine computer's record goes with the start it was asked for, and only that one")
        st.saveStartLog(log)
        let again = RecordingStore(documents: tmp.appendingPathComponent("d-startlog"), support: sup).loadStartLog()
        check(again == log, "saved and read back unchanged")
        let text = (try? String(contentsOf: st.startLogURL, encoding: .utf8)) ?? ""
        check(text.contains("\"version\" : 1") && text.contains("\"verdict\" : \"normal\"") && text.contains("\"offMinutes\" : 120"),
              "a JSON file with a version (\(text.prefix(80))…)")
        // Unreadable: kept aside and reported, not overwritten.
        try? Data("{\"version\": 1, \"entries\": [{\"at\"".utf8).write(to: st.startLogURL)
        let st2 = RecordingStore(documents: tmp.appendingPathComponent("d-startlog"), support: sup)
        check(st2.loadStartLog() == nil, "a file cut short is not loaded")
        let bad = st2.unreadable
        check(bad.count == 1 && bad[0].file == "starts.json" && bad[0].keptAs.hasPrefix("starts-unreadable-")
              && fm.fileExists(atPath: sup.appendingPathComponent(bad[0].keptAs).path) && !fm.fileExists(atPath: st2.startLogURL.path),
              "it is moved aside and reported (\(bad))")
        try? Data("{\"version\": 2, \"entries\": []}".utf8).write(to: st2.startLogURL)
        check(st2.loadStartLog() == nil && st2.unreadable.count == 2, "a version this build does not know likewise")
    }
}
