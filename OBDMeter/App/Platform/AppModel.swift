import SwiftUI
import UIKit

/// Ties the engine, the transport and the recording files to the UI.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var dash = DashState() {
        didSet {
            if oldValue.phase != dash.phase { updateIdleTimer() }
            // The phase leaves "waiting for the link": the adapter has just been connected.
            if oldValue.phase == .waitingLink && dash.phase != .waitingLink { adapterConnected() }
            if dash.scan?.finished != true { lastScanResult = nil }   // a new scan or listen: its result shows even if it reads the same
            if let s = dash.scan, s.finished, let r = s.result, r != lastScanResult {
                lastScanResult = r
                show(r)
            }
            island.sync(dash)
        }
    }
    @Published var linkStatus = Notice("Starting…")
    /// The recording switch is on.
    @Published var recording = false
    /// Switch on, but no file open: the car has been silent for 30 minutes.
    @Published var recordWaiting = false
    @Published var recordStart: Date?
    @Published var recordFile: String?
    /// A one-time message (a scan's result, a recording resumed), until its details have been looked at.
    @Published private(set) var message: Notice?
    /// It has only just come up: for a few seconds it is shown in front of everything else.
    @Published private(set) var messageIsFresh = false
    @Published var signingDaysLeft: Int?
    @Published var lowSpace = false

    let store = RecordingStore()
    let engine: VehicleEngine
    private let transport: AdapterTransport
    private let link: ELM327Link
    private var session: RecordingSession?
    private var watchdog: Timer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    /// Not an answer to anything: gone by itself after those seconds, without having been opened.
    private var messageIsPassing = false
    private var messageTimer: Task<Void, Never>?
    private var lastScanResult: Notice?
    /// The Dynamic Island (Live Activity) and its alerts.
    private let island = LiveIsland()
    /// The app is in the background (for the lines written into the recording when that changes).
    private var inBackground = false

    private init() {
        #if targetEnvironment(simulator)
        let t: AdapterTransport = EmulatorTransport()
        #else
        let t: AdapterTransport = BLETransport()
        #endif
        transport = t
        link = ELM327Link(transport: t)
        engine = VehicleEngine(link: link, store: store)
        transport.onStatus = { [weak self] s in DispatchQueue.main.async { self?.linkStatus = s } }
        transport.onEvent = { [weak self] s in DispatchQueue.main.async { self?.session?.event(s) } }
        engine.onState = { [weak self] s in DispatchQueue.main.async { self?.dash = s } }
        signingDaysLeft = Provisioning.daysLeft()
        recover()
        armRecording(note: "App opened: recording switched on automatically")
        reportUnreadableState()
        engine.start()
        transport.start()
        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // The app is being closed (swiped away, or iOS ends it while it runs in the background).
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willTerminate() }
        }
        // Who started the app: asked once the launch is through (the state is not settled inside this init).
        DispatchQueue.main.async { [weak self] in self?.noteLaunch() }
        handleLaunchArguments()
    }


    /// Written into the recording, so that a recording that stops can be told apart later: the app closed by the
    /// user, ended by iOS, or the adapter not reached. Lines written while no file is open (waiting for the car)
    /// go into the next file, as the other lines do.
    private func noteLaunch() {
        let bg = UIApplication.shared.applicationState == .background
        inBackground = bg
        session?.event(bg ? "App started: launched in the background by the system (most likely Bluetooth)" : "App started: opened by the user")
    }

    /// iOS is about to end the app: the line and the fuel accounting go to disk at once, then every island is ended
    /// (at most about 2 s).
    private func willTerminate() {
        session?.event("App about to be closed")
        session?.flush()
        engine.saveBeforeExit()
        island.endAllBeforeExit()
    }

    // MARK: recording

    func startNewRecording() { startRecording(.new) }

    private func adapterConnected() { armRecording(note: "adapter connected: recording switched on automatically") }

    private func armRecording(note: String) {
        guard session == nil else { return }
        if let free = store.freeBytes(), free < 50_000_000 { return }
        startRecording(.waiting(note: note))
    }

    private static func preamble() -> [String] {
        return [
            "OBD Meter recording (App \(AppVersion.text))",
            "Start \(ISO8601DateFormatter().string(from: Date())), time zone \(TimeZone.current.identifier)",
            "Vehicle 2013 Toyota Aurion GSV50 · 2GR-FE · U660E",
            "type: raw = one request and every CAN frame of the answer (3-digit ID + data, hex, frames separated by spaces); val = decoded dashboard value; evt = event; stat = read rates and adapter load, once a minute; info = adapter and reading plan",
        ]
    }

    private func startRecording(_ start: RecordingSession.Start, started: Date? = nil) {
        guard session == nil else { return }
        let s = RecordingSession(store: store, start: start, started: started, preamble: { AppModel.preamble() })
        let engine = self.engine
        s.onChange = { [weak self] in DispatchQueue.main.async { self?.refreshRecordingState() } }
        s.onNewFile = { engine.requestOnceReads() }
        s.onNotice = { [weak self] n in DispatchQueue.main.async { self?.show(n) } }
        session = s
        engine.setSink(s)
        refreshRecordingState()
    }

    /// `note` goes into the file; `shown` onto the main screen.
    func stopRecording(note: String = "stopped by the user", shown: Notice? = nil) {
        guard let s = session else { return }
        engine.setSink(nil)
        s.stop(note: note)
        session = nil
        refreshRecordingState()
        if let shown { show(shown) }
    }

    private func refreshRecordingState() {
        recording = session != nil
        recordWaiting = session?.isWaiting ?? false
        recordStart = session?.fileStart
        recordFile = session?.currentURL?.lastPathComponent
        updateIdleTimer()
    }

    /// A saved-state file (fuel estimate, misfire counts) could not be read at launch and was moved aside
    /// (`RecordingStore.readState`): said on the main screen and in the recording, so that starting from
    /// nothing does not go unnoticed. The file is still on the phone, and so are the daily copies.
    private func reportUnreadableState() {
        let bad = store.unreadable
        guard !bad.isEmpty else { return }
        for b in bad {
            session?.event("Saved state \(b.file) could not be read. It was kept as \(b.keptAs), and the app started without it (daily copies are in Application Support/OBDMeter/backup)")
        }
        show(Notice("Saved data not readable", detail: bad.map(\.file).joined(separator: ", ")
            + " could not be read. The old file was kept, and the app started without it.", level: .warning))
    }

    private func recover() {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        switch store.recover() {
        case .resume(let url, let m):
            startRecording(.resume(url, note: "recording resumed: App opened again (last heartbeat \(f.string(from: m.beat)))"), started: m.started)
            show(Notice("Recording resumed", detail: "It continues in the same file."), passing: true)
        case .waiting(let m, let closed):
            startRecording(.waiting(note: "recording switch still on after the App was opened again"), started: m.started)
            if closed != nil { show(Notice("Last recording saved", detail: "A new file starts as soon as the car sends data."), passing: true) }
        case .none:
            break
        }
    }

    // MARK: messages

    private func show(_ n: Notice, passing: Bool = false) {
        message = n
        messageIsFresh = true
        messageIsPassing = passing
        if UIApplication.shared.applicationState == .active { startMessageTimer() }
    }

    /// Counts only while the app is on the screen: a message that came up in the background still waits to be seen
    /// (`scenePhaseChanged` starts it then).
    private func startMessageTimer() {
        messageTimer?.cancel()
        messageTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self else { return }
            if self.messageIsPassing { self.clearMessage() } else { self.messageIsFresh = false }
        }
    }

    /// The details have been looked at.
    func clearMessage() {
        messageTimer?.cancel()
        message = nil
        messageIsFresh = false
    }

    /// What stays as long as it is true, and the one-time message, in the order they are shown in.
    var notices: [Notice] {
        var out: [Notice] = []
        if dash.mil == true {
            let n = dash.dtcCount ?? 0
            out.append(Notice("Check engine · \(n) code\(n == 1 ? "" : "s")",
                              detail: "The engine computer has switched the check engine light on and stores \(n) trouble code\(n == 1 ? "" : "s"). This app only reads; it cannot clear them.",
                              level: .alarm))
        }
        if let days = signingDaysLeft, days <= 2 {
            // Not "from Xcode": pressing Run there keeps the old expiry date, the script renews it.
            out.append(Notice(days < 1 ? "App expires today" : "App expires in \(days) day\(days == 1 ? "" : "s")",
                              detail: "Connect the iPhone to the Mac and run phone-sync.sh --install there. Don't delete the app: that deletes the recordings on the phone as well.",
                              level: .warning))
        }
        if lowSpace {
            out.append(Notice("Storage almost full", detail: "Less than 300 MB is free. Recording stops below 50 MB. Delete recordings you no longer need.", level: .warning))
        }
        return Notice.ordered(out, message: message, fresh: messageIsFresh)
    }

    /// What the app is doing, for the top line.
    var status: Notice {
        switch dash.phase {
        case .waitingLink: return linkStatus
        case .initializing: return Notice("Preparing the adapter…")
        case .live: return Notice("OBD")
        case .noVehicle:
            return Notice("No answer from the car", detail: "The ignition is probably off. Reading starts by itself as soon as the car answers.")
        case .scanning:
            return Notice(dash.scan?.title ?? "Scanning", detail: (dash.scan.map { $0.stage + ". " } ?? "") + "The dashboard is paused meanwhile.")
        }
    }

    // MARK: scan / adapter

    func requestScan() { engine.requestScan() }
    func requestListen() { engine.requestListen() }
    func cancelScan() { engine.cancelScan() }
    func changeAdapter() { transport.forgetAndRescan() }

    // MARK: files

    func files() -> [RecordingStore.FileInfo] {
        session?.flush()
        return store.files()
    }

    func flush() { session?.flush() }

    /// The files the Mac has a copy of (written into the container by `tools/phone-sync.sh`).
    func backupList() -> RecordingStore.BackupList? { store.backupList() }

    /// Deletes a recording or scan file from the phone for good. Not the one that is being written.
    func delete(_ f: RecordingStore.FileInfo) -> Bool {
        let outcome = store.delete(f.name, inUse: session?.currentURL?.lastPathComponent)
        if outcome == .deleted { session?.event("Deleted file \(f.name) (\(f.size) bytes)") }
        return outcome == .deleted
    }

    // MARK: lifecycle

    func scenePhaseChanged(_ p: ScenePhase) {
        switch p {
        case .background:
            if !inBackground {
                inBackground = true
                session?.event("App went to the background")
            }
            session?.flush()
            if bgTask == .invalid {
                bgTask = UIApplication.shared.beginBackgroundTask(withName: "OBDMeter.flush") { [weak self] in
                    Task { @MainActor in self?.endBackgroundTask() }
                }
            }
        case .active:
            if inBackground {
                inBackground = false
                session?.event("App back in the foreground")
            }
            endBackgroundTask()
            signingDaysLeft = Provisioning.daysLeft()
            if messageIsFresh { startMessageTimer() }
            session?.checkGap()
            refreshRecordingState()
            island.sync(dash)       // on screen again: the island can be started
        default:
            session?.flush()
        }
    }

    private func endBackgroundTask() {
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    /// Screen stays on while a file is being recorded or a scan runs — not while waiting for the car.
    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = (recording && !recordWaiting) || dash.phase == .scanning
    }

    private func tick() {
        guard let s = session else { return }
        s.checkGap()
        if let free = store.freeBytes() {
            lowSpace = free < 300_000_000
            if free < 50_000_000 { stopRecording(note: "phone storage low, ended automatically", shown: Notice("Recording stopped", detail: "Less than 50 MB of storage is free. Delete recordings you no longer need.", level: .warning)) }
        }
    }

    private func handleLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-autoRecord") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.startRecording(.new) }
        }
        // (Not before the simulated adapter is connected, 0.8 s after the launch: a scan is refused without one.)
        if args.contains("-autoScan") { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.engine.requestScan() } }
        if args.contains("-autoListen") { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.engine.requestListen() } }
        // Simulator: a tank filled to the top (the float sits at its stop).
        if args.contains("-fullTank") { (transport as? EmulatorTransport)?.emulator.refuel = (at: 0, to: 70) }
        // Simulator: a car whose own traffic reaches the diagnostic plug (made-up IDs).
        if args.contains("-busTraffic") {
            (transport as? EmulatorTransport)?.emulator.broadcast = [0x0B4, 0x1C4, 0x2C4, 0x3B4, 0x3D3, 0x620]
        }
        // Simulator: values out of range, to see the Dynamic Island warn and pop open.
        if let emu = (transport as? EmulatorTransport)?.emulator {
            if args.contains("-ignitionOff") { emu.engineOff = { _ in true } }
            if args.contains("-hotCoolant") { emu.coolantTemp = { _ in 108 } }
            if args.contains("-hotATF") { emu.atfTemp = { _ in 117 } }
            if args.contains("-lowVolts") { emu.voltage = { _ in 12.5 } }
            if args.contains("-islandFast") { island.demoFast() }
            if args.contains("-islandDot") { island.demoDot = true }
            if let i = args.firstIndex(of: "-islandGear"), i + 1 < args.count, let c = args[i + 1].first {
                island.demoGear = (String(c), args[i + 1].hasSuffix("L"))
            }
        }
    }
}

enum AppVersion {
    static let text: String = {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let exe = Bundle.main.executableURL
        let files = [exe, exe.map { $0.appendingPathExtension("debug.dylib") },
                     Bundle.main.url(forResource: "Info", withExtension: "plist")].compactMap { $0 }
        let times = files.compactMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
        guard let t = times.max() else { return v }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(v) (\(f.string(from: t)))"
    }()
}

enum Provisioning {
    /// Days until the (free, 7-day) signing profile expires; nil in the simulator.
    static func daysLeft() -> Int? {
        #if targetEnvironment(simulator)
        // Launch argument "-previewSigning 2" (simulator): the reminder in the top line.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-previewSigning"), i + 1 < args.count { return Int(args[i + 1]) }
        #endif
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"), let end = text.range(of: "</plist>"),
              let plistData = String(text[start.lowerBound..<end.upperBound]).data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let exp = plist["ExpirationDate"] as? Date else { return nil }
        return Int((exp.timeIntervalSinceNow / 86400).rounded(.down))
    }
}
