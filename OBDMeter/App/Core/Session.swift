import Foundation

/// The "REC" switch. While it is on, every drive is recorded:
/// - a file ends when the car has sent no data for 30 minutes — measured on the wall clock,
///   so it also works when iOS suspended the app in between;
/// - the next file starts by itself as soon as vehicle data comes back;
/// - lines written while waiting (probes, voltage, events; the last 300) go into that next file.
/// The switch is off only when the user stops it (or storage runs out); it survives the app being killed.
final class RecordingSession: RecordSink, @unchecked Sendable {
    enum Start {
        case new
        case resume(URL, note: String)
        case waiting(note: String?)
    }

    let store: RecordingStore
    let gap: TimeInterval
    let started: Date
    var onChange: (() -> Void)?
    var onNewFile: (() -> Void)?
    var onNotice: ((Notice) -> Void)?

    private let clock: () -> Date
    private let preamble: () -> [String]
    private let flushInterval: Double
    private let lock = NSLock()
    private var recorder: Recorder?
    private var fileStartDate: Date?
    private var lastVehicle: Date
    private var pending: [String] = []
    private var stopped = false
    private var waitingNote: String?

    init(store: RecordingStore, start: Start, started: Date? = nil, gap: TimeInterval = 1800, flushInterval: Double = 1.0,
         clock: @escaping () -> Date = { Date() }, preamble: @escaping () -> [String]) {
        self.store = store
        self.gap = gap
        self.flushInterval = flushInterval
        self.clock = clock
        self.preamble = preamble
        let now = clock()
        self.started = started ?? now
        self.lastVehicle = now
        var actions: [() -> Void] = []
        lock.lock()
        switch start {
        case .new:
            openLocked(url: store.newURL(prefix: "aurion"), appending: false, note: nil, now: now, actions: &actions)
        case .resume(let url, let note):
            openLocked(url: url, appending: true, note: note, now: now, actions: &actions)
        case .waiting(let note):
            waitingNote = note
            writeMarkerLocked(now)
        }
        lock.unlock()
    }

    private func locked<T>(_ f: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return f()
    }

    /// Switch on but no file open: waiting for the car.
    var isWaiting: Bool { locked { recorder == nil && !stopped } }
    var currentURL: URL? { locked { recorder?.url } }
    var fileStart: Date? { locked { fileStartDate } }

    // MARK: RecordSink

    func raw(ecu: String, cmd: String, data: String, ms: Int) { write("raw", ecu, cmd, data, String(ms), vehicle: false) }
    func value(_ name: String, _ value: String) { write("val", "", name, value, "", vehicle: name != "voltage") }
    func event(_ text: String) { write("evt", "", "", text, "", vehicle: false) }
    func stat(_ text: String) { write("stat", "", "", text, "", vehicle: false) }
    func info(_ name: String, _ text: String) { write("info", "", name, text, "", vehicle: false) }

    private func write(_ type: String, _ ecu: String, _ cmd: String, _ data: String, _ ms: String, vehicle: Bool) {
        var actions: [() -> Void] = []
        lock.lock()
        if !stopped {
            let now = clock()
            checkGapLocked(now, actions: &actions)
            let line = Recorder.format(now, type, ecu, cmd, data, ms)
            if vehicle {
                lastVehicle = now
                if recorder == nil {
                    let note = waitingNote ?? "the car is sending data again: new recording file started"
                    waitingNote = nil
                    openLocked(url: store.newURL(prefix: "aurion"), appending: false, note: note, now: now, actions: &actions)
                }
            }
            if let r = recorder {
                r.writeLine(line)
            } else {
                pending.append(line)
                if pending.count > 300 { pending.removeFirst(pending.count - 300) }
            }
        }
        lock.unlock()
        actions.forEach { $0() }
    }

    // MARK: control

    /// Ends the current file when the car has been silent for `gap` (also called by a timer).
    func checkGap() {
        var actions: [() -> Void] = []
        lock.lock()
        if !stopped { checkGapLocked(clock(), actions: &actions) }
        lock.unlock()
        actions.forEach { $0() }
    }

    func flush() {
        let r = locked { recorder }
        r?.flush()
    }

    func stop(note: String) {
        lock.lock()
        stopped = true
        recorder?.close(note: note)
        recorder = nil
        fileStartDate = nil
        pending.removeAll()
        store.clearMarker()
        lock.unlock()
        onChange?()
    }

    // MARK: internals

    private func checkGapLocked(_ now: Date, actions: inout [() -> Void]) {
        guard let r = recorder, now.timeIntervalSince(lastVehicle) > gap else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM HH:mm:ss"
        r.close(note: "no data from the car for \(Int(gap / 60)) minutes (last line at \(f.string(from: lastVehicle))): this file ends here; the recording switch stays on and a new file starts when the car is back")
        recorder = nil
        fileStartDate = nil
        writeMarkerLocked(now)
        actions.append { [weak self] in self?.onChange?() }
    }

    private func openLocked(url: URL, appending: Bool, note: String?, now: Date, actions: inout [() -> Void]) {
        var pre: [String]
        if appending {
            pre = [note ?? "recording resumed"]
        } else {
            pre = preamble()
            if let n = note { pre.append(n) }
        }
        guard let r = try? Recorder(url: url, preamble: pre, appending: appending, flushInterval: flushInterval) else {
            actions.append { [weak self] in self?.onNotice?(Notice("Recording file not created", detail: "The phone could not create a new recording file.", level: .warning)) }
            return
        }
        let store = self.store
        let started = self.started
        let name = url.lastPathComponent
        r.onHeartbeat = { beat in store.writeMarker(.init(file: name, started: started, beat: beat)) }
        r.onRecreated = { [weak self] in self?.onNotice?(Notice("Recording file recreated", detail: "The file was deleted while it was being recorded, so it was created again.", level: .warning)) }
        for l in pending { r.writeLine(l) }
        pending.removeAll()
        if let n = note { r.writeLine(Recorder.format(now, "evt", "", "", n, "")) }
        recorder = r
        fileStartDate = now
        lastVehicle = now
        writeMarkerLocked(now)
        actions.append { [weak self] in
            self?.onChange?()
            self?.onNewFile?()
        }
    }

    private func writeMarkerLocked(_ now: Date) {
        store.writeMarker(.init(file: recorder?.url.lastPathComponent, started: started, beat: now))
    }
}
