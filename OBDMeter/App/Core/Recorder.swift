import Foundation

protocol RecordSink: AnyObject {
    func raw(ecu: String, cmd: String, data: String, ms: Int)
    func value(_ name: String, _ value: String)
    func event(_ text: String)
    func stat(_ text: String)
    func info(_ name: String, _ text: String)
}

/// Append-only CSV writer. Lines are buffered in memory and written + fsync'ed every second,
/// so a crash, a kill or a flat battery loses at most the last second.
///
/// Columns: epoch_ms,type,ecu,cmd,data,ms
///   raw  – one request: ECU, command, every CAN frame of the answer (hex), round-trip ms
///   val  – a decoded dashboard value
///   evt  – connection / vehicle events
///   stat – once a minute: achieved read rates per tier and adapter load
///   info – adapter, plan
final class Recorder: RecordSink, @unchecked Sendable {
    static let columns = "epoch_ms,type,ecu,cmd,data,ms"

    let url: URL
    private let q = DispatchQueue(label: "obdmeter.recorder")
    private var handle: FileHandle?
    private var buffer = Data()
    private var timer: DispatchSourceTimer?
    private var closed = false
    private var lastBeat = Date.distantPast
    private var written: Int64 = 0
    var onHeartbeat: ((Date) -> Void)?
    var onRecreated: (() -> Void)?

    init(url: URL, preamble: [String], appending: Bool, flushInterval: Double = 1.0) throws {
        self.url = url
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            guard fm.createFile(atPath: url.path, contents: nil, attributes: Recorder.attributes) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let h = try FileHandle(forWritingTo: url)
        _ = try h.seekToEnd()
        handle = h
        var head = ""
        for p in preamble { head += "# " + p + "\n" }
        if !appending { head += Recorder.columns + "\n" }
        buffer.append(Data(head.utf8))
        q.sync { flushLocked(sync: true) }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + flushInterval, repeating: flushInterval, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.flushLocked(sync: true) }
        t.resume()
        timer = t
    }

    deinit { timer?.cancel() }

    static var attributes: [FileAttributeKey: Any]? {
        #if os(iOS)
        // Must stay writable while the phone is locked (recording continues in the background).
        return [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        return nil
        #endif
    }

    static func csv(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") || s.contains("\r") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    /// One CSV line (with trailing newline).
    static func format(_ date: Date, _ type: String, _ ecu: String, _ cmd: String, _ data: String, _ ms: String) -> String {
        let t = Int64((date.timeIntervalSince1970 * 1000).rounded())
        return "\(t),\(type),\(csv(ecu)),\(csv(cmd)),\(csv(data)),\(ms)\n"
    }

    /// Appends an already formatted line (see `format`).
    func writeLine(_ line: String) {
        q.async { [weak self] in
            guard let self = self, !self.closed else { return }
            self.buffer.append(Data(line.utf8))
            if self.buffer.count > 256 * 1024 { self.flushLocked(sync: false) }
        }
    }

    private func append(_ type: String, _ ecu: String, _ cmd: String, _ data: String, _ ms: String) {
        writeLine(Recorder.format(Date(), type, ecu, cmd, data, ms))
    }

    func raw(ecu: String, cmd: String, data: String, ms: Int) { append("raw", ecu, cmd, data, String(ms)) }
    func value(_ name: String, _ value: String) { append("val", "", name, value, "") }
    func event(_ text: String) { append("evt", "", "", text, "") }
    func stat(_ text: String) { append("stat", "", "", text, "") }
    func info(_ name: String, _ text: String) { append("info", "", name, text, "") }

    /// Writes everything buffered and fsyncs (call before sharing the file or going to background).
    func flush() { q.sync { flushLocked(sync: true) } }

    var bytesOnDisk: Int64 { q.sync { written } }

    func close(note: String) {
        q.sync {
            guard !closed else { return }
            buffer.append(Data(("# End: " + note + "\n").utf8))
            flushLocked(sync: true)
            timer?.cancel()
            timer = nil
            try? handle?.close()
            handle = nil
            closed = true
        }
    }

    private func flushLocked(sync: Bool) {
        guard handle != nil else { return }
        // Deleted (e.g. in the Files app) while recording: start the file again at the same place.
        if !FileManager.default.fileExists(atPath: url.path) {
            try? handle?.close()
            handle = nil
            if FileManager.default.createFile(atPath: url.path, contents: nil, attributes: Recorder.attributes),
               let h = try? FileHandle(forWritingTo: url) {
                handle = h
                buffer.insert(contentsOf: Data(("# The file was deleted while it was being recorded; it starts again here\n" + Recorder.columns + "\n").utf8), at: 0)
                onRecreated?()
            } else {
                return
            }
        }
        guard let h = handle else { return }
        if !buffer.isEmpty {
            do {
                try h.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if sync { try h.synchronize() }
            } catch {
                // Keep the buffer and retry on the next tick.
            }
        }
        let now = Date()
        if now.timeIntervalSince(lastBeat) >= 30 {
            lastBeat = now
            onHeartbeat?(now)
        }
    }
}

/// Files in Documents (visible in the iPhone Files app) and app-private state in Application Support.
final class RecordingStore: @unchecked Sendable {
    let documents: URL
    let support: URL
    /// The day ("yyyyMMdd") the daily copies of the saved state go by (replaced in tests).
    var today: () -> String = { String(RecordingStore.stamp().prefix(8)) }
    private let stateLock = NSLock()
    private var copiedToday: [String: String] = [:]
    private var _unreadable: [Unreadable] = []

    /// A saved-state file that could not be read at launch: it was moved aside under `keptAs` (still in
    /// Application Support/OBDMeter) and the app started without it.
    struct Unreadable: Equatable {
        var file: String
        var keptAs: String
    }

    /// Daily copies of the saved state: this many days are kept.
    static let stateCopies = 7

    /// Present while the recording switch is on. `file` is nil while waiting for the car.
    struct Marker: Codable {
        var file: String?
        var started: Date
        var beat: Date
    }

    struct FileInfo: Identifiable, Hashable {
        var id: URL { url }
        var url: URL
        var name: String
        var size: Int64
        var modified: Date
    }

    enum Recovery {
        case none
        /// Recent file: keep writing into it.
        case resume(URL, Marker)
        /// Switch still on, but no recent file (the old one, if any, was closed with a note).
        case waiting(Marker, closed: URL?)
    }

    init(documents: URL? = nil, support: URL? = nil) {
        let fm = FileManager.default
        self.documents = documents ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.support = support ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OBDMeter", isDirectory: true)
        try? fm.createDirectory(at: self.documents, withIntermediateDirectories: true, attributes: nil)
        try? fm.createDirectory(at: self.support, withIntermediateDirectories: true, attributes: nil)
    }

    static func stamp(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: d)
    }

    /// The time in a file name made by `newURL`.
    static func stampDate(in name: String) -> Date? {
        guard let r = name.range(of: "[0-9]{8}-[0-9]{6}", options: .regularExpression) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.date(from: String(name[r]))
    }

    func newURL(prefix: String, ext: String = "csv") -> URL {
        var url = documents.appendingPathComponent("\(prefix)-\(RecordingStore.stamp()).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = documents.appendingPathComponent("\(prefix)-\(RecordingStore.stamp())-\(n).\(ext)")
            n += 1
        }
        return url
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: saved state (fuel level and consumption, misfire counts, gear calibration)

    /// State files that were unreadable when they were loaded (shown on the main screen, written to the recording).
    var unreadable: [Unreadable] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _unreadable
    }

    var backupDirectory: URL { support.appendingPathComponent("backup", isDirectory: true) }

    /// Writes a state file. Before the first write of a day, the file as it stands (what the last day of use
    /// left) is copied to backup/<name>-<yyyyMMdd>.json; the newest `stateCopies` of them are kept. The fuel
    /// estimate, the litres burned and the misfire counts exist nowhere else: a wrong refuel, or a build that
    /// spoils them, can be undone by putting a copy back.
    private func writeState<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? RecordingStore.encoder.encode(value) else { return }
        copyOncePerDay(url)
        try? data.write(to: url, options: .atomic)
    }

    private func copyOncePerDay(_ url: URL) {
        let name = url.lastPathComponent
        let day = today()
        stateLock.lock()
        let done = copiedToday[name] == day
        copiedToday[name] = day
        stateLock.unlock()
        let fm = FileManager.default
        guard !done, fm.fileExists(atPath: url.path) else { return }
        let base = url.deletingPathExtension().lastPathComponent
        try? fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true, attributes: nil)
        let copy = backupDirectory.appendingPathComponent("\(base)-\(day).json")
        if !fm.fileExists(atPath: copy.path) { try? fm.copyItem(at: url, to: copy) }
        let mine = ((try? fm.contentsOfDirectory(atPath: backupDirectory.path)) ?? [])
            .filter { $0.hasPrefix(base + "-") && $0.hasSuffix(".json") }.sorted()
        for old in mine.dropLast(RecordingStore.stateCopies) {
            try? fm.removeItem(at: backupDirectory.appendingPathComponent(old))
        }
    }

    /// Reads a state file. nil without one (a new installation). A file that is there but cannot be used (cut
    /// short, written by a build this one does not understand: `accept`) is not left to be overwritten by the
    /// empty state a minute later: it is moved aside and reported (`unreadable`).
    private func readState<T: Decodable>(_ type: T.Type, from url: URL, accept: (Data) -> Bool = { _ in true }) -> T? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        if let data = try? Data(contentsOf: url), accept(data),
           let value = try? RecordingStore.decoder.decode(T.self, from: data) { return value }
        let base = url.deletingPathExtension().lastPathComponent
        var kept = "\(base)-unreadable-\(RecordingStore.stamp()).json"
        var n = 2
        while fm.fileExists(atPath: support.appendingPathComponent(kept).path) {
            kept = "\(base)-unreadable-\(RecordingStore.stamp())-\(n).json"
            n += 1
        }
        guard (try? fm.moveItem(at: url, to: support.appendingPathComponent(kept))) != nil else { return nil }
        stateLock.lock()
        _unreadable.append(Unreadable(file: url.lastPathComponent, keptAs: kept))
        stateLock.unlock()
        return nil
    }

    // MARK: recording marker (crash / kill detection)

    var markerURL: URL { support.appendingPathComponent("recording.json") }

    func writeMarker(_ m: Marker) {
        if let data = try? RecordingStore.encoder.encode(m) { try? data.write(to: markerURL, options: .atomic) }
    }

    func readMarker() -> Marker? {
        guard let data = try? Data(contentsOf: markerURL) else { return nil }
        return try? RecordingStore.decoder.decode(Marker.self, from: data)
    }

    func clearMarker() { try? FileManager.default.removeItem(at: markerURL) }

    /// The recording switch survives the app being killed. A recent file is resumed; an old one is closed
    /// with a note and the switch stays on (the next drive starts a new file). Nothing is ever deleted.
    func recover(now: Date = Date(), maxAge: TimeInterval = 1800) -> Recovery {
        guard let m = readMarker() else { return .none }
        guard let name = m.file else { return .waiting(m, closed: nil) }
        let url = documents.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return .waiting(m, closed: nil) }
        if now.timeIntervalSince(m.beat) < maxAge { return .resume(url, m) }
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            let f = ISO8601DateFormatter()
            try? h.write(contentsOf: Data("# End: App ended unexpectedly (found at the next launch, last heartbeat \(f.string(from: m.beat)))\n".utf8))
            try? h.close()
        }
        return .waiting(m, closed: url)
    }

    // MARK: files

    func files() -> [FileInfo] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let urls = (try? fm.contentsOfDirectory(at: documents, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        var out: [FileInfo] = []
        for u in urls where ["csv", "json"].contains(u.pathExtension.lowercased()) {
            let v = try? u.resourceValues(forKeys: Set(keys))
            guard v?.isRegularFile ?? true else { continue }
            out.append(FileInfo(url: u, name: u.lastPathComponent, size: Int64(v?.fileSize ?? 0),
                                modified: v?.contentModificationDate ?? .distantPast))
        }
        return out.sorted { $0.modified > $1.modified }
    }

    /// What the Mac has: `tools/phone-sync.sh` writes this list into the container after it has copied the files
    /// and compared them. A file counts as backed up while its size is still the one the Mac has; a recording
    /// that went on after the sync does not.
    struct BackupList: Codable, Equatable {
        /// When the Mac last compared (seconds since 1970).
        var checked: Double
        /// File name → size in bytes on the Mac.
        var files: [String: Int64]

        func has(_ f: FileInfo) -> Bool { files[f.name] == f.size }
    }

    var backupListURL: URL { support.appendingPathComponent("backed-up.json") }

    func backupList() -> BackupList? {
        guard let data = try? Data(contentsOf: backupListURL) else { return nil }
        return try? JSONDecoder().decode(BackupList.self, from: data)
    }

    enum DeleteOutcome: Equatable { case deleted, inUse, notAFile, failed }

    /// Deletes one recording or scan file for good (the phone has no trash for it). Only a file of the list
    /// (`files()`), given by its plain name, and never the one that is being written.
    @discardableResult
    func delete(_ name: String, inUse: String?) -> DeleteOutcome {
        let ns = name as NSString
        guard !name.isEmpty, name == ns.lastPathComponent, !name.hasPrefix("."),
              ["csv", "json"].contains(ns.pathExtension.lowercased()) else { return .notAFile }
        if name == inUse { return .inUse }
        let url = documents.appendingPathComponent(name)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return .notAFile
        }
        do {
            try FileManager.default.removeItem(at: url)
            return .deleted
        } catch {
            return .failed
        }
    }

    func freeBytes() -> Int64? {
        #if os(iOS)
        if let v = try? documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let c = v.volumeAvailableCapacityForImportantUsage { return c }
        #endif
        if let v = try? documents.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let c = v.volumeAvailableCapacity { return Int64(c) }
        return nil
    }

    /// Packs every recording and scan into one zip (for the share sheet). Uses hard links, so no copy is made.
    func zipAll() -> URL? {
        let fm = FileManager.default
        let stamp = RecordingStore.stamp()
        let stage = fm.temporaryDirectory.appendingPathComponent("OBDMeter-\(stamp)", isDirectory: true)
        try? fm.removeItem(at: stage)
        guard (try? fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: nil)) != nil else { return nil }
        for f in files() {
            let dst = stage.appendingPathComponent(f.name)
            if (try? fm.linkItem(at: f.url, to: dst)) == nil { try? fm.copyItem(at: f.url, to: dst) }
        }
        let out = fm.temporaryDirectory.appendingPathComponent("OBDMeter-\(stamp).zip")
        var result: URL?
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: stage, options: [.forUploading], error: &err) { zipURL in
            try? fm.removeItem(at: out)
            if (try? fm.copyItem(at: zipURL, to: out)) != nil { result = out }
        }
        try? fm.removeItem(at: stage)
        return result
    }

    // MARK: scan results

    var latestScanURL: URL { support.appendingPathComponent("latest-scan.json") }

    @discardableResult
    func saveScan(_ s: ScanSummary, documentsName: String, asLatest: Bool) -> URL? {
        guard let data = try? RecordingStore.encoder.encode(s) else { return nil }
        let doc = documents.appendingPathComponent(documentsName)
        try? data.write(to: doc, options: .atomic)
        if asLatest { try? data.write(to: latestScanURL, options: .atomic) }
        return doc
    }

    func loadLatestScan() -> ScanSummary? {
        guard let data = try? Data(contentsOf: latestScanURL) else { return nil }
        return try? RecordingStore.decoder.decode(ScanSummary.self, from: data)
    }

    // MARK: gear calibration

    var gearURL: URL { support.appendingPathComponent("gear.json") }

    func saveGear(_ g: GearEstimator) {
        if let data = try? RecordingStore.encoder.encode(g) { try? data.write(to: gearURL, options: .atomic) }
    }

    /// (Learned again within a few kilometres: no daily copy, and an unreadable file is simply replaced.)
    func loadGear() -> GearEstimator? {
        guard let data = try? Data(contentsOf: gearURL) else { return nil }
        return try? RecordingStore.decoder.decode(GearEstimator.self, from: data)
    }

    // MARK: long-term fuel consumption

    var economyURL: URL { support.appendingPathComponent("economy.json") }

    func saveEconomy(_ e: FuelEconomy) { writeState(e, to: economyURL) }

    func loadEconomy() -> FuelEconomy? { readState(FuelEconomy.self, from: economyURL, accept: FuelEconomy.canRead) }

    // MARK: misfire counts

    var misfireURL: URL { support.appendingPathComponent("misfires.json") }

    func saveMisfires(_ m: MisfireLog) { writeState(m, to: misfireURL) }

    func loadMisfires() -> MisfireLog? { readState(MisfireLog.self, from: misfireURL) }

    // MARK: engine starts

    var startLogURL: URL { support.appendingPathComponent("starts.json") }

    func saveStartLog(_ l: StartLog) { writeState(l, to: startLogURL) }

    func loadStartLog() -> StartLog? { readState(StartLog.self, from: startLogURL, accept: StartLog.canRead) }
}
