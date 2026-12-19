import ActivityKit
import AVFoundation
import SwiftUI
import UIKit

@MainActor
final class LiveIsland {
    typealias State = OBDMeterLiveAttributes.ContentState

    private var activity: Activity<OBDMeterLiveAttributes>?
    /// Simulator demo (`-islandDot`): see `ContentState.dotDemo`.
    var demoDot = false
    /// Simulator demo (`-islandGear 5L`, `-islandGear P`): this gear instead of the emulated car's, with an
    /// "L" for the lock-up box.
    var demoGear: (text: String, locked: Bool)?
    private var alerts: IslandAlerts
    private let tone = AlertTone()
    private var sent: State?
    private var sentAt = 0.0
    private var startedAt = 0.0
    private var lastTry = -100.0
    private var wasActive = false
    /// Ended because the car stayed silent: not started again until it answers or the app is opened anew.
    private var quietEnded = false
    private var sending: Task<Void, Never>?
    private var linkLost: Task<Void, Never>?
    private var bg: UIBackgroundTaskIdentifier = .invalid

    static let fuelKey = "OBDMeter.island.fuelWarned"
    /// An unchanged island is sent again this often, so that it does not turn stale while the app runs.
    static let heartbeat = 60.0
    static let staleAfter = 150.0
    /// Updates closer together than this are merged (the next dashboard update sends the newest state).
    static let minGap = 2.0
    /// The same for a change of the gear or the lock-up.
    static let gearGap = 1.0
    /// The adapter is gone: the island ends after this many seconds.
    static let endAfterLinkLost = 15.0
    /// The adapter is there but the car has not answered for this long (ignition off): the island ends.
    static let endAfterSilence = 600.0

    init() {
        alerts = IslandAlerts(fuelWarned: UserDefaults.standard.bool(forKey: Self.fuelKey))
        // One left from before (iOS relaunched the app, or the app was closed without ending it), stale or not:
        // carry on with it. If the adapter is not connected within 15 s it is ended (`armLinkLost`: the timer
        // runs by itself, the dashboard does not change while the app waits for the link).
        let old = Activity<OBDMeterLiveAttributes>.activities.filter { !Self.gone($0.activityState) }
        activity = old.first
        startedAt = ProcessInfo.processInfo.systemUptime
        for extra in old.dropFirst() { Task { await extra.end(nil, dismissalPolicy: .immediate) } }
        if activity != nil { armLinkLost() }
    }

    /// Ended or swiped away: no longer the app's. A stale one (not updated for `staleAfter`) still is.
    private static func gone(_ s: ActivityState) -> Bool {
        switch s {
        case .ended, .dismissed: return true
        default: return false
        }
    }

    /// The app is being closed: every island is ended, waiting at most about 2 s. Called on the main thread; the
    /// ending runs on a detached task (not on the main actor, which is blocked here waiting for it).
    func endAllBeforeExit() {
        linkLost?.cancel()
        linkLost = nil
        activity = nil
        sent = nil
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for a in Activity<OBDMeterLiveAttributes>.activities {
                await a.end(nil, dismissalPolicy: .immediate)
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    /// Call with every new dashboard state.
    func sync(_ dash: DashState) {
        let now = ProcessInfo.processInfo.systemUptime
        let active = UIApplication.shared.applicationState == .active
        if active && !wasActive { quietEnded = false }
        wasActive = active
        let face = IslandFace.make(dash: dash, now: now)
        if face.live { quietEnded = false }

        if let a = activity, Self.gone(a.activityState) {      // ended by the system (8 hours) or swiped away
            activity = nil
            sent = nil
        }
        if activity == nil, active, !quietEnded, dash.phase != .waitingLink, now - lastTry >= 10 {
            lastTry = now
            start(face, now: now)
        }

        let warned = alerts.fuelWarned
        let pop = activity != nil || active ? alerts.check(face, now: now) : nil
        if alerts.fuelWarned != warned { UserDefaults.standard.set(alerts.fuelWarned, forKey: Self.fuelKey) }
        if let pop { tone.play(pop.level) }

        guard activity != nil else { return }
        if dash.phase == .waitingLink {
            armLinkLost()
        } else {
            linkLost?.cancel()
            linkLost = nil
            releaseBackground()
        }
        if now - max(dash.lastVehicleData ?? 0, startedAt) > Self.endAfterSilence {
            quietEnded = true
            end()
            return
        }
        let state = state(face)
        if let pop, !active {
            push(state, alert: pop, now: now)       // on screen the main screen blinks instead
        } else if state != sent || now - sentAt >= Self.heartbeat {
            // A gear change or the lock-up goes out sooner than the other figures: a gear lasts seconds.
            let gearChanged = state.gear != sent?.gear || state.locked != sent?.locked || state.parkDone != sent?.parkDone
            if now - sentAt >= (gearChanged ? Self.gearGap : Self.minGap) { push(state, now: now) }
        }
    }

    // MARK: the activity

    private func start(_ face: IslandFace, now: Double) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = state(face)
        do {
            activity = try Activity.request(attributes: OBDMeterLiveAttributes(), content: Self.content(state), pushType: nil)
            sent = state
            sentAt = now
            startedAt = now
        } catch {
            // Not possible right now; asked again in 10 s while the app is on screen.
        }
    }

    private static func content(_ s: State) -> ActivityContent<State> {
        ActivityContent(state: s, staleDate: Date().addingTimeInterval(staleAfter))
    }

    private func push(_ state: State, alert pop: IslandAlerts.Pop? = nil, now: Double) {
        guard let a = activity else { return }
        sent = state
        sentAt = now
        let content = Self.content(state)
        let alert = pop.map { Self.alert($0, state) }
        let before = sending
        sending = Task {
            await before?.value
            await a.update(content, alertConfiguration: alert)
        }
    }

    private func end() {
        linkLost?.cancel()
        linkLost = nil
        guard let a = activity else {
            releaseBackground()
            return
        }
        activity = nil
        sent = nil
        let before = sending
        sending = Task { [weak self] in
            await before?.value
            await a.end(nil, dismissalPolicy: .immediate)
            self?.releaseBackground()
        }
    }

    /// The adapter is gone. The app has only seconds left to run, so the island is ended soon; a background
    /// task keeps the app going that long.
    private func armLinkLost() {
        guard linkLost == nil else { return }
        if bg == .invalid {
            bg = UIApplication.shared.beginBackgroundTask(withName: "OBDMeter.island") { [weak self] in
                Task { @MainActor in
                    self?.end()
                    self?.releaseBackground()       // the time is up: the task has to be given back now
                }
            }
        }
        linkLost = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.endAfterLinkLost * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }

    private func releaseBackground() {
        guard bg != .invalid, linkLost == nil else { return }
        UIApplication.shared.endBackgroundTask(bg)
        bg = .invalid
    }

    // MARK: what is sent

    private func state(_ f: IslandFace) -> State {
        var s = Self.state(f)
        if demoDot { s.dotDemo = true }
        if let g = demoGear {
            s.gear = g.text
            s.locked = g.locked
        }
        return s
    }

    static func state(_ f: IslandFace) -> State {
        var s = State()
        s.coolant = f.coolant.map { Int($0.rounded()) }
        s.atf = f.atf.map { Int($0.rounded()) }
        s.volts = f.volts.map { ($0 * 10).rounded() / 10 }
        s.usableKm = f.usableKm
        s.reserveKm = f.reserveKm
        s.coolantColor = f.coolant.map { hex(TempScale.coolant.rgb($0)) } ?? 0
        s.atfColor = f.atf.map { hex(TempScale.atf.rgb($0)) } ?? 0
        // As on the main screen: voltage green / yellow / red, range blue / orange / red.
        s.voltColor = [AlertLevel.none: 0x34C759, .warn: 0xFFCC00, .alarm: 0xFF453A][f.level(.voltage)] ?? 0
        s.fuelColor = [AlertLevel.none: 0x5AA9FF, .warn: 0xFF9F0A, .alarm: 0xFF453A][f.level(.fuel)] ?? 0
        s.worst = f.worst?.item.rawValue
        s.live = f.live
        s.gear = f.gear
        s.locked = f.gear == nil ? nil : f.locked
        s.parkDone = f.parkDone ? true : nil
        return s
    }

    private static func hex(_ c: TempScale.RGB) -> UInt32 {
        func byte(_ v: Double) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
        return byte(c.r) << 16 | byte(c.g) << 8 | byte(c.b)
    }

    /// The alert opens the island (and lights the Lock Screen). Its title and body are what an Apple Watch
    /// shows. The sound is a silent file: the tone comes from the app itself (`AlertTone`).
    private static func alert(_ p: IslandAlerts.Pop, _ s: State) -> AlertConfiguration {
        let title: String
        switch p.item {
        case .coolant: title = "COOLANT \(s.coolant.map(String.init) ?? "—") °C"
        case .atf: title = "ATF \(s.atf.map(String.init) ?? "—") °C"
        case .voltage: title = String(format: "BATTERY %.1f V", s.volts ?? 0)
        case .fuel: title = "FUEL \(s.usableKm ?? 0)+\(s.reserveKm ?? 0) km"
        }
        return AlertConfiguration(title: LocalizedStringResource(String.LocalizationValue(title)),
                                  body: "OBD Meter", sound: .named("silence.wav"))
    }

    // MARK: simulator demos

    /// Pops come every 12 s instead of every minute (`-islandFast`).
    func demoFast() {
        alerts.tempEvery = 12
        alerts.voltEvery = 12
        alerts.fuelAlarmEvery = 12
    }
}

/// The alert tone, played by the app itself rather than as a notification sound: it sounds with the phone
/// on silent, comes out of the car's speakers when the phone is connected to them, and turns other audio
/// down while it plays (the way a navigation app speaks). Needs the `audio` background mode.
/// A warning is two beeps, an alarm four higher ones.
final class AlertTone: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    /// Starting and stopping the audio session can take a moment: kept off the main thread.
    private let q = DispatchQueue(label: "obdmeter.tone")
    private var player: AVAudioPlayer?
    private lazy var warn = Self.wav(beeps: 2, hz: 880, on: 0.16, off: 0.12)
    private lazy var alarm = Self.wav(beeps: 4, hz: 1320, on: 0.12, off: 0.08)

    func play(_ level: AlertLevel) {
        guard level != .none else { return }
        q.async { [self] in
            guard player == nil else { return }       // one still sounding
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playback, mode: .default, options: [.duckOthers])
                try session.setActive(true)
                let p = try AVAudioPlayer(data: level == .alarm ? alarm : warn, fileTypeHint: AVFileType.wav.rawValue)
                p.delegate = self
                player = p
                if !p.play() { release() }
            } catch {
                release()       // a phone call, or iOS does not let the app start audio right now
            }
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { q.async { self.release() } }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { q.async { self.release() } }

    /// On the tone's queue.
    private func release() {
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// 16-bit mono WAV: a silent lead-in (a car's Bluetooth audio takes a moment to wake up and would
    /// swallow the first beep), the beeps with soft edges, a short tail.
    static func wav(beeps: Int, hz: Double, on: Double, off: Double, lead: Double = 0.45, tail: Double = 0.25) -> Data {
        let rate = 44_100.0
        var samples: [Int16] = Array(repeating: 0, count: Int(lead * rate))
        let n = Int(on * rate), fade = Int(0.008 * rate)
        for b in 0..<beeps {
            for i in 0..<n {
                let edge = min(1, Double(min(i, n - 1 - i)) / Double(fade))
                samples.append(Int16(sin(2 * .pi * hz * Double(i) / rate) * edge * 0.7 * 32767))
            }
            if b < beeps - 1 { samples.append(contentsOf: Array(repeating: 0, count: Int(off * rate))) }
        }
        samples.append(contentsOf: Array(repeating: 0, count: Int(tail * rate)))
        var d = Data()
        func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); le(36 + bytes); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(1))
        le(UInt32(rate)); le(UInt32(rate) * 2); le(UInt16(2)); le(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); le(bytes)
        for s in samples { le(s) }
        return d
    }
}
