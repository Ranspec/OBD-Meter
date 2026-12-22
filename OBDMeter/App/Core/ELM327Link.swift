import Foundation

/// Byte pipe to the adapter (BLE on the phone, an emulator in the simulator and in tests).
protocol ByteTransport: AnyObject {
    var onReceive: ((Data) -> Void)? { get set }
    var onLinkChange: ((Bool) -> Void)? { get set }
    var isLinkReady: Bool { get }
    func send(_ data: Data)
    /// Disconnect and connect again.
    func reconnect()
}

/// Why the Bluetooth link to the adapter went down or did not come up, in words, for the recording. Takes the system's
/// error as it comes (domain and number), so the core needs no Bluetooth framework.
enum LinkLoss {
    /// No error: the app itself ended the connection (CoreBluetooth gives a cause in every other case).
    static func text(_ error: Error?) -> String {
        guard let e = error as NSError? else { return "ended by the app" }
        let code = "\(e.domain) \(e.code)"
        guard e.domain == "CBErrorDomain", let words = names[e.code] else { return code }
        return words + " (" + code + ")"
    }

    /// CoreBluetooth's CBError numbers that can come up here.
    private static let names: [Int: String] = [
        0: "unknown cause", 3: "not connected", 5: "cancelled",
        6: "the adapter fell silent: out of range or without power",
        7: "the adapter ended the connection",
        10: "the connection failed", 11: "too many Bluetooth connections", 12: "the phone does not know this adapter any more",
        14: "the adapter has dropped the pairing", 15: "encryption timed out",
    ]
}

/// ELM327 command/response over a byte transport: one command in flight, answer ends at the '>' prompt.
/// After a timeout the next command first re-synchronises (waits, discards, sends ATE0).
final class ELM327Link: VehicleLink, @unchecked Sendable {
    private let transport: ByteTransport
    private let q = DispatchQueue(label: "obdmeter.elm327")
    private var buffer = [UInt8]()
    private var pending: Pending?
    private var counter = 0
    private var _needsResync = false

    private struct Pending {
        let cont: CheckedContinuation<LinkReply, Never>
        let start: Double
        let timeout: DispatchWorkItem
        let id: Int
    }

    init(transport: ByteTransport) {
        self.transport = transport
        transport.onReceive = { [weak self] d in self?.q.async { self?.ingest(d) } }
        let previous = transport.onLinkChange
        transport.onLinkChange = { [weak self] up in
            previous?(up)
            self?.q.async {
                if !up { self?.fail(.disconnected) }
            }
        }
    }

    var isConnected: Bool { transport.isLinkReady }

    func now() -> Double { ProcessInfo.processInfo.systemUptime }

    func sleep(_ seconds: Double) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func send(_ command: String, timeout: Double) async -> LinkReply {
        if q.sync(execute: { _needsResync }) {
            q.sync { _needsResync = false }
            await sleep(0.3)
            _ = await rawSend("ATE0", timeout: 1.5)
        }
        return await rawSend(command, timeout: timeout)
    }

    func resetLink() {
        q.async { self.fail(.disconnected) }
        transport.reconnect()
    }

    func monitor(seconds: Double) async -> LinkReply {
        let stopper = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            // Cancelled: the adapter stopped by itself (BUFFER FULL) and is back at its prompt. A stray character
            // now would be glued to the front of the next command.
            guard !Task.isCancelled else { return }
            self?.q.async { self?.transport.send(Data("X".utf8)) }
        }
        let r = await rawSend("ATMA", timeout: seconds + 3)
        stopper.cancel()
        q.sync { _needsResync = true }
        return r
    }

    private func rawSend(_ command: String, timeout: Double) async -> LinkReply {
        await withCheckedContinuation { (cont: CheckedContinuation<LinkReply, Never>) in
            q.async {
                guard self.transport.isLinkReady else {
                    cont.resume(returning: LinkReply(status: .disconnected, text: "", duration: 0))
                    return
                }
                if let p = self.pending {
                    self.pending = nil
                    p.timeout.cancel()
                    p.cont.resume(returning: LinkReply(status: .timeout, text: "", duration: self.now() - p.start))
                }
                self.buffer.removeAll()
                self.counter += 1
                let id = self.counter
                let item = DispatchWorkItem { self.timedOut(id) }
                self.pending = Pending(cont: cont, start: self.now(), timeout: item, id: id)
                self.q.asyncAfter(deadline: .now() + timeout, execute: item)
                self.transport.send(Data((command + "\r").utf8))
            }
        }
    }

    private func ingest(_ d: Data) {
        for b in d where b != 0 { buffer.append(b) }
        guard let idx = buffer.firstIndex(of: 0x3E) else { return }   // '>'
        let text = String(decoding: buffer[..<idx], as: UTF8.self)
        buffer.removeSubrange(...idx)
        guard let p = pending else { return }   // late prompt from a timed-out command
        pending = nil
        p.timeout.cancel()
        p.cont.resume(returning: LinkReply(status: .ok, text: text, duration: now() - p.start))
    }

    private func timedOut(_ id: Int) {
        guard let p = pending, p.id == id else { return }
        pending = nil
        _needsResync = true
        p.cont.resume(returning: LinkReply(status: .timeout, text: String(decoding: buffer, as: UTF8.self), duration: now() - p.start))
    }

    private func fail(_ status: LinkReply.Status) {
        if let p = pending {
            pending = nil
            p.timeout.cancel()
            p.cont.resume(returning: LinkReply(status: status, text: "", duration: now() - p.start))
        }
        buffer.removeAll()
    }
}
