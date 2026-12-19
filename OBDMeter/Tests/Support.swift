// Shared helpers and globals of the core tests (used by every group in Tests/*Tests.swift).
import Foundation

var failures = 0
var checks = 0
func check(_ cond: Bool, _ msg: @autoclosure () -> String) {
    checks += 1
    if !cond {
        failures += 1
        print("  FAIL: " + msg())
    }
}
func section(_ s: String) { print("\n== " + s) }

final class SimLink: VehicleLink {
    final class Clock { var t = 0.0 }
    let clock = Clock()
    let emu: ELMEmulator
    var busy = 0.0
    /// Every command's adapter time, with the moment it ended (busy per mode in the tests).
    var busyLog: [(t: Double, d: Double)] = []
    /// Adapter busy share over the whole seconds where `when` holds.
    func busyShare(_ when: (Double) -> Bool) -> Double {
        let secs = Set(busyLog.map { Int($0.t) }).filter { when(Double($0) + 0.5) }.count
        return busyLog.filter { when($0.t) }.reduce(0) { $0 + $1.d } / Double(max(1, secs))
    }
    /// Command times and per-command overhead as measured on the real car (EMULATOR_TIMING=1: the emulator's own).
    static let realTiming = ProcessInfo.processInfo.environment["EMULATOR_TIMING"] == nil
    static let realGap = 0.001
    var downWindows: [(Double, Double)] = []
    /// What the wall clock reads at the simulated car's time 0.
    static let wallStart = 1_796_000_000.0
    init() {
        let c = clock
        emu = ELMEmulator(clock: { c.t })
        // The app's wall clock runs with the simulated one (it tells drives apart by when the engine started).
        FuelEconomy.wallClock = { SimLink.wallStart + c.t }
    }
    var isConnected: Bool { !downWindows.contains { clock.t >= $0.0 && clock.t < $0.1 } }
    func now() -> Double { clock.t }
    func sleep(_ s: Double) async { clock.t += max(0, s) }
    var stuckAt: Double?
    func send(_ c: String, timeout: Double) async -> LinkReply {
        if let s = stuckAt, clock.t >= s {
            emu.stuck = true
            stuckAt = nil
        }
        guard isConnected else {
            clock.t += 0.05
            return LinkReply(status: .disconnected, text: "", duration: 0)
        }
        let (text, emuLat) = emu.handle(c)
        var lat = emuLat
        if text.isEmpty || lat > timeout {
            clock.t += timeout
            busy += timeout
            busyLog.append((clock.t, timeout))
            return LinkReply(status: .timeout, text: "", duration: timeout)
        }
        if SimLink.realTiming {
            if lat <= 0.03 {
                lat = 0.031
            } else if let r = emu.lastReply {
                lat = (r.matched ? 0.045 : 0.110) + 0.004 * Double(max(0, r.frames - 3))
            }
            clock.t += SimLink.realGap
        }
        clock.t += lat
        busy += lat
        busyLog.append((clock.t, lat))
        return LinkReply(status: .ok, text: String(text.dropLast()), duration: lat)
    }
    func monitor(seconds: Double) async -> LinkReply {
        let (text, lat) = emu.handle("ATMA")
        if text.isEmpty {   // silent, or few enough frames to keep up: the adapter listens until it is interrupted
            clock.t += seconds
            return LinkReply(status: .ok, text: (emu.streamed(seconds) + ["STOPPED"]).joined(separator: "\r"), duration: seconds)
        }
        clock.t += lat      // a busy bus: a few frames, BUFFER FULL, back at the prompt by itself
        return LinkReply(status: .ok, text: String(text.dropLast()), duration: lat)
    }
    var resets: [Double] = []
    func resetLink() {
        resets.append(clock.t)
        emu.stuck = false
        downWindows.append((clock.t, clock.t + 2))
    }
}

final class TestSink: RecordSink {
    let clock: SimLink.Clock
    var raws: [(t: Double, ecu: String, cmd: String, data: String)] = []
    var vals: [(t: Double, name: String, value: String)] = []
    var events: [String] = []
    var stats: [String] = []
    var infos: [String] = []
    init(_ c: SimLink.Clock) { clock = c }
    func raw(ecu: String, cmd: String, data: String, ms: Int) { raws.append((clock.t, ecu, cmd, data)) }
    func value(_ name: String, _ value: String) { vals.append((clock.t, name, value)) }
    func event(_ text: String) { events.append(text) }
    func stat(_ text: String) { stats.append(text) }
    func info(_ name: String, _ text: String) { infos.append(name + ": " + text) }

    func intervals(_ ecu: String, _ cmd: String, after: Double = 0) -> [Double] {
        let ts = raws.filter { $0.ecu == ecu && $0.cmd == cmd && $0.t >= after }.map(\.t)
        return zip(ts.dropFirst(), ts).map { $0 - $1 }
    }
}

func median(_ a: [Double]) -> Double? {
    guard !a.isEmpty else { return nil }
    let s = a.sorted()
    return s[s.count / 2]
}
func f1(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "—" }

/// Temporary directory shared by all groups (created and removed by the runner in main.swift).
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("obdmeter-tests-\(UUID().uuidString)", isDirectory: true)

/// Where the OBDb fixtures are (the runner script passes it in the environment, not as an argument).
enum FixturePath { static let value = ProcessInfo.processInfo.environment["OBDB_CASES"]! }

/// Per command: reads, achieved interval, adapter time share (BW_TABLE=1).
func bandwidthTable(_ sink: TestSink, from: Double, to: Double, title: String) {
    let rs = sink.raws.filter { $0.t >= from && $0.t < to }
    let dur = to - from
    var groups: [String: [Double]] = [:]
    for r in rs { groups["\(r.ecu) \(r.cmd)", default: []].append(r.t) }
    print("  —— \(title): \(rs.count) reads, \(String(format: "%.2f", Double(rs.count) / dur)) times/s, switched ECU \(zip(rs, rs.dropFirst()).filter { $0.ecu != $1.ecu }.count) times")
    for (k, ts) in groups.sorted(by: { $0.value.count > $1.value.count }).prefix(25) {
        let gaps = zip(ts.dropFirst(), ts).map { $0 - $1 }
        print(String(format: "    %-22@ %5d reads  median interval %6.1f s", k as NSString, ts.count, median(gaps) ?? 0))
    }
    let rest = groups.filter { $0.value.count < (groups.values.map(\.count).sorted(by: >).dropFirst(24).first ?? 0) }
    print("    other \(rest.count) requests, in all \(rest.values.map(\.count).reduce(0, +)) reads")
}
