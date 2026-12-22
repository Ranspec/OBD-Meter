import Foundation

func recordTests() async {
    section("Recording switch: files split after 30 minutes of silence, a new file when the car is back")
    do {
        final class DateClock { var d = Date(timeIntervalSince1970: 1_800_000_000) }
        let dc = DateClock()
        let store = RecordingStore(documents: tmp.appendingPathComponent("d4"), support: tmp.appendingPathComponent("s4"))
        let s = RecordingSession(store: store, start: .new, flushInterval: 0.1, clock: { dc.d }, preamble: { ["test"] })
        var newFiles = 0
        s.onNewFile = { newFiles += 1 }
        s.value("rpm", "700")
        dc.d += 600
        s.raw(ecu: "7E0", cmd: "010C0D", data: "NO DATA", ms: 100)
        let first = s.currentURL!.lastPathComponent
        dc.d += 1300
        s.raw(ecu: "ELM", cmd: "ATRV", data: "12.5V", ms: 30)
        check(s.isWaiting, "file ends after 30 min without vehicle data (wall clock)")
        check(store.readMarker()?.file == nil && store.readMarker() != nil, "switch stays on while waiting")
        dc.d += 7200
        s.event("Bluetooth disconnected")
        s.raw(ecu: "7E0", cmd: "010C0D", data: "7E806410C0AA00D00", ms: 60)
        s.value("rpm", "680")
        let second = s.currentURL?.lastPathComponent
        check(!s.isWaiting && second != nil && second != first, "new file when the car is back")
        let whole = Date(timeIntervalSince1970: 1_800_000_000)
        check(RecordingStore.stampDate(in: "aurion-scan-" + RecordingStore.stamp(whole) + "-2.csv") == whole && RecordingStore.stampDate(in: "notes.csv") == nil,
              "the time a file was opened is read back from its name")
        check(newFiles == 1, "one-time reads requested for the new file")
        s.stop(note: "test over")
        let t1 = (try? String(contentsOf: store.documents.appendingPathComponent(first), encoding: .utf8)) ?? ""
        let t2 = (try? String(contentsOf: store.documents.appendingPathComponent(second ?? "x"), encoding: .utf8)) ?? ""
        check(t1.contains("minutes (last line"), "first file ends with the 30-minute note")
        check(t2.contains("12.5V") && t2.contains("Bluetooth disconnected") && t2.contains("7E806410C0AA00D00") && t2.hasSuffix("# End: test over\n"),
              "lines written while waiting go into the new file")
        check(store.readMarker() == nil, "switch off after stop")
    }

    // MARK: - 4. Recording durability

    section("Recording files")
    do {
        let url = tmp.appendingPathComponent("rec.csv")
        let rec = try! Recorder(url: url, preamble: ["test"], appending: false, flushInterval: 0.2)
        for i in 0..<2000 { rec.raw(ecu: "7E0", cmd: "2151", data: "7E8...\(i)", ms: 50) }
        rec.event("an event with a comma, and \"quotes\" in it")
        try? await Task.sleep(nanoseconds: 600_000_000)   // no close(): simulates the app being killed
        let text = try! String(contentsOf: url, encoding: .utf8)
        let lines = text.split(separator: "\n")
        check(lines.count == 2003, "all lines on disk without close (got \(lines.count))")
        check(text.contains("\"an event with a comma, and \"\"quotes\"\" in it\""), "CSV escaping")
        let rec2 = try! Recorder(url: url, preamble: ["recording resumed"], appending: true)
        rec2.raw(ecu: "7E0", cmd: "010C0D", data: "x", ms: 1)
        rec2.close(note: "test over")
        let text2 = try! String(contentsOf: url, encoding: .utf8)
        check(text2.hasSuffix("# End: test over\n") && text2.components(separatedBy: Recorder.columns).count == 2, "append mode keeps one header")

        let store = RecordingStore(documents: tmp.appendingPathComponent("d3"), support: tmp.appendingPathComponent("s3"))
        let f = store.newURL(prefix: "aurion")
        _ = try! Recorder(url: f, preamble: ["x"], appending: false)
        store.writeMarker(.init(file: f.lastPathComponent, started: Date(), beat: Date()))
        if case .resume = store.recover() {} else { check(false, "recent marker → resume") }
        store.writeMarker(.init(file: f.lastPathComponent, started: Date(), beat: Date().addingTimeInterval(-7200)))
        if case .waiting(_, let closed) = store.recover() {
            check(closed != nil && (try! String(contentsOf: f, encoding: .utf8)).contains("ended unexpectedly"),
                  "old marker → file closed with a note, switch stays on")
        } else { check(false, "old marker → waiting") }
        store.clearMarker()

        let url3 = tmp.appendingPathComponent("rec3.csv")
        let rec3 = try! Recorder(url: url3, preamble: ["x"], appending: false, flushInterval: 0.1)
        var recreated = false
        rec3.onRecreated = { recreated = true }
        rec3.raw(ecu: "7E0", cmd: "A", data: "1", ms: 1)
        try? await Task.sleep(nanoseconds: 300_000_000)
        try? FileManager.default.removeItem(at: url3)
        rec3.raw(ecu: "7E0", cmd: "B", data: "2", ms: 1)
        try? await Task.sleep(nanoseconds: 300_000_000)
        rec3.close(note: "end")
        let t3 = (try? String(contentsOf: url3, encoding: .utf8)) ?? ""
        check(recreated && t3.contains("was deleted") && t3.contains(",B,"), "file deleted while recording is recreated")

        let zip = store.zipAll()
        check(zip != nil && (try? zip!.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0, "zip export")
    }

    section("Deleting files: only files of the list, not the one being recorded; whether the Mac has the same copy is told by the list the sync script writes")
    do {
        let fm = FileManager.default
        let store = RecordingStore(documents: tmp.appendingPathComponent("d5"), support: tmp.appendingPathComponent("s5"))
        func put(_ name: String, _ bytes: Int) { try! Data(count: bytes).write(to: store.documents.appendingPathComponent(name)) }
        func names() -> [String] { store.files().map(\.name).sorted() }
        put("aurion-20300101-080000.csv", 648)
        put("aurion-20300101-090000.csv", 668)
        put("aurion-scan-20300101-070000.json", 90)
        try! fm.createDirectory(at: store.documents.appendingPathComponent("folder.csv"), withIntermediateDirectories: true)
        try! Data("x".utf8).write(to: store.support.appendingPathComponent("economy.json"))
        check(names().count == 3, "three files in the list (got \(names()))")

        // The file being written stays; so does everything that is not a file of the list.
        check(store.delete("aurion-20300101-090000.csv", inUse: "aurion-20300101-090000.csv") == .inUse && names().count == 3,
              "the recording in progress is not deleted")
        for bad in ["../s5/economy.json", "/etc/hosts", "", ".hidden.csv", "notes.txt", "folder.csv", "missing.csv",
                    store.documents.appendingPathComponent("aurion-20300101-080000.csv").path] {
            check(store.delete(bad, inUse: nil) == .notAFile, "not deleted: \(bad.isEmpty ? "(empty)" : bad)")
        }
        check(names().count == 3 && fm.fileExists(atPath: store.support.appendingPathComponent("economy.json").path)
                  && fm.fileExists(atPath: store.documents.appendingPathComponent("folder.csv").path),
              "nothing else was touched")
        check(store.delete("aurion-20300101-080000.csv", inUse: "aurion-20300101-090000.csv") == .deleted
                  && names() == ["aurion-20300101-090000.csv", "aurion-scan-20300101-070000.json"], "a file of the list is deleted")
        check(store.delete("aurion-scan-20300101-070000.json", inUse: nil) == .deleted && names() == ["aurion-20300101-090000.csv"],
              "a scan result too")

        // The Mac's list, as tools/phone-sync.sh writes it.
        check(store.backupList() == nil, "no list yet: nothing counts as backed up")
        try! Data(#"{"checked": 1900000000, "files": {"aurion-20300101-090000.csv": 668, "gone.csv": 5}}"#.utf8).write(to: store.backupListURL)
        let list = store.backupList()
        let file = store.files()[0]
        check(list?.checked == 1900000000 && list?.files.count == 2 && list?.has(file) == true, "same name and size on the Mac: backed up")
        put("aurion-20300101-090000.csv", 700)
        check(list?.has(store.files()[0]) == false, "the recording went on after the sync (another size): not backed up")
        put("aurion-20300102-080000.csv", 10)
        check(list?.has(store.files().first { $0.name.contains("20300102") }!) == false, "a file the Mac has not seen: not backed up")
        try! Data("{broken".utf8).write(to: store.backupListURL)
        check(store.backupList() == nil, "an unreadable list counts as no list")
    }

    section("Saved state: one backup copy a day; unreadable files are kept and reported, never silently replaced by an empty state")
    do {
        let fm = FileManager.default
        let sup = tmp.appendingPathComponent("s-state")
        func open(_ day: String) -> RecordingStore {
            let s = RecordingStore(documents: tmp.appendingPathComponent("d-state"), support: sup)
            s.today = { day }
            return s
        }
        func backups(_ base: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: sup.appendingPathComponent("backup").path)) ?? []).filter { $0.hasPrefix(base) }.sorted()
        }
        var eco = FuelEconomy()
        eco.burned = 1
        var st = open("20300101")
        check(st.loadEconomy() == nil && st.unreadable.isEmpty, "no file yet: nothing loaded, nothing reported")
        st.saveEconomy(eco)
        check(backups("economy").isEmpty, "first save ever: nothing to copy yet")
        // The next day (a new launch): the first save copies what the day before left, later saves do not.
        st = open("20300102")
        eco.burned = 2
        st.saveEconomy(eco)
        eco.burned = 3
        st.saveEconomy(eco)
        check(backups("economy") == ["economy-20300102.json"], "one copy on the first save of a day (got \(backups("economy")))")
        let copy = (try? JSONSerialization.jsonObject(with: Data(contentsOf: sup.appendingPathComponent("backup/economy-20300102.json")))) as? [String: Any]
        check(copy?["burned"] as? Double == 1, "the copy holds the state the day before left (burned 1, got \(String(describing: copy?["burned"])))")
        check(st.loadEconomy()?.burned == 3, "the file itself holds the newest state")
        // Nine more days: only the newest seven copies are kept.
        for d in 3...11 {
            let s = open(String(format: "203001%02d", d))
            eco.burned = Double(d)
            s.saveEconomy(eco)
        }
        let kept = backups("economy")
        check(kept.count == RecordingStore.stateCopies && kept.first == "economy-20300105.json" && kept.last == "economy-20300111.json",
              "the newest \(RecordingStore.stateCopies) daily copies are kept (got \(kept))")
        var mis = MisfireLog()
        _ = mis.read(cylinder: 3, count: 2, wall: 1000, running: true, started: 900)
        st = open("20300112")
        st.saveMisfires(mis)
        st = open("20300113")
        st.saveMisfires(mis)
        check(backups("misfires") == ["misfires-20300113.json"], "the misfire counts get their daily copy too")

        // A file that is cut short: kept under another name and reported, not overwritten.
        try? Data("{\"version\": 5, \"burned\": 12.5, \"chun".utf8).write(to: st.economyURL)
        st = open("20300114")
        check(st.loadEconomy() == nil, "a file cut short is not loaded")
        let bad = st.unreadable
        check(bad.count == 1 && bad[0].file == "economy.json" && bad[0].keptAs.hasPrefix("economy-unreadable-")
                  && fm.fileExists(atPath: sup.appendingPathComponent(bad.first?.keptAs ?? "x").path)
                  && !fm.fileExists(atPath: st.economyURL.path),
              "it is moved aside and reported (got \(bad))")
        st.saveEconomy(FuelEconomy())
        check(((try? String(contentsOf: sup.appendingPathComponent(bad.first?.keptAs ?? "x"), encoding: .utf8)) ?? "").contains("12.5"),
              "the unreadable file is still there after the next save")
        // A file from a build this one does not know: the same (it used to be replaced by an empty state).
        try? Data("{\"version\": 99, \"burned\": 7}".utf8).write(to: st.economyURL)
        st = open("20300114")
        check(st.loadEconomy() == nil && st.unreadable.count == 1, "an unknown version is set aside and reported, too")
        check(FuelEconomy.canRead(Data("{\"version\": 4}".utf8)) && FuelEconomy.canRead(Data("{\"version\": 5}".utf8))
                  && !FuelEconomy.canRead(Data("{}".utf8)), "versions 4 and 5 are read, a file without a version is not")
        try? Data("not json".utf8).write(to: st.misfireURL)
        check(st.loadMisfires() == nil && st.unreadable.count == 2 && st.unreadable.last?.file == "misfires.json",
              "an unreadable misfire file likewise")
    }
}
