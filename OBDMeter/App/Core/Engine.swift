import Foundation

struct LinkReply {
    enum Status { case ok, timeout, disconnected }
    var status: Status
    var text: String
    var duration: Double
}

/// The engine talks to the adapter only through this, so tests can run it on a virtual clock.
protocol VehicleLink: AnyObject {
    var isConnected: Bool { get }
    func now() -> Double
    func sleep(_ seconds: Double) async
    func send(_ command: String, timeout: Double) async -> LinkReply
    /// ATMA for `seconds`, then interrupt; returns everything printed.
    func monitor(seconds: Double) async -> LinkReply
    /// Drop and re-establish the connection to the adapter (it stopped answering even after ATZ).
    func resetLink()
}

struct Reading: Equatable {
    var value: Double
    var at: Double
}

enum EnginePhase: Equatable {
    case waitingLink, initializing, live, noVehicle, scanning
}

struct ScanProgress: Equatable {
    /// "Scanning" or "Listening".
    var title: String
    /// What is being asked right now.
    var stage: String
    var fraction: Double
    /// Set once it is over (or was refused).
    var result: Notice?

    var finished: Bool { result != nil }
    static func done(_ result: Notice) -> ScanProgress { ScanProgress(title: "", stage: "", fraction: 1, result: result) }
}

struct DashState: Equatable {
    var phase: EnginePhase = .waitingLink
    var rpm: Reading?
    var speed: Reading?
    var coolant: Reading?
    var atf: Reading?
    /// The tank level in whole litres (`FuelLevel`).
    var fuel: Reading?
    /// What the range is worked out with (L/100km): the long-term average above a third of the tank, the
    /// last 25 km below a quarter, in between a mix (`FuelEconomy.rangeL100(litres:)`).
    var rangeL100 = FuelEconomy.defaultL100
    /// This trip's consumption (L/100km), from 1 km on. A trip runs until the car has stood for over an hour.
    var tripL100: Double?
    /// The last refuel the float showed.
    var lastFill: FuelEconomy.Fill?
    var gearText: String?
    /// P / R / N / D / S from 7E0 21 25 (nil if the car does not answer it).
    var selector: String?
    /// 1–6 while in D or S (from 21 85, or estimated when `gearDerived`).
    var gearNumber: Int?
    var gearAt: Double?
    var gearDerived = false
    /// The stop in P has read enough for the fuel level (`FuelLevel.readEnough`): the P is drawn grey, on the main
    /// screen and in the island. Stays until the car leaves P (or the adapter is connected anew), also after the
    /// engine is switched off.
    var parkDone = false
    var lockup: Bool?
    var voltage: Double?
    var voltageAt: Double?
    var battery: BatteryLevel?
    /// The app's own long-term consumption (L/100km, at most the newest 5000 km); nil until it has 1000 km.
    var economy: Double?
    var economyKm: Double = 0
    /// Misfires the car counted, summed up by the app (About page).
    var misfires = MisfireLog()
    var mil: Bool?
    var dtcCount: Int?
    var rtHz: Double = 0
    var load: Double = 0
    var scan: ScanProgress?
    var adapter: String?
    var planSource = ""
    var planCount = 0
    var lastVehicleData: Double?
    var note: String?
}

final class VehicleEngine: @unchecked Sendable {
    let link: VehicleLink
    let store: RecordingStore?
    /// Pads the scheduler's cost estimate of a slow item (see Scheduler); the 70 % limit itself is the budget below.
    let idleRatio = 3.0 / 7.0
    static let budgetRate = 0.7
    static let budgetCap = 0.7
    var onState: ((DashState) -> Void)?
    var stopAt: Double?          // tests: stop when the link clock passes this

    private let lock = NSLock()
    private var _sink: RecordSink?
    private var _scanRequested = false
    private var _scanCancel = false
    private var _listenRequested = false
    private var _onceRequested = false
    private var _stopped = false
    /// The fuel accounting as it stands, while the saved file is behind it (`saveBeforeExit` runs on another thread
    /// than the read loop). nil: nothing new since the last save.
    private var _unsavedEconomy: FuelEconomy?

    var state = DashState()
    var header: ECU?
    var extActive: UInt8?
    var countSuffixOK = false
    /// Whether this adapter's handling of the response count has been tried yet (a start is recorded before the
    /// session's own test of it: until then the count is sent on trust, and dropped if the adapter answers "?").
    var countSuffixKnown = false
    var consecutiveTimeouts = 0
    var scheduler: Scheduler?
    var gearEstimator: GearEstimator
    var economy: FuelEconomy
    /// Misfire counts read from the car, summed up over the drives (`MisfireLog`).
    var misfires: MisfireLog
    var lastMisfireSave = -Double.infinity
    /// When the running engine was started (wall clock): the start was seen, or the engine computer's run time
    /// (01 1F) told. nil: not running, or not known yet. Tells one drive from the next for the misfire counts.
    var engineStartWall: Double?
    /// The plan reads the run time (the car has 01 1F): the items to ask for it right away.
    var runTimeIDs: [String] = []
    /// Misfire counters were read with the engine running before it was known when it was started: since when
    /// (they are counted with the next read; a count only goes up during a drive, so nothing is lost).
    var misfireHeldSince: Double?
    /// The run time did not come although it was asked for: go by the time since the last reading instead.
    var runTimeGivenUp = false
    var batteryMonitor = BatteryMonitor()
    var lockupDetector = LockupDetector()
    /// Lock-up flag of 21 85 (set in sixth gear above about 80 km/h).
    var lockupFlag = false
    var engineLoad: Reading?
    /// 01 03 fuel system status (4 at light load = deceleration fuel cut).
    var fuelStatus: Reading?
    /// The plan reads the injection block every second: the fuel burned comes from it (else from the air flow).
    var injectionPrimary = false
    var lastInjection = -Double.infinity
    var loggedLevel = -1.0
    /// While the car is silent: the last adapter voltage, and how many probes are still owed after a step in it.
    private var quietVoltage: Double?
    var quietProbes = 0
    /// When the adapter's voltage was last read because the engine was not running.
    var lastStandingVoltage = -Double.infinity
    var standingLevel: Double?
    var prevStanding: Double?
    var restVoltage: Double?
    var crankDipAt: Double?
    var crankLowest: Double?
    /// Engine not running: the voltage readings of the last 3 s (to tell a step in it, and its level) and the
    /// last one that went into the recording.
    var watchRing: [(at: Double, v: Double)] = []
    var watchLogged: (at: Double, v: Double)?
    /// The engine was seen standing still (ignition on) since it last ran.
    var sawStill = false
    /// When the last record of a start ended, and whether it saw the engine catch.
    var captureEnded = -Double.infinity
    var captureSawRunning = false
    /// Every start the app has recorded, with its verdict (`StartLog`, saved as starts.json).
    var startLog: StartLog
    /// The engine computer's record of the start (7E0 21 37) is due at this moment (link clock), for the start
    /// logged at `startBlockFor`. `startBlockRefused`: the car refused it on this connection.
    var startBlockDue: Double?
    var startBlockFor: Date?
    var startBlockRefused = false
    /// A record of a start goes on this long after the engine has caught, and lasts this long at most.
    static let captureTail = 2.0
    static let captureMax = 10.0
    /// While the car is silent the voltage is read this often for the first half hour, then every 2 s.
    static let watchInterval = 0.1
    static let watchFastFor = 1800.0
    var gearBlockOK: Bool?
    var gearBlockMisses = 0
    /// The realtime 21 85 read of the current plan (7E1 on this car).
    var gearItemID: String?
    /// The realtime 7E0 21 22 read of the daily plan: the gear while driving comes from it (`Dash.gear22`), and
    /// 21 85 is the fallback. nil: not known yet whether the car answers it; false: it does not (or the plan
    /// has no such read).
    var gear22ItemID: String?
    var gear22OK: Bool?
    var gear22Misses = 0
    /// When 21 22 last gave a gear. While it does, 21 85's (read half a second apart, a shift in between)
    /// is not shown.
    var gear22At = -Double.infinity
    /// Realtime reads the car refused (not the gear block / turbine speed, which have their own handling).
    var rtRefusals: [String: Int] = [:]
    /// Blocks under study that have answered since the app started: never taken for blocks this car lacks.
    var studyAnswered: Set<String> = []
    /// The adapter is being set up again after it restarted by itself (see `exec`), and when that was last done.
    var reapplying = false
    var lastReapply = -Double.infinity
    private(set) var adapterRestarts = 0
    /// The last AT command the adapter refused, with its answer (for scan notes).
    var lastFailedAT: String?
    var sessionStart = 0.0
    var lastEconomySave = -Double.infinity
    var shift: String?
    /// When 21 25 last gave a position (P/R/N/D); since when the mode is decided (session start, car answering
    /// again).
    var shiftAt = -Double.infinity
    var modeStart = 0.0
    /// P mode (gear P and speed 0) or driving mode; `modeLoose`: decided from the speed alone (no gear known).
    /// `pModeSince`: when P mode (with the gear known) began.
    var pMode = true
    var modeLoose = false
    var pModeSince: Double?
    /// The injection block and P/R/N/D in one request (`PlanBuilder.combinedCommand`): its realtime item, and how
    /// many times in a row it came back incomplete, empty or refused while the engine computer answered the rest.
    var combinedItemID: String?
    var combinedFails = 0
    /// The Bluetooth link was down, and this was written into the recording (`runForever`).
    var linkWaitLogged = false
    var gearNum: Int?
    var mode01: [UInt16: Set<UInt8>] = [:]
    var mode06: Set<UInt8> = []
    var scanSink: RecordSink?
    var adapterInfo = ""
    var quietAnnounced = false
    var lastQuietProbe = -Double.infinity
    private(set) var adapterResets = 0
    var adapterFailures = 0
    private var budget = VehicleEngine.budgetCap
    private var budgetAt: Double?
    private var busyMinute = 0.0
    /// Answers that came back cut short (see `runItem`): in all, and in the current minute for the stat line.
    private(set) var cutAnswers = 0
    private var cutMinute = 0
    private var busyMinuteStart = 0.0
    private var busyShort = 0.0
    private var busyShortStart = 0.0
    private var rtTimes: [Double] = []
    private var lastPublish = -1.0
    private var lastStat = 0.0
    private var lastGearSave = 0.0
    private var task: Task<Void, Never>?

    init(link: VehicleLink, store: RecordingStore?) {
        self.link = link
        self.store = store
        self.gearEstimator = store?.loadGear() ?? GearEstimator()
        self.economy = store?.loadEconomy() ?? FuelEconomy()
        self.misfires = store?.loadMisfires() ?? MisfireLog()
        self.startLog = store?.loadStartLog() ?? StartLog()
        state.misfires = misfires
        updateFuelState()
        _unsavedEconomy = nil       // just read from the file
    }

    // MARK: thread-safe controls

    private func locked<T>(_ f: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return f()
    }

    var sink: RecordSink? { locked { _sink } }

    /// Starting a recording also re-reads the one-time information (VIN, ECU info, DTCs) into the new file.
    func setSink(_ s: RecordSink?) { locked { _sink = s; if s != nil { _onceRequested = true } } }
    /// A new recording file was opened: put VIN, ECU info and DTCs into it too.
    func requestOnceReads() { locked { _onceRequested = true } }
    func requestScan() { locked { _scanRequested = true; _scanCancel = false } }
    /// "Listen to bus": only the listening of the scan, on its own (see `runListen`).
    func requestListen() { locked { _listenRequested = true; _scanCancel = false } }
    var listenRequested: Bool { locked { _listenRequested } }
    func clearListenRequest() { locked { _listenRequested = false; _scanCancel = false } }
    /// Also cancels a listen.
    func cancelScan() { locked { _scanCancel = true } }
    var scanRequested: Bool { locked { _scanRequested } }
    var scanCancelled: Bool { locked { _scanCancel } }
    func clearScanRequest() { locked { _scanRequested = false; _scanCancel = false } }

    /// The app is about to be closed: what was burned and driven since the last save (at most a minute) goes into
    /// the file now. Callable from any thread.
    func saveBeforeExit() {
        if let e = locked({ _unsavedEconomy }) { store?.saveEconomy(e) }
    }
    func markEconomyUnsaved() { locked { _unsavedEconomy = economy } }
    func markEconomySaved() { locked { _unsavedEconomy = nil } }

    /// Why a scan or a listen cannot begin.
    enum ScanRefusal {
        case adapterNotConnected, carSilent

        /// For the main screen.
        var shown: String {
            switch self {
            case .adapterNotConnected: return "The adapter is not ready. Try again once it is connected."
            case .carSilent: return "The car does not answer. Switch the ignition on and try again."
            }
        }
        /// For the recording.
        var text: String {
            switch self {
            case .adapterNotConnected: return "the adapter is not ready"
            case .carSilent: return "no answer from the car"
            }
        }
    }

    func refuseScanRequest(_ why: ScanRefusal) {
        let asked: String? = locked {
            guard _scanRequested || _listenRequested else { return nil }
            let what = _scanRequested ? "Scan" : "Listen"
            _scanRequested = false
            _listenRequested = false
            _scanCancel = false
            return what
        }
        guard let what = asked else { return }
        // Without the result of an earlier scan first, so that the same refusal twice is shown twice.
        state.scan = nil
        event("\(what) not started: \(why.text)")
        state.scan = .done(Notice("\(what) not started", detail: why.shown, level: .warning))
        publish(force: true)
    }

    var stopped: Bool {
        if locked({ _stopped }) || Task.isCancelled { return true }
        if let s = stopAt, link.now() >= s { return true }
        return false
    }

    func start() {
        task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.runForever()
        }
    }

    func stop() {
        locked { _stopped = true }
        task?.cancel()
    }

    // MARK: main loop

    func runForever() async {
        while !stopped {
            guard link.isConnected else {
                if !linkWaitLogged {
                    linkWaitLogged = true
                    sink?.event("Waiting for the Bluetooth link")
                }
                setPhase(.waitingLink)
                refuseScanRequest(.adapterNotConnected)
                header = nil
                extActive = nil
                await link.sleep(0.5)
                continue
            }
            if linkWaitLogged {
                linkWaitLogged = false
                sink?.event("Bluetooth connected")
            }
            if state.phase == .waitingLink, state.parkDone {
                // Connected anew: the P is coloured again until the next stop has read enough.
                state.parkDone = false
            }
            setPhase(.initializing)
            guard await initAdapter() else {
                if link.isConnected { noteAdapterFailure() }
                refuseScanRequest(.adapterNotConnected)
                await link.sleep(2)
                continue
            }
            guard await waitForVehicle() else {
                if link.isConnected && consecutiveTimeouts >= 3 { noteAdapterFailure() }
                continue
            }
            if scanRequested {
                await runScan()
                continue
            }
            if listenRequested {
                await runListen()
                continue
            }
            await startSession()
            await pollLoop()
            saveEconomy()       // the link is gone, the adapter hangs, a scan begins: nothing more is counted for now
            if link.isConnected && consecutiveTimeouts >= 3 { noteAdapterFailure() }
        }
        publish(force: true)
    }

    /// The adapter stopped answering. After three failed re-initialisations in a row, drop the
    /// Bluetooth connection and connect again (a hung adapter usually recovers that way).
    func noteAdapterFailure() {
        adapterFailures += 1
        guard adapterFailures >= 3 else { return }
        adapterFailures = 0
        adapterResets += 1
        event("Adapter still silent after several resets: dropping Bluetooth and reconnecting")
        header = nil
        extActive = nil
        link.resetLink()
    }

    func initAdapter() async -> Bool {
        header = nil
        extActive = nil
        consecutiveTimeouts = 0
        let z = await link.send("ATZ", timeout: 5)
        if z.status == .disconnected { return false }
        await link.sleep(0.3)
        for cmd in Self.setupCommands {
            let r = await link.send(cmd, timeout: 2)
            if r.status == .disconnected { return false }
            if r.status == .timeout {
                event("Adapter did not answer during initialisation (\(cmd))")
                return false
            }
            if cmd == "ATSP6" && r.text.contains("?") {
                event("Adapter does not support CAN 11-bit 500k (ATSP6)")
                return false
            }
        }
        let v = await link.send("ATI", timeout: 2)
        let d = await link.send("AT@1", timeout: 2)
        adapterInfo = [Self.clean(v.text), Self.clean(d.text)].filter { !$0.isEmpty && $0 != "?" }.joined(separator: " / ")
        state.adapter = adapterInfo
        sink?.info("adapter", adapterInfo)
        return true
    }

    /// The adapter's settings, after ATZ: no echo, no line feeds, no spaces, CAN IDs shown, adaptive timing,
    /// CAN 11 bit 500k, ISO-TP formatting, flow control.
    static let setupCommands = ["ATE0", "ATL0", "ATS0", "ATH1", "ATAT1", "ATSP6", "ATCAF1", "ATCFC1"]

    static func looksRestarted(_ text: String, wire: String) -> Bool {
        let w = wire.uppercased()
        if w.hasPrefix("ATZ") || w.hasPrefix("ATWS") || w.hasPrefix("ATD") || w.hasPrefix("ATI") || w.hasPrefix("ATE") { return false }
        let lines = text.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { $0.uppercased().replacingOccurrences(of: " ", with: "") }
            .filter { !$0.isEmpty && $0 != ">" }
        if lines.first == w.replacingOccurrences(of: " ", with: "") { return true }
        return lines.contains { $0.hasPrefix("ELM327") || $0.contains("LVRESET") }
    }

    /// Sets the adapter up again without restarting it (it has just restarted by itself). false: it did not take.
    func reapplySettings() async -> Bool {
        reapplying = true
        defer { reapplying = false }
        header = nil
        extActive = nil
        for cmd in Self.setupCommands {
            let (r, p) = await exec(cmd, ecu: nil, record: cmd)
            guard r.status == .ok else { return false }
            if case .error = p.status { return false }
        }
        return true
    }

    static func clean(_ text: String) -> String {
        text.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("AT") }
            .joined(separator: " ")
    }

    /// Waits until the engine ECU answers 01 00 (ignition on). Returns false on disconnect / stop / adapter stuck.
    func waitForVehicle() async -> Bool {
        let since = link.now()
        var announced = false
        quietAnnounced = false
        while !stopped && link.isConnected {
            guard await setHeader(.engine) else { return false }
            let (r, p) = await exec("0100", ecu: .engine)
            if r.status == .disconnected { return false }
            if case .positive = Interpret.outcome(p, rx: ECU.engine.rx, ext: nil, request: [0x01, 0x00]) {
                if announced { event("Car answering") }
                quietAnnounced = false
                return true
            }
            if consecutiveTimeouts >= 3 { return false }
            if !announced {
                setPhase(.noVehicle)
                event("No answer from the car (ignition not on?), waiting")
                announced = true
            }
            refuseScanRequest(.carSilent)
            publish(force: true)
            guard await waitBeforeProbe(since: since) else { return false }
        }
        return false
    }

    func startSession() async {
        setPhase(.live)
        sessionStart = link.now()
        resetMode()
        await captureStart(atFirstAnswer: true)
        mode01[0x7E0] = await readBitmap(.engine, service: 0x01)
        mode01[0x7E1] = await readBitmap(.trans, service: 0x01)
        mode06 = await readBitmap(.engine, service: 0x06)
        // Response-count suffix ("01001"): lets the adapter return right after a single-frame answer.
        if await setHeader(.engine) {
            let (_, p) = await exec("01001", ecu: .engine, record: "0100")
            countSuffixOK = Interpret.outcome(p, rx: ECU.engine.rx, ext: nil, request: [0x01, 0x00]).isPositive
            countSuffixKnown = true
        }
        let scan = store?.loadLatestScan()
        let plan = PlanBuilder.build(scan: scan, mode01: mode01, mode06: mode06, includeGearBlock: gearBlockOK != false,
                                     includeGear22: gear22OK != false)
        scheduler = Scheduler(realtime: plan.realtime, items: plan.items, now: link.now(), idleRatio: idleRatio,
                              realtimePeriod: plan.realtimePeriod, startWithCurrentECU: plan.focus == .daily)
        state.planSource = plan.source
        state.planCount = plan.items.count + plan.realtime.count
        gearItemID = plan.gear?.id
        gear22ItemID = plan.gear22?.id
        runTimeIDs = (plan.items + plan.realtime).filter { $0.ecu == .engine && ($0.mode01PIDs?.contains(Catalog.runTimePID) ?? false) }.map(\.id)
        runTimeGivenUp = false
        startBlockRefused = false
        combinedItemID = plan.realtime.first { $0.ecu == .engine && $0.command == PlanBuilder.combinedCommand }?.id
        combinedFails = 0
        injectionPrimary = plan.realtime.contains { $0.ecu == .engine && ($0.command == "213C" || $0.command == PlanBuilder.combinedCommand) }
        lastInjection = -Double.infinity
        if plan.gear == nil { gearBlockOK = false }
        if plan.gear22 == nil { gear22OK = false }
        state.gearDerived = gearBlockOK == false && gear22OK == false
        economySessionStarted()
        var info = "\(plan.source), \(state.planCount) commands, count-suffix=\(countSuffixOK)"
        if let g = plan.gear22 { info += ", gear \(g.ecu.key) 21 22" }
        if let g = plan.gear { info += plan.gear22 == nil ? ", gear \(g.ecu.key) 21 85" : " (fallback \(g.ecu.key) 21 85)" }
        if !plan.mirrors.isEmpty {
            info += ", skipped duplicate IDs " + plan.mirrors.sorted { $0.key < $1.key }.map { "\($0.key.key)=\($0.value.key)" }.joined(separator: " ")
        }
        sink?.info("plan", info)
        let recording = sink != nil
        locked { _onceRequested = recording }
        let now = link.now()
        busyMinute = 0
        busyMinuteStart = now
        busyShort = 0
        busyShortStart = now
        lastStat = now
    }

    func pollLoop() async {
        guard let sched = scheduler else { return }
        var lastRTData = link.now()
        var offline = false
        var offlineSince = 0.0
        sawStill = false
        while !stopped {
            if !link.isConnected {
                event("Bluetooth disconnected")
                return
            }
            // (While the car is silent the request is settled below: the car is asked once more, then it is refused.)
            if !offline, scanRequested || listenRequested { return }
            if consecutiveTimeouts >= 3 {
                event("Adapter not answering, re-initialising")
                return
            }
            if locked({ () -> Bool in let o = _onceRequested; _onceRequested = false; return o }) {
                await onceReads()
            }
            if offline {
                let probe = sched.hasRealtime ? sched.probeRealtime : [PollItem(.engine, "0100", .realtime)]
                if await runRealtime(probe, sched) {
                    offline = false
                    quietAnnounced = false
                    lastRTData = link.now()
                    setPhase(.live)
                    event("Car answering again")
                    await captureStart(atFirstAnswer: true)
                    economySessionStarted()
                    sched.resume(now: link.now())
                    resetMode()
                } else {
                    refuseScanRequest(.carSilent)
                    if !(await waitBeforeProbe(since: offlineSince)) { continue }
                }
                periodic(sched)
                continue
            }
            // Ignition on, engine not running: the voltage ten times a second, also between the reads of the
            // plan (which has it every 30 s). When the starter turns (the voltage dipping, or a cranking speed)
            // its run is recorded like any other; an engine spinning down after being switched off is not a start.
            sched.engineRunning = engineRunning(link.now())
            if engineRunning(link.now()) {
                sawStill = false
            } else if engineStopped(link.now()) {
                let rpm = state.rpm?.value ?? 0
                if rpm < 30 {
                    // Just stopped, the engine computer still answers: the misfire count once more, now.
                    if !sawStill { sched.bringForward([Self.misfireID(Catalog.misfireAllMID)], now: link.now()) }
                    sawStill = true
                    engineStartWall = nil
                }
                if sawStill && rpm < 30 && link.now() - lastStandingVoltage >= Self.watchInterval { await watchVoltage() }
                if sawStill && (rpm >= 30 || crankDipAt != nil) {
                    sawStill = false
                    await captureStart()
                    lastRTData = link.now()
                    continue
                }
            }
            if let due = startBlockDue, link.now() >= due { await readStartBlock() }
            switch sched.next(now: link.now(), header: header) {
            case .wait(let dt):
                await link.sleep(min(dt, sawStill ? Self.watchInterval : 0.25))
            case .run(let items):
                if items.first?.tier == .realtime {
                    if await runRealtime(items, sched) { lastRTData = link.now() }
                } else {
                    for it in items {
                        if await starterSeenBetweenReads() { break }
                        await runItem(it, sched)
                        if !link.isConnected { break }
                    }
                }
            }
            if link.now() - lastRTData > 6 {
                offline = true
                offlineSince = link.now()
                setPhase(.noVehicle)
                event("No answer from the car (engine switched off?), probing every 2 s for now")
                misfireDriveEnded()
                saveEconomy()
                engineStartWall = nil
                startBlockDue = nil
            }
            periodic(sched)
        }
    }

    func runRealtime(_ items: [PollItem], _ sched: Scheduler) async -> Bool {
        var any = false
        for it in items {
            if await starterSeenBetweenReads() { break }
            // (The adapter's own voltage, read in P mode, is no answer from the car.)
            if await runItem(it, sched).isPositive, !it.isVoltage { any = true }
            if !link.isConnected { break }
        }
        if any {
            let now = link.now()
            rtTimes.append(now)
            while let f = rtTimes.first, f < now - 10 { rtTimes.removeFirst() }
        }
        return any
    }

    @discardableResult
    func runItem(_ it: PollItem, _ sched: Scheduler) async -> ReplyOutcome {
        // Missing answers only count against an item while the car is otherwise answering.
        sched.vehicleResponsive = state.rpm.map { link.now() - $0.at < 3 } ?? false
        if it.isVoltage {
            let (r, p) = await exec("ATRV", ecu: nil, record: "ATRV")
            let v = Self.voltage(p)
            if let v = v {
                setVoltage(v)
                sink?.value("voltage", String(format: "%.1f", v))
            }
            sched.completed(it.id, now: link.now(), duration: r.duration, outcome: v != nil ? .positive([]) : .noData, frames: 0)
            return v != nil ? .positive([]) : .noData
        }
        guard await setHeader(it.ecu) else {
            sched.completed(it.id, now: link.now(), duration: 0, outcome: .error("header"), frames: 0)
            return .error("header")
        }
        let expect = countSuffixOK ? sched.frames(it.id).flatMap { (1...15).contains($0) ? $0 : nil } : nil
        let wire = it.command + (expect.map { String($0, radix: 16).uppercased() } ?? "")
        // The meter sends long answers slowly: with adaptive timing the adapter gives up after two frames.
        if it.patient { _ = await at("ATAT0") }
        let (r, p) = await exec(wire, ecu: it.ecu, record: it.command)
        if it.patient { _ = await at("ATAT1") }
        var o: ReplyOutcome
        switch r.status {
        case .ok: o = Interpret.outcome(p, rx: it.ecu.rx, ext: it.ecu.ext, request: it.request)
        case .timeout: o = .noData
        case .disconnected: o = .error("disconnected")
        }
        let shape = ISOTP.shape(p.frames, from: it.ecu.rx, ext: it.ecu.ext)
        if o.isPositive, let s = shape, s.got < s.needed {
            // Cut short: the answer is longer than the count that went with the request (it has grown since its
            // length was learned), or the adapter gave up early. Not a reading. Next time ask for all of it;
            // the ECU may still be sending the rest, so let that pass before the next request.
            o = .error("incomplete")
            cutAnswers += 1
            cutMinute += 1
            sched.setFrames(it.id, s.needed)
            if expect != nil { await link.sleep(0.15) }
        }
        // No answer to a request that announced several frames: do not insist on the count. The next request
        // goes out plain (slower, once) and the length is learned again.
        if case .noData = o, let e = expect, e >= 2 { sched.setFrames(it.id, nil) }
        sched.completed(it.id, now: link.now(), duration: r.duration, outcome: o, frames: shape?.needed ?? 0)
        handle(it, o, sched)
        return o
    }

    func resetMode() {
        shiftAt = -Double.infinity
        modeStart = link.now()
        pMode = true
        modeLoose = false
        pModeSince = nil
    }

    // MARK: one-time reads (start of a recording)

    func onceReads() async {
        sink?.info("adapter", adapterInfo)
        _ = await exec("ATDP", ecu: nil, record: "ATDP")
        _ = await exec("ATRV", ecu: nil, record: "ATRV")
        for ecu in [ECU.engine, ECU.trans] {
            if ecu == .trans && (mode01[0x7E1] ?? []).isEmpty { continue }
            _ = await readBitmap(ecu, service: 0x01)
            let s09 = await readBitmap(ecu, service: 0x09)
            for info in [0x02, 0x04, 0x06, 0x0A] as [UInt8] where s09.contains(info) {
                await watchDuringSetup()
                guard await setHeader(ecu) else { break }
                _ = await exec("09" + Hex.h2(info), ecu: ecu, timeout: 3)
            }
            for c in ["03", "07", "0A"] {
                await watchDuringSetup()
                guard await setHeader(ecu) else { break }
                _ = await exec(c, ecu: ecu)
            }
        }
    }

    func readBitmap(_ ecu: ECU, service: UInt8) async -> Set<UInt8> {
        var s = Set<UInt8>()
        var base: UInt8 = 0
        while true {
            await watchDuringSetup()
            guard await setHeader(ecu) else { break }
            let (r, p) = await exec(Hex.h2(service) + Hex.h2(base), ecu: ecu)
            if r.status == .disconnected { break }
            guard case .positive(let m) = Interpret.outcome(p, rx: ecu.rx, ext: ecu.ext, request: [service, base]),
                  m.count >= 6 else { break }
            s.formUnion(Mode01.supported(base: base, bitmap: Array(m[2..<6])))
            let next = Int(base) + 0x20
            if next <= 0xE0 && s.contains(UInt8(next)) { base = UInt8(next) } else { break }
        }
        return s
    }

    // MARK: adapter I/O

    /// Refills the adapter budget for the time that has passed.
    private func refillBudget() {
        let now = link.now()
        if let at = budgetAt { budget = min(Self.budgetCap, budget + max(0, now - at) * Self.budgetRate) }
        budgetAt = now
    }

    /// Sends one command and records the raw answer. Waits first if the adapter budget is used up
    /// (adapter busy ≤ 70 % of any stretch of time, see `budgetRate`).
    @discardableResult
    func exec(_ wire: String, ecu: ECU?, record: String? = nil, timeout: Double = 2.0) async -> (LinkReply, ELMParsed) {
        refillBudget()
        if budget < -0.0005 {
            await link.sleep(-budget / Self.budgetRate)
            refillBudget()
        }
        let r = await link.send(wire, timeout: timeout)
        budget -= r.duration
        busyMinute += r.duration
        busyShort += r.duration
        let p = ELMParser.parse(r.text)
        let recName = record ?? (ecu != nil ? wire : nil)
        if let name = recName, let target = scanSink ?? sink {
            let data: String
            switch r.status {
            case .ok: data = p.recordField
            case .timeout: data = "TIMEOUT"
            case .disconnected: data = "DISCONNECTED"
            }
            target.raw(ecu: ecu?.key ?? "ELM", cmd: name, data: data, ms: Int((r.duration * 1000).rounded()))
        }
        switch r.status {
        case .timeout: consecutiveTimeouts += 1
        case .ok: consecutiveTimeouts = 0
        case .disconnected: break
        }
        // The adapter restarted by itself: set it up again and ask once more (at most every 2 s; when that does not
        // take, the whole start-up again, ATZ included).
        if r.status == .ok, !reapplying, Self.looksRestarted(r.text, wire: wire), link.now() - lastReapply >= 2 {
            lastReapply = link.now()
            adapterRestarts += 1
            guard await reapplySettings() else {
                event("The OBD adapter reset itself (answers carry the echo); setting it up again failed, initialising from scratch")
                consecutiveTimeouts = max(consecutiveTimeouts, 3)
                return (r, p)
            }
            event("The OBD adapter reset itself (answers carry the echo, probably low voltage while cranking); set up again")
            if let ecu = ecu, !(await setHeader(ecu)) { return (r, p) }
            return await exec(wire, ecu: ecu, record: record, timeout: timeout)
        }
        return (r, p)
    }

    func at(_ cmd: String) async -> Bool {
        let (r, p) = await exec(cmd, ecu: nil)
        var ok = r.status == .ok
        if case .error = p.status { ok = false }
        if !ok { lastFailedAT = cmd + (r.status == .ok ? "→" + Self.clean(r.text) : (r.status == .timeout ? "→timeout" : "→disconnected")) }
        return ok
    }

    /// ATSH (and extended addressing for ECUs behind the 750 gateway).
    func setHeader(_ ecu: ECU) async -> Bool {
        if header == ecu { return true }
        if let ext = ecu.ext {
            if header?.tx != ecu.tx || extActive == nil {
                guard await at("ATFCSH" + Hex.h3(ecu.tx)), await at("ATFCSM1") else { header = nil; return false }
            }
            if extActive != ext {
                guard await at("ATCEA" + Hex.h2(ext)), await at("ATFCSD" + Hex.h2(ext) + "300000") else {
                    header = nil
                    return false
                }
                extActive = ext
            }
        } else if extActive != nil {
            _ = await at("ATCEA")
            _ = await at("ATFCSM0")
            extActive = nil
        }
        if header?.tx != ecu.tx {
            guard await at("ATSH" + Hex.h3(ecu.tx)) else { header = nil; return false }
        }
        header = ecu
        return true
    }

    // MARK: state

    func event(_ text: String) {
        sink?.event(text)
        state.note = text
        publish(force: true)
    }

    func setPhase(_ p: EnginePhase) {
        if state.phase != p {
            state.phase = p
            publish(force: true)
        }
    }

    func periodic(_ sched: Scheduler) {
        let now = link.now()
        if now - busyShortStart >= 10 {
            state.load = busyShort / max(0.001, now - busyShortStart)
            busyShort = 0
            busyShortStart = now
        }
        if now - lastStat >= 60 {
            let st = sched.takeStats(now: now)
            let load = busyMinute / max(0.001, now - busyMinuteStart)
            sink?.stat(st.line + String(format: " busy=%.0f%%", load * 100) + (cutMinute > 0 ? " cut=\(cutMinute)" : ""))
            busyMinute = 0
            cutMinute = 0
            busyMinuteStart = now
            lastStat = now
            if now - lastGearSave > 300 {
                store?.saveGear(gearEstimator)
                lastGearSave = now
            }
        }
        publish()
    }

    func publish(force: Bool = false) {
        let now = link.now()
        guard force || now - lastPublish >= 0.2 else { return }
        lastPublish = now
        while let f = rtTimes.first, f < now - 10 { rtTimes.removeFirst() }
        state.rtHz = Double(rtTimes.count) / 10.0
        onState?(state)
    }
}
