import Foundation

func misfireTests() async {
    section("Misfire counts: total read every 10 s, each cylinder as soon as it changes; App adds them up, one line when the ignition goes off")
    do {
        // The log on its own.
        var log = MisfireLog()
        check(log.about(day: { _ in "x" }) == "Misfires: not read yet", "nothing read yet")
        var r = log.read(cylinder: 0, count: 0, wall: 1000, running: true)
        check(r == MisfireLog.Read() && log.since == 1000 && log.about(day: { _ in "x" }) == "Misfires: none since x", "a count of 0 is a count")
        r = log.read(cylinder: 3, count: 2, wall: 1010, running: true)
        let again = log.read(cylinder: 3, count: 2, wall: 1020, running: true)
        let more = log.read(cylinder: 3, count: 3, wall: 1030, running: true)
        check(r.added == 2 && again.added == 0 && more.added == 1 && log.totals[3] == 3, "a counter adds what it has gone up by since it was last read")
        let line = log.takeSummary()
        check(line == [0: 0, 3: 3] && log.takeSummary() == nil, "the drive's counts are handed out once when the engine stops")
        // The engine was started again without the app seeing it: the car counts from 0, so the count is lower.
        r = log.read(cylinder: 3, count: 1, wall: 1100, running: true)
        check(r.added == 1 && r.ended == nil && log.totals[3] == 4 && log.drive == [3: 1], "a lower count is a new drive, counted in full")
        // A car that does not tell its engine's run time. The app was closed in mid-drive; 20 min later the car is
        // found running with the same count.
        r = log.read(cylinder: 3, count: 1, wall: 2300, running: true)
        check(r.added == 1 && r.ended == [3: 1] && log.totals[3] == 5, "no run time: after 5 min without a reading it is a new drive too; the old one's line is still owed")
        // Contact lost for a minute in the same drive.
        r = log.read(cylinder: 3, count: 1, wall: 2360, running: true)
        check(r.added == 0 && r.ended == nil && log.totals[3] == 5, "the same count a minute later is the same drive")
        // The engine is seen starting.
        let owed = log.engineStarted()
        r = log.read(cylinder: 3, count: 1, wall: 2400, running: true)
        check(owed == [3: 1] && r.added == 1 && log.totals[3] == 6, "a start that was seen: the counters are at 0 again")
        let copy = try? JSONDecoder().decode(MisfireLog.self, from: JSONEncoder().encode(log))
        check(copy == log, "the log survives being saved")
        let before = #"{"totals":{"0":3,"2":3},"since":1000,"drive":{"0":3,"2":3},"seenAt":2000,"reported":true}"#
        let old = try? JSONDecoder().decode(MisfireLog.self, from: Data(before.utf8))
        check(old?.totals == [0: 3, 2: 3] && old?.drive == [0: 3, 2: 3] && old?.startedAt == nil && old?.reported == true,
              "a file saved before the engine's start time was kept is still read")

        var kept = MisfireLog()
        kept.read(cylinder: 0, count: 3, wall: 5000, running: true, started: 4800)
        kept.read(cylinder: 2, count: 3, wall: 5001, running: true, started: 4800)
        let keptLine = kept.takeSummary()
        let stale0 = kept.read(cylinder: 0, count: 3, wall: 8600, running: false)
        let stale2 = kept.read(cylinder: 2, count: 3, wall: 8601, running: false)
        check(keptLine == [0: 3, 2: 3] && stale0 == MisfireLog.Read() && stale2 == MisfireLog.Read() && kept.totals == [0: 3, 2: 3],
              "the last drive's counts read again an hour later, engine off: not added a second time (\(kept.totals))")
        check(kept.takeSummary() == nil && kept.engineStarted(at: 8700) == nil, "and no second line for that drive")
        // Misfires in the last seconds before the engine was switched off, after the last read.
        var late = MisfireLog()
        late.read(cylinder: 0, count: 1, wall: 100, running: true, started: 50)
        _ = late.takeSummary()
        let l = late.read(cylinder: 0, count: 2, wall: 1000, running: false)
        check(l.added == 1 && l.ended == nil && late.totals == [0: 2] && late.engineStarted(at: 1010) == [0: 2],
              "what a counter went up by after the last read is added when the ignition is next on, and the drive's line is written again")
        // Engine off and a counter lower than the app has: the car was driven without the app in between.
        var unseen = MisfireLog()
        unseen.read(cylinder: 0, count: 3, wall: 100, running: true, started: 50)
        _ = unseen.takeSummary()
        let u = unseen.read(cylinder: 0, count: 1, wall: 90_000, running: false)
        check(u.added == 1 && u.ended == nil && unseen.totals == [0: 4] && unseen.drive == [0: 1] && unseen.engineStarted(at: 90_010) == [0: 1],
              "engine off and a lower count: a drive without the app, counted in full, with its own line")
        // Engine running: the engine computer's run time tells when it was started.
        var timed = MisfireLog()
        timed.read(cylinder: 0, count: 2, wall: 5000, running: true, started: 4000)
        let sameStart = timed.read(cylinder: 0, count: 2, wall: 6200, running: true, started: 4001)
        check(sameStart == MisfireLog.Read() && timed.totals == [0: 2] && timed.startedAt == 4000,
              "contact lost for 20 min in one drive (the same start): the count is not added again")
        let nextStart = timed.read(cylinder: 0, count: 2, wall: 9000, running: true, started: 8900)
        check(nextStart.added == 2 && nextStart.ended == [0: 2] && timed.totals == [0: 4] && timed.startedAt == 8900,
              "another start, the count happens to be the same: a new drive")
        var keyOn = MisfireLog()
        keyOn.read(cylinder: 0, count: 2, wall: 100, running: false)
        let driven = keyOn.read(cylinder: 0, count: 2, wall: 400, running: true, started: 150)
        check(driven.added == 2 && driven.ended == [0: 2] && keyOn.totals == [0: 4],
              "counts read with the ignition on, the engine started after that: a new drive")
        check(MisfireLog.summary([0: 0, 1: 0, 2: 0]) == "Misfires, this drive: none"
              && MisfireLog.summary([0: 3, 6: 2, 3: 1]) == "Misfires, this drive: cyl 3 ×1, cyl 6 ×2 (total 3)"
              && MisfireLog.summary([0: 1], drive: "previous drive") == "Misfires, previous drive: per-cylinder counts not read yet (total 1)", "the summary line")

        // On the (simulated) car, which stands still at 164–202 s and 344–382 s. First drive to 170 s: cylinder 3
        // misfires at 100 s, cylinder 6 at 130 s. Ignition off 170–200 s, a start the app sees, and the car counts
        // from 0 again: cylinder 3 at 300 s and at 345 s, five seconds before the engine stops with the ignition
        // still on (350 s); ignition off at 372 s.
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let link = SimLink()
        link.emu.engineOff = { ($0 >= 170 && $0 < 200) || $0 >= 372 }
        link.emu.cranking = { $0 >= 200 && $0 < 200.8 }
        link.emu.engineStopped = { $0 >= 350 && $0 < 372 }
        link.emu.misfireCount = { mid, t in
            let first = t < 200
            switch mid {
            case 0xA1: return first ? (t >= 130 ? 2 : t >= 100 ? 1 : 0) : (t >= 345 ? 2 : t >= 300 ? 1 : 0)
            case 0xA4: return first ? (t >= 100 ? 1 : 0) : (t >= 345 ? 2 : t >= 300 ? 1 : 0)
            case 0xA7: return first && t >= 130 ? 1 : 0
            default: return 0
            }
        }
        let store = RecordingStore(documents: tmp.appendingPathComponent("dm"), support: tmp.appendingPathComponent("sm"))
        let engine = VehicleEngine(link: link, store: store)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 400
        await engine.runForever()
        func firstSeen(_ value: String, from: Double) -> Double? { sink.vals.first { $0.name == "misfire" && $0.value == value && $0.t >= from }?.t }
        let all = sink.intervals("7E0", "06A1", after: 20).filter { $0 < 30 }
        let c3 = firstSeen("3:0B=0,0C=1", from: 0), c6 = firstSeen("6:0B=0,0C=1", from: 0), c3b = firstSeen("3:0B=0,0C=2", from: 200)
        print("  total read every \(f1(median(all))) s; cylinder 3 misfired at 100 s, read at \(f1(c3)) s; cylinder 6 at 130 s, read at \(f1(c6)) s; cylinder 3 again at 345 s, read at \(f1(c3b)) s")
        check(median(all).map { $0 > 8 && $0 < 12.5 } ?? false, "the count for all cylinders is read every 10 s")
        check(c3.map { $0 >= 100 && $0 < 115 } ?? false, "which cylinder it was is read within 15 s of a misfire, not within a minute (cylinder 3)")
        check(c6.map { $0 >= 130 && $0 < 145 } ?? false, "and again for the next one (cylinder 6)")
        check(c3b.map { $0 >= 345 && $0 < 360 } ?? false, "a misfire 5 s before the engine stops (ignition still on) is still read")
        let lines = sink.events.filter { $0.hasPrefix("Misfires") }
        for l in lines { print("  " + l) }
        check(lines == ["Misfires, this drive: cyl 3 ×1, cyl 6 ×1 (total 2)", "Misfires, this drive: cyl 3 ×2 (total 2)"],
              "one line per drive when the car stops answering")
        check(engine.misfires.totals == [0: 4, 3: 3, 6: 1], "the app's totals over both drives: cylinder 3 three times, cylinder 6 once (\(engine.misfires.totals))")
        check(store.loadMisfires()?.totals == engine.misfires.totals, "saved for the next time the app is opened")
        check(engine.misfires.about(day: { _ in "1 Jan" }) == "Misfires since 1 Jan: cyl 3 ×3, cyl 6 ×1 (total 4); of these, this drive cyl 3 ×2 (total 2)",
              "the About page's line (\(engine.misfires.about(day: { _ in "1 Jan" })))")
        // The six cylinder reads of a minute stay spread out after they were brought forward.
        let cyl = sink.raws.filter { $0.cmd.hasPrefix("06A") && $0.cmd != "06A1" && $0.t >= 140 && $0.t < 170 }.map(\.t).sorted()
        check(cyl.count >= 2 && cyl.count <= 4 && cyl.last! - cyl.first! > 5,
              "afterwards the cylinders are read spread over the minute again (\(cyl.count) reads in 30 s)")
        let runTimes = sink.vals.filter { $0.name == "run_time" }
        check(runTimes.contains { $0.t > 205 && $0.t < 240 && (Int($0.value) ?? 999) < 40 },
              "the engine's run time is read and recorded (counted from the start at 200 s)")
    }

    section("Misfire counts: after switching off the car still holds the last drive's counts, they are not added again; with the engine running, its run time tells whether it is the same drive")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        do {
            let link = SimLink()
            link.emu.engineOff = { ($0 >= 170 && $0 < 530) || $0 >= 716 }
            link.emu.engineStopped = { $0 >= 530 && $0 < 545 }
            link.emu.cranking = { $0 >= 545 && $0 < 545.8 }
            link.emu.misfireCount = { mid, t in
                if t < 545 { return mid == 0xA1 || mid == 0xA3 ? (t >= 130 ? 3 : t >= 120 ? 2 : t >= 60 ? 1 : 0) : 0 }
                return (mid == 0xA1 || mid == 0xA6) && t >= 600 ? 1 : 0
            }
            let store = RecordingStore(documents: tmp.appendingPathComponent("dk"), support: tmp.appendingPathComponent("sk"))
            let engine = VehicleEngine(link: link, store: store)
            let sink = TestSink(link.clock)
            engine.setSink(sink)
            engine.stopAt = 740
            await engine.runForever()
            let stale = sink.vals.filter { $0.name == "misfire" && $0.value == "0:0B=0,0C=3" && $0.t >= 530 && $0.t < 545 }
            let lines = sink.events.filter { $0.hasPrefix("Misfires") }
            print("  ignition on after 6 minutes (530 s): the 3 misfires left from the last drive read \(stale.count) times before the start; totals \(engine.misfires.totals)")
            for l in lines { print("  " + l) }
            check(!stale.isEmpty, "with the ignition on again the car still shows the last drive's 3")
            check(engine.misfires.totals == [0: 4, 2: 3, 5: 1], "they are not counted a second time after more than 5 min (\(engine.misfires.totals))")
            check(lines == ["Misfires, this drive: cyl 2 ×3 (total 3)", "Misfires, this drive: cyl 5 ×1 (total 1)"],
                  "one line per drive, none repeated at the start (\(lines))")
            check(store.loadMisfires()?.totals == engine.misfires.totals, "saved")
            let started = engine.misfires.startedAt.map { $0 - SimLink.wallStart }
            check(started.map { $0 > 543 && $0 < 550 } ?? false, "the second drive is known by its start at 545 s (\(f1(started)) s)")
        }
        // The engine computer silent for 6 min in mid-drive (or the phone out of reach): cylinder 4 misfires at 50 s
        // and, unseen, at 300 s. The car is found running; its run time says it is still the same start.
        do {
            let link = SimLink()
            link.emu.silent = { $0 >= 100 && $0 < 460 }
            link.emu.engineOff = { $0 >= 716 }
            link.emu.misfireCount = { mid, t in mid == 0xA1 || mid == 0xA5 ? (t >= 300 ? 2 : t >= 50 ? 1 : 0) : 0 }
            let engine = VehicleEngine(link: link, store: nil)
            let sink = TestSink(link.clock)
            engine.setSink(sink)
            engine.stopAt = 740
            await engine.runForever()
            let lines = sink.events.filter { $0.hasPrefix("Misfires") }
            let back = sink.events.contains { $0.contains("Car answering again") }
            let firstCount = sink.vals.first { $0.name == "misfire" }?.t
            let firstRunTime = sink.vals.first { $0.name == "run_time" }?.t
            print("  no answer for 6 minutes while moving: totals \(engine.misfires.totals); misfire counts first read at \(f1(firstCount)) s, run time at \(f1(firstRunTime)) s")
            for l in lines { print("  " + l) }
            check(back, "the car answers again in mid-drive")
            check(engine.misfires.totals == [0: 2, 4: 2], "the same drive after 6 min without a reading: only the new misfire is added (\(engine.misfires.totals))")
            check(lines == ["Misfires, this drive: cyl 4 ×1 (total 1)", "Misfires, this drive: cyl 4 ×2 (total 2)"],
                  "the drive's line when the car went silent, and again with the full count when it ends (\(lines))")
            check(firstRunTime != nil && firstCount != nil && firstRunTime! - firstCount! < 5,
                  "found running: the run time is asked for at once, not within its 30 s")
            let started = engine.misfires.startedAt.map { $0 - SimLink.wallStart }
            check(started.map { abs($0) < 3 } ?? false, "one start for the whole drive (\(f1(started)) s)")
        }
    }
}
