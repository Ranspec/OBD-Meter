import CoreBluetooth
import Foundation

/// What the app needs from a transport besides the byte pipe.
protocol AdapterTransport: ByteTransport {
    var onStatus: ((Notice) -> Void)? { get set }
    /// A line for the recording: the link was lost, and why.
    var onEvent: ((String) -> Void)? { get set }
    func start()
    func forgetAndRescan()
}

extension EmulatorTransport: AdapterTransport {
    func forgetAndRescan() {}
}

/// BLE ELM327 adapters (VEEPEAK OBDCheck BLE and similar). Finds the adapter by name or by its
/// UART-style service, remembers it, reconnects automatically, and keeps working in the background
/// (UIBackgroundModes: bluetooth-central, with state restoration).
final class BLETransport: NSObject, AdapterTransport, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    var onReceive: ((Data) -> Void)?
    var onLinkChange: ((Bool) -> Void)?
    var onStatus: ((Notice) -> Void)?
    var onEvent: ((String) -> Void)?

    private let q = DispatchQueue(label: "obdmeter.ble")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withResponse
    private var scanning = false
    /// Counts the searches: the look at the candidates that belongs to an earlier one does nothing.
    private var searchRound = 0
    private var searchStart: Date?
    /// A connection that failed is written into the recording once, not at every retry (one every 2 s).
    private var failureLogged = false
    private var candidates: [(p: CBPeripheral, rssi: Int, name: String)] = []
    /// Names heard while searching, by peripheral (the one that ends up connected is saved with its name).
    private var pendingName: [UUID: String] = [:]
    private let lock = NSLock()
    private var _ready = false
    private static let savedKey = "OBDMeter.adapter"
    /// The saved adapter's name, as it advertised itself when it was saved.
    private static let savedNameKey = "OBDMeter.adapterName"

    /// Known (service, notify, write) layouts of BLE ELM327 adapters.
    private static let knownLayouts: [(CBUUID, CBUUID, CBUUID)] = [
        (CBUUID(string: "FFF0"), CBUUID(string: "FFF1"), CBUUID(string: "FFF2")),
        (CBUUID(string: "FFE0"), CBUUID(string: "FFE1"), CBUUID(string: "FFE1")),
        (CBUUID(string: "18F0"), CBUUID(string: "2AF0"), CBUUID(string: "2AF1")),
        (CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"),
         CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"), CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F")),
    ]
    private static let nameHints = ["VEEPEAK", "OBD", "ELM", "VLINK", "V-LINK", "VGATE", "KONNWEI", "LELINK", "CARISTA"]

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: q, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "OBDMeter.central",
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
    }

    var isLinkReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _ready
    }

    private func setReady(_ r: Bool) {
        lock.lock()
        let changed = _ready != r
        _ready = r
        lock.unlock()
        if changed { onLinkChange?(r) }
    }

    private func status(_ title: String) { onStatus?(Notice(title)) }
    /// Something the user has to do something about.
    private func problem(_ title: String, _ detail: String, action: Notice.Action? = nil) {
        onStatus?(Notice(title, detail: detail, level: .warning, action: action))
    }

    func start() {
        q.async { if self.central.state == .poweredOn { self.connectSavedOrScan() } }
    }

    func forgetAndRescan() {
        q.async {
            UserDefaults.standard.removeObject(forKey: Self.savedKey)
            UserDefaults.standard.removeObject(forKey: Self.savedNameKey)
            if self.isLinkReady { self.onEvent?("Bluetooth link ended: “Change adapter” chosen") }
            if let p = self.peripheral { self.central.cancelPeripheralConnection(p) }
            self.peripheral = nil
            self.linkDown()
            self.startScan()
        }
    }

    func reconnect() {
        q.async {
            guard let p = self.peripheral else { return }
            self.status("Reconnecting…")
            // didDisconnect then issues a new pending connect.
            self.central.cancelPeripheralConnection(p)
        }
    }

    func send(_ data: Data) {
        q.async {
            guard let p = self.peripheral, let w = self.writeChar else { return }
            let size = Swift.max(20, p.maximumWriteValueLength(for: self.writeType))
            var i = 0
            while i < data.count {
                let chunk = data.subdata(in: i..<Swift.min(i + size, data.count))
                p.writeValue(chunk, for: w, type: self.writeType)
                i += size
            }
        }
    }

    // MARK: central

    /// Nothing of a connection or a search is left: the next connection looks up its channel anew, the next search
    /// starts anew.
    private func linkDown() {
        writeChar = nil
        notifyChar = nil
        scanning = false
        setReady(false)
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state != .poweredOn {
            if isLinkReady { onEvent?("Bluetooth link lost: " + (c.state == .poweredOff ? "Bluetooth was switched off on the phone" : "the phone's Bluetooth is not available (state \(c.state.rawValue))")) }
            linkDown()
            candidates = []
            if c.state.rawValue < CBManagerState.poweredOff.rawValue { peripheral = nil }
        }
        switch c.state {
        case .poweredOn: connectSavedOrScan()
        case .poweredOff: problem("Bluetooth is off", "Turn Bluetooth on in Control Center or in Settings. The app then connects by itself.")
        case .unauthorized: problem("Bluetooth not allowed", "OBD Meter reaches the adapter over Bluetooth. Allow Bluetooth for this app in Settings.", action: .openSettings)
        case .unsupported: problem("Bluetooth LE not supported", "This device cannot connect to the adapter.")
        case .resetting: status("Bluetooth is restarting…")
        default: status("Waiting for Bluetooth…")
        }
    }

    func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let ps = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral], let p = ps.first {
            peripheral = p
            p.delegate = self
        }
    }

    private func connectSavedOrScan() {
        if let p = peripheral {
            if p.state == .connected {
                p.discoverServices(nil)
            } else {
                status("Connecting to \(p.name ?? "the adapter")…")
                central.connect(p, options: nil)
            }
            return
        }
        if let s = UserDefaults.standard.string(forKey: Self.savedKey), let id = UUID(uuidString: s),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            peripheral = p
            p.delegate = self
            searchStart = Date()
            status("Connecting to \(p.name ?? "the adapter")…")
            central.connect(p, options: nil)
            // If the saved adapter does not show up, also look for others.
            q.asyncAfter(deadline: .now() + 12) { [weak self] in
                guard let self = self, !self.isLinkReady else { return }
                self.startScan()
            }
            return
        }
        startScan()
    }

    private func startScan() {
        guard central.state == .poweredOn, !scanning else { return }
        scanning = true
        searchRound += 1
        let round = searchRound
        candidates = []
        if searchStart == nil { searchStart = Date() }
        status("Searching for the adapter…")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        q.asyncAfter(deadline: .now() + 3) { [weak self] in self?.pickCandidate(round) }
    }

    private func acceptable(_ c: (p: CBPeripheral, rssi: Int, name: String)) -> Bool {
        guard let saved = UserDefaults.standard.string(forKey: Self.savedKey) else { return true }
        if c.p.identifier.uuidString == saved { return true }
        // (Saved before this rule: no name on record. A VEEPEAK is what this car has.)
        let name = UserDefaults.standard.string(forKey: Self.savedNameKey) ?? "VEEPEAK"
        return c.name.uppercased().contains(name.uppercased())
    }

    private func pickCandidate(_ round: Int) {
        guard scanning, round == searchRound, !isLinkReady else { return }
        let sorted = candidates.filter(acceptable).sorted { a, b in
            let av = a.name.uppercased().contains("VEEPEAK"), bv = b.name.uppercased().contains("VEEPEAK")
            if av != bv { return av }
            return a.rssi > b.rssi
        }
        guard let best = sorted.first else {
            // An adapter that is connected to another app (e.g. Car Scanner) stops advertising.
            let waited = Date().timeIntervalSince(searchStart ?? Date())
            if waited < 20 {
                status("Searching for the adapter…")
            } else if !candidates.isEmpty {
                // Something OBD-like is in range, but not the saved adapter (nor one of its name).
                problem("Saved adapter not found", "The app keeps looking for it. Another OBD adapter is nearby; to use that one instead, change the adapter.",
                        action: .changeAdapter)
            } else {
                problem("Adapter not found", "Check that it is plugged in and the ignition is on. Close Car Scanner and other OBD apps: "
                        + "the adapter works with one app at a time. The app keeps looking.")
            }
            q.asyncAfter(deadline: .now() + 3) { [weak self] in self?.pickCandidate(round) }
            return
        }
        searchStart = nil
        central.stopScan()
        scanning = false
        if let old = peripheral, old.identifier != best.p.identifier { central.cancelPeripheralConnection(old) }
        peripheral = best.p
        best.p.delegate = self
        status("Connecting to \(best.name)…")
        central.connect(best.p, options: nil)
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        let services = (ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let upper = name.uppercased()
        let byName = Self.nameHints.contains { upper.contains($0) }
        let byService = services.contains { s in Self.knownLayouts.contains { $0.0 == s } }
        guard byName || byService else { return }
        if !candidates.contains(where: { $0.p.identifier == p.identifier }) {
            candidates.append((p, rssi.intValue, name.isEmpty ? "OBD adapter" : name))
        }
        if !name.isEmpty { pendingName[p.identifier] = name }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        if scanning {
            central.stopScan()
            scanning = false
        }
        failureLogged = false
        status("Checking \(p.name ?? "the adapter")…")
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        if !failureLogged {
            failureLogged = true
            onEvent?("Bluetooth connection to the adapter failed, trying again: " + LinkLoss.text(error))
        }
        guard c.state == .poweredOn else { return }      // connected again when Bluetooth is back on
        status("Connection failed, trying again…")
        q.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self = self, self.peripheral === p, self.central.state == .poweredOn else { return }
            self.central.connect(p, options: nil)
        }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard peripheral === p else { return }
        // (Not a second line after "switched off on the phone": the link is no longer marked as up then.)
        if isLinkReady { onEvent?("Bluetooth link lost: " + LinkLoss.text(error)) }
        writeChar = nil
        notifyChar = nil
        setReady(false)
        guard c.state == .poweredOn else { return }      // connected again when Bluetooth is back on
        status("Adapter disconnected, waiting…")
        c.connect(p, options: nil)   // pending connect: completes whenever the adapter is back
    }

    // MARK: peripheral

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = p.services, !services.isEmpty else {
            problem("Adapter not usable", "It offers no Bluetooth service.")
            return
        }
        for s in services { p.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard notifyChar == nil else { return }
        let services = p.services ?? []
        // Known layouts first.
        for (svc, n, w) in Self.knownLayouts {
            guard let s = services.first(where: { $0.uuid == svc }), let chars = s.characteristics,
                  let nc = chars.first(where: { $0.uuid == n }), let wc = chars.first(where: { $0.uuid == w }) else { continue }
            use(p, notify: nc, write: wc)
            return
        }
        // Wait until every service has its characteristics, then take any notify + write pair.
        guard services.allSatisfy({ $0.characteristics != nil }) else { return }
        for s in services {
            let chars = s.characteristics ?? []
            if let nc = chars.first(where: { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }),
               let wc = chars.first(where: { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }) {
                use(p, notify: nc, write: wc)
                return
            }
        }
        problem("Adapter not usable", "It offers no data channel this app can use.")
    }

    private func use(_ p: CBPeripheral, notify: CBCharacteristic, write: CBCharacteristic) {
        notifyChar = notify
        writeChar = write
        writeType = write.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        p.setNotifyValue(true, for: notify)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard c == notifyChar else { return }
        if c.isNotifying {
            UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedKey)
            if let name = pendingName[p.identifier] ?? p.name, !name.isEmpty {
                UserDefaults.standard.set(name, forKey: Self.savedNameKey)
            }
            searchStart = nil
            status("Connected to \(p.name ?? "the adapter")")
            setReady(true)
        } else {
            status("No data channel yet, trying again…")
            q.asyncAfter(deadline: .now() + 1) { p.setNotifyValue(true, for: c) }
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard c == notifyChar, let v = c.value, !v.isEmpty else { return }
        onReceive?(v)
    }
}
