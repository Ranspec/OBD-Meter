import Foundation

func scanTests() async {
    section("Vehicle scan + reading by the scan result")
    do {
        let link = SimLink()
        let store = RecordingStore(documents: tmp.appendingPathComponent("d2"), support: tmp.appendingPathComponent("s2"))
        let engine = VehicleEngine(link: link, store: store)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        // The car's own traffic at the plug. Made-up IDs: what the real car shows there is not known yet.
        link.emu.broadcast = [0x0B4, 0x2C4, 0x3B4, 0x620]
        link.emu.grow0B = 1500   // engine block 21 0B: one frame until then, three from then on
        engine.requestScan()
        var scanEnd = 0.0
        engine.onState = { st in if st.scan?.finished == true && scanEnd == 0 { scanEnd = link.clock.t } }
        engine.stopAt = 2400
        await engine.runForever()
        print(String(format: "  scan time (virtual) %.0f s", scanEnd))
        check(scanEnd > 0 && scanEnd < 600, "scan finished in < 10 min")
        guard let scan = store.loadLatestScan() else { check(false, "scan saved"); exit(1) }
        let keys = scan.ecus.map(\.ecu.key)
        print("  found: " + scan.ecus.map { "\($0.ecu.key)(\($0.blocks.count))" }.joined(separator: " "))
        for k in ["7E0", "7E1", "7B0", "7C0", "7C4", "780", "7D0", "7A1", "750/2A"] { check(keys.contains(k), "scan found \(k)") }
        check(scan.supports(.engine, "210B") && scan.supports(.engine, "219F"), "scan found unlisted blocks")
        check(!scan.supports(.engine, "2199"), "unsupported block not listed")
        check(store.files().contains { $0.name.hasPrefix("aurion-scan") && $0.name.hasSuffix(".csv") }, "scan csv saved")
        let heard = scan.notes.first { $0.hasPrefix("Unfiltered listen") } ?? ""
        print("  " + heard)
        check(["0B4", "2C4", "3B4", "620"].allSatisfy { heard.contains($0) } && heard.contains("buffer full"),
              "unfiltered listen: the IDs heard and the overflows are in the scan notes")
        let scanCSV = store.files().first { $0.name.hasPrefix("aurion-scan") && $0.name.hasSuffix(".csv") }
            .flatMap { try? String(contentsOf: $0.url, encoding: .utf8) } ?? ""
        let listenRows = scanCSV.split(separator: "\n").filter { $0.contains(",ATMA-ALL#") }
        check(listenRows.count >= 5 && listenRows.contains { $0.contains("2C4") } && !scanCSV.contains("DATA ERROR"),
              "unfiltered listen is in the scan file, frames unformatted (\(listenRows.count) rows)")
        check(scanCSV.contains("evt") && scanCSV.contains("Unfiltered listen"), "the summary line is in the scan file too")
        check(link.emu.formatting, "ISO-TP formatting is back on after the listen")
        let listenAt = scanCSV.split(separator: "\n").firstIndex { $0.contains(",ATMA-ALL#") } ?? 0
        let lastBlock = scanCSV.split(separator: "\n").lastIndex { $0.contains(",raw,7") } ?? .max
        check(listenAt > lastBlock, "the unfiltered listen comes after everything else in the scan")
        let after = scanEnd + 60
        check(sink.raws.contains { $0.ecu == "750/2A" && $0.cmd == "2130" && $0.t > after }, "extended-address ECU read after scan")
        check(sink.raws.contains { $0.ecu == "7A1" && $0.cmd == "2101" && $0.t > after }, "discovered ECU read after scan")
        let constant = sink.intervals("7E0", "219F", after: scanEnd + 900)
        let changing = sink.intervals("7E0", "210B", after: scanEnd + 300)
        print("  unknown blocks: constant 21 9F last interval \(f1(constant.last)) s; changing 21 0B median interval \(f1(median(changing))) s")
        if ProcessInfo.processInfo.environment["BW_TABLE"] != nil { bandwidthTable(sink, from: scanEnd + 900, to: 2400, title: "full plan after a scan") }
        if ProcessInfo.processInfo.environment["DEBUG_SCAN"] != nil {
            print("  219F read at: " + sink.raws.filter { $0.ecu == "7E0" && $0.cmd == "219F" }.map { f1($0.t) }.joined(separator: " "))
            for l in sink.stats.suffix(8) { print("  " + l) }
        }
        // The last gap can be a little under 600 s: a late read is followed by one on the original schedule.
        let constPeriod = engine.scheduler?.entry("7E0:219F")?.period
        check(constPeriod == 600 && (constant.last ?? 0) >= 540, "constant unknown block slows to 10 min (period \(f1(constPeriod)))")
        check((median(changing) ?? 99) <= 90, "changing unknown block still read about once a minute")
        // 21 0B was learned as one frame and asked for with "1". When it grows, one answer comes back cut short:
        // it is not taken for a reading, and from the next read on the request asks for all three frames.
        let grown = sink.raws.filter { $0.ecu == "7E0" && $0.cmd == "210B" && $0.t > 1500 }
        let cut = grown.filter { $0.data.split(separator: " ").count < 3 }
        print("  21 0B after it grew: read \(grown.count) times, cut short \(cut.count) time(s) (the first); count now sent \(link.emu.lastCount["210B"] ?? -1)")
        check(grown.count >= 8 && cut.count == 1 && cut.first?.t == grown.first?.t, "a grown answer is cut short exactly once")
        check(link.emu.lastCount["210B"] == 3 && engine.scheduler?.entry("7E0:210B")?.frames == 3, "then asked for with its new number of frames")
        check(engine.scheduler?.entry("7E0:210B")?.lastPayload?.count == 14 && engine.cutAnswers == 1, "the cut answer is not taken for a reading")
        check(sink.stats.filter { $0.contains(" cut=1") }.count == 1 && !sink.stats.contains { $0.contains(" cut=") && !$0.contains(" cut=1") },
              "and it shows in that minute's statistics, nowhere else")
        check(keys.contains("710"), "scan found the 710 mirror of the engine ECU")
        check(PlanBuilder.mirrors(scan)[ECU(0x710)] == .engine, "710 recognised as a mirror of 7E0")
        check(!sink.raws.contains { $0.ecu == "710" && $0.t > after }, "mirror not read after the scan")
        check(sink.infos.contains { $0.contains("skipped duplicate IDs 710=7E0") }, "skipped mirror noted in the file")
        check(sink.raws.contains { $0.ecu == "7E1" && $0.cmd == "2185" && $0.t > after }
              && !sink.raws.contains { $0.ecu == "7E0" && $0.cmd == "2185" && $0.t > after }, "gear read on 7E1 after the scan")
        check((engine.gearBlockOK == true && engine.state.gearNumber != nil) || engine.state.selector == "P", "real gear shown after the scan")
    }

    section("Unfiltered listen on a car whose plug is silent")
    do {
        let link = SimLink()
        let engine = VehicleEngine(link: link, store: nil)
        for c in ["ATE0", "ATL0", "ATS0", "ATH1", "ATCAF0"] { _ = await engine.at(c) }
        let t0 = link.clock.t
        let r = await engine.listen()
        check(r.frames == 0 && r.overflows == 0 && r.bursts == 1 && r.completed, "silent plug: one listen, nothing heard")
        check(abs(link.clock.t - t0 - 2) < 0.2, "silent plug: the listen takes 2 s (got \(f1(link.clock.t - t0)))")
        check(r.notes == ["Unfiltered listen, 2 s: nothing heard at the plug"], "silent plug: the note says so (\(r.notes))")
    }

    section("Response-count suffix: a multi-frame request that goes unanswered for a while")
    do {
        PlanBuilder.focus = .daily
        defer { PlanBuilder.focus = .all }
        let link = SimLink()
        // (21 3C on its own: the car refuses the combined request 21 3C 25, so the plan reads the two apart.)
        link.emu.combined = .refused
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        link.emu.drop = (cmd: "213C", from: 40, to: 44)   // the injection block: silent for 4 s
        engine.stopAt = 90
        await engine.runForever()
        let rows = sink.raws.filter { $0.cmd == "213C" }
        let silent = rows.filter { $0.data == "NO DATA" }
        let plain = link.emu.sentPlain["213C"] ?? 0
        print("  21 3C read \(rows.count) times, unanswered \(silent.count) times; sent without a count \(plain) times; count now sent \(link.emu.lastCount["213C"] ?? -1)")
        check(!silent.isEmpty && silent.allSatisfy { $0.t >= 40 && $0.t < 45 }, "the block is silent only while the car drops it")
        // Without a count: the first read in the record of the start, the plan's first read, every read after the
        // first silent one, and the one that gets an answer again. Everything else carries the count.
        check(plain == 2 + silent.count && plain < rows.count / 2, "after a silent read the request goes out plain until the answer is back")
        check(link.emu.lastCount["213C"] == engine.scheduler?.frames("7E0:213C") && (link.emu.lastCount["213C"] ?? 0) >= 2, "then the count is learned again")
        check(rows.last.map { $0.data != "NO DATA" && $0.t > 88 } == true, "and the block is read as before")
        check(engine.cutAnswers == 0, "a silent read is not a cut answer")
    }

    section("Listening only (without a vehicle scan)")
    for traffic in [true, false] {
        let link = SimLink()
        let dir = traffic ? "L1" : "L2"
        let store = RecordingStore(documents: tmp.appendingPathComponent("d" + dir), support: tmp.appendingPathComponent("s" + dir))
        let engine = VehicleEngine(link: link, store: store)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        if traffic { link.emu.broadcast = [0x0B4, 0x2C4, 0x3B4, 0x620] }   // made-up IDs, 50 frames a second each
        var began = 0.0, ended = 0.0, result = ""
        engine.onState = { st in
            guard let s = st.scan else { return }
            if began == 0 { began = link.clock.t }
            if s.finished && ended == 0 { ended = link.clock.t; result = s.result.map { $0.title + ": " + ($0.detail ?? "") } ?? "" }
        }
        engine.requestListen()
        engine.stopAt = 150
        await engine.runForever()
        let took = ended - began
        let csv = store.files().first { $0.name.hasPrefix("aurion-listen") }.flatMap { try? String(contentsOf: $0.url, encoding: .utf8) } ?? ""
        let rows = csv.split(separator: "\n")
        print("  " + (traffic ? "with traffic" : "silent plug") + String(format: ": time (virtual) %.1f s, ", took) + result)
        check(!store.files().contains { $0.name.hasPrefix("aurion-scan") }, "listen only: no scan was run")
        check(rows.contains { $0.contains(",7E0,010C0D,7E8") }, "listen only: rpm and speed at the start are in the file")
        check(link.emu.formatting, "listen only: ISO-TP formatting back on")
        check(sink.raws.contains { $0.ecu == "7E0" && $0.t > ended + 5 } && engine.state.rpm != nil, "listen only: normal reading resumes")
        check(!engine.listenRequested, "listen only: done once")
        if traffic {
            check(result.hasPrefix("Listen finished: 4 IDs, "), "busy plug: result on screen (\(result))")
            check(took > 12 && took < 25, "busy plug with 4 IDs: 10 s + about a second per ID (got \(f1(took)))")
            check(rows.filter { $0.contains(",ATMA-ALL#") }.count >= 100 && !csv.contains("DATA ERROR"), "busy plug: the unfiltered bursts are in the file")
            for id in ["0B4", "2C4", "3B4", "620"] {
                let own = rows.filter { $0.contains(",ATMA-\(id)#") }
                let frames = own.reduce(0) { $0 + $1.split(whereSeparator: { $0 == " " || $0 == "," }).filter { $0.hasPrefix(id) && $0.count == 19 }.count }
                check(own.count == 1 && frames == 25 && !own[0].contains("BUFFER FULL"), "busy plug: \(id) alone, 0.5 s, 25 frames (\(own.count) rows, \(frames) frames)")
            }
            let rates = sink.events.first { $0.hasPrefix("Each ID on its own") } ?? ""
            print("  " + rates)
            check(rates.contains("0B4 50/s") && rates.contains("620 50/s"), "busy plug: the rate of every ID is in the drive recording too")
            check(csv.contains("Unfiltered listen: heard") && csv.contains("Each ID on its own"), "busy plug: both summaries in the listen file")
        } else {
            check(result == "Listen finished: No traffic at the diagnostic plug.", "silent plug: result on screen (\(result))")
            check(took > 9.5 && took < 12.5, "silent plug: 10 s (got \(f1(took)))")
            check(rows.filter { $0.contains(",ATMA-ALL#") }.count == 5 && !rows.contains { $0.contains(",ATMA-0") }, "silent plug: five quiet slices, no single IDs")
            check(sink.events.contains("Unfiltered listen, 10 s: nothing heard at the plug"),
                  "silent plug: the note says so (\(sink.events.filter { $0.contains("listen") }))")
        }
    }
}
