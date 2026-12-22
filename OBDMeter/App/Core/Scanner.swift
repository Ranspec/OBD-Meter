import Foundation

/// What a listen at the diagnostic plug heard.
struct BusListen {
    /// Frames seen per CAN ID.
    var ids: [UInt16: Int] = [:]
    var frames = 0
    /// How often the listen was started, and how often the adapter stopped by itself because it could not keep up.
    var bursts = 0
    var overflows = 0
    /// Time the adapter actually spent listening.
    var seconds = 0.0
    /// False: the adapter stopped answering, the link dropped or the user cancelled before the time was up.
    var completed = false
    /// The adapter refused to switch its ISO-TP formatting off (frames may then carry "<DATA ERROR").
    var formatted = false

    /// Lines for the scan summary and the file (for a listen without an ID filter).
    var notes: [String] {
        var out: [String] = []
        if frames == 0 && overflows > 0 {
            out.append("Unfiltered listen: there is traffic at the plug (adapter buffer full \(overflows) times), but no complete frame could be read")
        } else if frames == 0 {
            out.append(completed ? "Unfiltered listen, \(Int(seconds.rounded())) s: nothing heard at the plug"
                                 : "The listen without a filter was not completed (not supported by the adapter, or no answer): nothing heard")
        } else {
            var s = "Unfiltered listen: heard \(frames) frames, \(ids.count) different IDs: " + ids.keys.sorted().map(Hex.h3).joined(separator: " ")
            if overflows > 0 { s += " (adapter buffer full \(overflows) times, ID list may be incomplete)" }
            if !completed { s += " (listen not completed)" }
            out.append(s)
        }
        if formatted { out.append("Adapter refuses ATCAF0: frames heard may carry <DATA ERROR") }
        return out
    }
}

extension VehicleEngine {
    /// Listens to the bus until it has listened for `seconds` in all, with whatever ID filter the caller has set (ATCF/ATCM): nothing is sent,
    /// the adapter does not even acknowledge frames (ELM327 monitoring is silent). The caller switches the
    /// adapter's ISO-TP formatting off first (ATCAF0): the car's own traffic is not ISO-TP and would otherwise be
    /// flagged "<DATA ERROR".
    /// A cheap adapter cannot keep up with a busy 500 kbit/s bus: it prints a few frames, says BUFFER FULL and
    /// stops by itself. The listen is then started again until the time is used up (at most `maxBursts` times),
    /// so without a filter the IDs seen are a sample, not a complete list. A quiet listen is cut into slices of
    /// 2 s. Every start is written to the scan file as "<name>#nn" rows (at most 80 frames per row).
    func listen(seconds: Double = 2, maxBursts: Int = 40, name: String = "ATMA-ALL",
                tick: ((Double) -> Void)? = nil) async -> BusListen {
        var out = BusListen()
        var interrupted = false
        while out.bursts < maxBursts {
            guard !scanCancelled, !stopped else { break }
            let left = seconds - out.seconds
            guard left > 0.1 else { out.completed = true; break }
            // After a listen that had to be interrupted, one ordinary command first: the link re-synchronises
            // with the adapter before it (the pattern every scan so far has used after its listen).
            if interrupted, !(await at("ATE0")) { break }
            let slice = min(left, 2)
            let r = await link.monitor(seconds: slice)
            if r.status == .disconnected { break }
            out.bursts += 1
            // Interrupted when the slice was up: the rest of `duration` is the adapter emptying its buffer.
            out.seconds += min(r.duration, slice)
            let p = ELMParser.parse(r.text)
            for f in p.frames { out.ids[f.id, default: 0] += 1 }
            out.frames += p.frames.count
            let overflow = p.textLines.contains { $0.uppercased().contains("BUFFER FULL") }
            if overflow { out.overflows += 1 }
            interrupted = !overflow

            let row = String(format: "%@#%02d", name, out.bursts)
            let hex = p.frames.map { Hex.h3($0.id) + Hex.string($0.data) }
            var rows = stride(from: 0, to: hex.count, by: 80).map { hex[$0..<min($0 + 80, hex.count)].joined(separator: " ") }
            if rows.isEmpty { rows = [""] }
            let tail = p.textLines.joined(separator: " ")
            if !tail.isEmpty { rows[rows.count - 1] += (rows[rows.count - 1].isEmpty ? "" : " ") + tail }
            for text in rows { scanSink?.raw(ecu: "ELM", cmd: row, data: text, ms: Int(r.duration * 1000)) }
            tick?(min(1, out.seconds / seconds))

            if r.status == .timeout { break }   // the adapter did not stop when told to
            // Back at the prompt long before the slice was up, with nothing heard and no overflow: the adapter
            // refused the command (or does not monitor at all). Asking again would only repeat that.
            if p.frames.isEmpty && !overflow && r.duration < slice - 0.2 { break }
        }
        if out.bursts >= maxBursts { out.completed = true }
        return out
    }

    /// Formatting back on after a listen, or every request after it would go out without its length byte.
    /// An adapter that will not confirm is reset (the reset switches it on again).
    func restoreFormatting() async {
        var restored = await at("ATCAF1")
        if !restored { restored = await at("ATCAF1") }
        if !restored { _ = await initAdapter() }
    }

    /// How long "Listen to bus" listens without a filter, how many of the IDs heard it then listens to one at a
    /// time, and for how long each.
    static let listenAllSeconds = 10.0
    static let listenEachSeconds = 0.5
    static let listenMaxIDs = 64

    func runListen() async {
        let start = Date()
        setPhase(.scanning)
        var rec: Recorder?
        if let store = store {
            rec = try? Recorder(url: store.newURL(prefix: "aurion-listen"),
                                preamble: ["OBD Meter bus listen (receive only)",
                                           "Start \(ISO8601DateFormatter().string(from: start))",
                                           "Adapter \(adapterInfo)"], appending: false)
        }
        scanSink = rec
        sink?.event("Listening to the bus")
        func progress(_ f: Double) {
            state.scan = ScanProgress(title: "Listening", stage: "Listening to the bus", fraction: max(0, min(1, f)))
            publish(force: true)
        }
        func alive() -> Bool { !scanCancelled && !stopped && link.isConnected && consecutiveTimeouts < 3 }

        progress(0.01)
        for c in ["ATI", "ATRV"] { _ = await exec(c, ecu: nil, record: c) }
        if await setHeader(.engine) { _ = await exec("010C0D", ecu: .engine) }
        header = nil

        var notes: [String] = []
        var all = BusListen()
        if alive() {
            let unformatted = await at("ATCAF0")
            _ = await at("ATCF000")
            _ = await at("ATCM000")
            all = await listen(seconds: Self.listenAllSeconds, maxBursts: 200) { progress(0.02 + 0.18 * $0) }
            all.formatted = !unformatted
            notes += all.notes

            let ids = Array(all.ids.keys.sorted().prefix(Self.listenMaxIDs))
            var rates: [String] = []
            for (i, id) in ids.enumerated() {
                guard alive(), await at("ATCF" + Hex.h3(id)), await at("ATCM7FF") else { break }
                let one = await listen(seconds: Self.listenEachSeconds, maxBursts: 6, name: "ATMA-" + Hex.h3(id))
                if one.seconds > 0 {
                    // "+" : the adapter overflowed even on this one ID, so the true rate is higher.
                    rates.append("\(Hex.h3(id)) \(Int((Double(one.frames) / one.seconds).rounded()))/s" + (one.overflows > 0 ? "+" : ""))
                }
                progress(0.2 + 0.78 * Double(i + 1) / Double(ids.count))
            }
            if !rates.isEmpty { notes.append("Each ID on its own (for \(Self.listenEachSeconds) s each): " + rates.joined(separator: ", ")) }
            if all.ids.count > ids.count { notes.append("Heard \(all.ids.count) IDs; only the \(ids.count) lowest were listened to one by one") }
            _ = await at("ATCF000")
            _ = await at("ATCM000")
            _ = await at("ATAR")
            await restoreFormatting()
        }

        let complete = alive() && all.completed
        if !complete {
            notes.append(scanCancelled ? "listen cancelled" : (link.isConnected ? "adapter not answering, listen aborted" : "Bluetooth disconnected, listen aborted"))
        }
        for n in notes {
            rec?.event(n)
            sink?.event(n)
        }
        rec?.close(note: complete ? "listen finished" : "listen not finished")
        scanSink = nil
        clearListenRequest()
        header = nil
        state.scan = .done(!complete ? Notice("Listen incomplete", detail: "The partial result is saved.", level: .warning)
            : all.frames == 0 && all.overflows == 0 ? Notice("Listen finished", detail: "No traffic at the diagnostic plug.")
            : Notice("Listen finished", detail: "\(all.ids.count) IDs, \(all.frames) frames heard."))
        publish(force: true)
    }
}

/// "Scan vehicle": find every ECU and every $21 block this car answers. Read-only requests only
/// ($01 $03 $06 $07 $09 $0A $21 $22). Takes a few minutes; also keeps ≥ 30 % idle.
extension VehicleEngine {
    func runScan() async {
        let start = Date()
        setPhase(.scanning)
        var rec: Recorder?
        var csvName = "aurion-scan-\(RecordingStore.stamp(start)).csv"
        if let store = store {
            let url = store.newURL(prefix: "aurion-scan")
            csvName = url.lastPathComponent
            rec = try? Recorder(url: url, preamble: ["OBD Meter scan",
                                                    "Start \(ISO8601DateFormatter().string(from: start))",
                                                    "Adapter \(adapterInfo)"], appending: false)
        }
        scanSink = rec
        sink?.event("Scanning the car")
        var notes: [String] = []

        func progress(_ stage: String, _ f: Double) {
            state.scan = ScanProgress(title: "Scanning", stage: stage, fraction: max(0, min(1, f)))
            publish(force: true)
        }
        func alive() -> Bool { !scanCancelled && !stopped && link.isConnected && consecutiveTimeouts < 3 }

        // 1. Basic information.
        progress("Basic information", 0.01)
        for c in ["ATI", "AT@1", "ATDP", "ATRV"] { _ = await exec(c, ecu: nil, record: c) }
        var m01: [String: [UInt8]] = [:]
        for ecu in [ECU.engine, ECU.trans] { m01[ecu.key] = await readBitmap(ecu, service: 0x01).sorted() }
        let m06 = await readBitmap(.engine, service: 0x06)
        let m09 = await readBitmap(.engine, service: 0x09)
        if await setHeader(.engine) {
            for info in [0x02, 0x04, 0x06, 0x0A] as [UInt8] where m09.contains(info) {
                _ = await exec("09" + Hex.h2(info), ecu: .engine, timeout: 3)
            }
            for c in ["03", "07", "0A"] { _ = await exec(c, ecu: .engine) }
            for mid in m06.subtracting(Mode01.bitmapPIDs).sorted() where alive() {
                _ = await exec("06" + Hex.h2(mid), ecu: .engine)
            }
        }

        // 2. Listen to the bus for 2 s: IDs 700–7FF used by normal traffic are never transmitted on.
        progress("Listening to the bus", 0.04)
        var busyIDs = Set<UInt16>()
        var listened = false
        if alive(), await at("ATCF700"), await at("ATCM700") {
            let r = await link.monitor(seconds: 2)
            let p = ELMParser.parse(r.text)
            for f in p.frames { busyIDs.insert(f.id) }
            scanSink?.raw(ecu: "ELM", cmd: "ATMA", data: p.recordField, ms: Int(r.duration * 1000))
            listened = r.status != .disconnected
        } else {
            notes.append("Adapter does not support CAN filters (ATCF/ATCM): only the known ECUs are scanned")
        }
        _ = await at("ATCF000")
        _ = await at("ATCM000")
        _ = await at("ATAR")
        header = nil
        if !busyIDs.isEmpty { notes.append("The bus already carries 7xx frame IDs (never sent on): " + busyIDs.sorted().map(Hex.h3).joined(separator: " ")) }

        // 3. Find ECUs: ask 21 01 on every request ID 700–7F7 with bit 3 clear (answers come on ID + 8).
        var ecus = Catalog.knownECUs
        if listened && alive() {
            _ = await at("ATST19")
            let cands = (0x700...0x7F7).map { UInt16($0) }.filter { $0 & 0x8 == 0 && !busyIDs.contains($0) }
            for (i, id) in cands.enumerated() {
                guard alive() else { break }
                if i % 4 == 0 { progress("Looking for ECUs: \(Hex.h3(id))", 0.05 + 0.10 * Double(i) / Double(cands.count)) }
                let probe = ECU(id)
                guard await setHeader(probe) else { continue }
                let (_, p) = await exec("2101", ecu: probe)
                for rid in Set(p.frames.map(\.id)).sorted() {
                    let msgs = ISOTP.messages(p.frames, from: rid)
                    let answered = msgs.contains { ($0.count >= 2 && $0[0] == 0x61 && $0[1] == 0x01) || ($0.count >= 2 && $0[0] == 0x7F && $0[1] == 0x21) }
                    if answered {
                        if let k = ecus.firstIndex(where: { $0.tx == id && $0.ext == nil }) {
                            ecus[k].rx = rid
                        } else {
                            ecus.append(ECU(id, rx: rid))
                        }
                        break
                    }
                }
            }
            _ = await at("ATST32")
        }

        // 4. ECUs behind the 750 gateway (extended addressing).
        var extFound: [UInt8] = []
        if alive() {
            progress("Asking the gateway 750", 0.16)
            header = nil
            if await at("ATCEA") {
                extActive = nil
                _ = await at("ATST19")
                for ext in 0...255 {
                    guard alive() else { break }
                    if ext % 8 == 0 { progress("Asking the gateway 750/\(Hex.h2(UInt8(ext)))", 0.16 + 0.08 * Double(ext) / 256) }
                    let e = ECU(0x750, ext: UInt8(ext))
                    guard await setHeader(e) else {
                        notes.append("Extended addressing failed (\(lastFailedAT ?? "?")): 750 scan stopped")
                        break
                    }
                    let (_, p) = await exec("2101", ecu: e)
                    let msgs = ISOTP.messages(p.frames, from: e.rx, ext: UInt8(ext))
                    if msgs.contains(where: { ($0.first == 0x61) || ($0.count >= 2 && $0[0] == 0x7F && $0[1] == 0x21) }) {
                        extFound.append(UInt8(ext))
                    }
                }
                _ = await at("ATST32")
                _ = await setHeader(.engine)
            } else {
                notes.append("Adapter does not support extended addressing (ATCEA), skipping the 750 gateway")
            }
        }

        // 5. Read every $21 block (01–FF) and known $22 identifiers on each ECU.
        let all = ecus.sorted() + extFound.map { ECU(0x750, ext: $0) }
        var results: [ScanECU] = []
        for (k, ecu) in all.enumerated() {
            guard alive() else { break }
            guard await setHeader(ecu) else {
                notes.append("\(ecu.key) address could not be set")
                continue
            }
            var blocks: [ScanBlock] = []
            var answered = false
            var silent = 0
            for lid in 1...255 {
                guard alive() else { break }
                if lid % 8 == 1 {
                    progress("ECU \(ecu.key), block \(lid) of 255",
                             0.25 + 0.72 * (Double(k) + Double(lid) / 255) / Double(max(all.count, 1)))
                }
                let cmd = "21" + Hex.h2(UInt8(lid))
                let (_, p) = await exec(cmd, ecu: ecu)
                switch Interpret.outcome(p, rx: ecu.rx, ext: ecu.ext, request: [0x21, UInt8(lid)]) {
                case .positive(let m):
                    answered = true
                    silent = 0
                    blocks.append(ScanBlock(command: cmd, length: m.count, frames: p.frames.filter { $0.id == ecu.rx }.count))
                case .negative:
                    answered = true
                    silent = 0
                default:
                    silent += 1
                }
                if !answered && silent >= 24 {
                    notes.append("\(ecu.key) no answer, skipped")
                    break
                }
            }
            let dids = ecu.ext.map { Catalog.knownExtDIDs[$0] ?? [] }
                ?? ((Catalog.knownDIDs[ecu.tx] ?? []) + (ecu == .engine ? Catalog.engineOilDIDs : []))
            if answered {
                for did in dids {
                    guard alive() else { break }
                    let cmd = "22" + Hex.h4(did)
                    let (_, p) = await exec(cmd, ecu: ecu)
                    if case .positive(let m) = Interpret.outcome(p, rx: ecu.rx, ext: ecu.ext, request: [0x22, UInt8(did >> 8), UInt8(did & 0xFF)]) {
                        blocks.append(ScanBlock(command: cmd, length: m.count, frames: p.frames.filter { $0.id == ecu.rx }.count))
                    }
                }
            }
            if !blocks.isEmpty { results.append(ScanECU(ecu: ecu, blocks: blocks)) }
        }

        let complete = alive()
        if complete {
            progress("Listening to the bus", 0.99)
            if extActive != nil {
                _ = await at("ATCEA")
                _ = await at("ATFCSM0")
                extActive = nil
            }
            header = nil
            // The car's own traffic is not ISO-TP: with the adapter's formatting on, such frames come flagged
            // "<DATA ERROR" and are not recognised as frames.
            let unformatted = await at("ATCAF0")
            var all = await listen()
            all.formatted = !unformatted
            notes.append(contentsOf: all.notes)
            for n in all.notes { scanSink?.event(n) }
            await restoreFormatting()
        }

        // 7. Save.
        if !complete {
            notes.append(scanCancelled ? "scan cancelled" : (link.isConnected ? "adapter not answering, scan aborted" : "Bluetooth disconnected, scan aborted"))
        }
        let summary = ScanSummary(date: start, adapter: adapterInfo, mode01: m01, mode06: m06.sorted(), mode09: m09.sorted(),
                                  busyIDs: busyIDs.sorted(), ecus: results, notes: notes)
        let jsonName = (csvName as NSString).deletingPathExtension + ".json"
        store?.saveScan(summary, documentsName: jsonName, asLatest: complete)
        let text = complete
            ? "Scan finished: \(results.count) ECUs, \(summary.blockCount) data blocks answered"
            : "Scan not finished (\(notes.last ?? "")): partial result saved, reading plan unchanged"
        rec?.close(note: text)
        scanSink = nil
        sink?.event(text)
        clearScanRequest()
        header = nil
        extActive = nil
        state.scan = .done(complete
            ? Notice("Scan finished", detail: "\(results.count) ECUs answered with \(summary.blockCount) data blocks.")
            : Notice("Scan incomplete", detail: "The partial result is saved. The reading plan is unchanged.", level: .warning))
        publish(force: true)
    }
}
