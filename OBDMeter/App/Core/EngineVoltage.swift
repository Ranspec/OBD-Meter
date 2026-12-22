import Foundation

/// The adapter's own voltage reading (ATRV; nothing goes onto the car's bus for it): watched while the car is
/// silent and while the engine stands with the ignition on, and what it tells — the ignition being switched
/// on, the starter's dip, the level the battery stood at before a start.
extension VehicleEngine {
    func waitBeforeProbe(since: Double) async -> Bool {
        let quiet = link.now() - since >= 120
        if quiet {
            if !quietAnnounced {
                quietAnnounced = true
                quietProbes = 0
                event("No answer from the car for 2 minutes: no more timed requests, only the adapter voltage is watched; a step in it (ignition on, starter) or 13.3 V and above (engine running) resumes reading")
            }
            if quietProbes > 0 {
                quietProbes -= 1
                await link.sleep(1.5)
                return !stopped && link.isConnected
            }
        }
        let began = link.now()
        while !stopped && link.isConnected {
            // A scan was asked for: the car is asked once more right away, and the scan refused if it stays silent.
            if scanRequested || listenRequested { return true }
            guard await watchVoltage() else { return false }
            let now = link.now()
            guard let v = state.voltage, let at = state.voltageAt, now - at < 1 else {
                if !quiet {
                    await link.sleep(2)
                    return !stopped && link.isConnected
                }
                if now - lastQuietProbe >= 30 {
                    lastQuietProbe = now
                    return true
                }
                await link.sleep(2)
                continue
            }
            let step = watchStep()
            if step != 0 {
                watchRing.removeAll()
                if step < 0, await captureStart(waiting: true) { return true }
                if !link.isConnected || consecutiveTimeouts >= 3 { return false }
                if quiet {
                    quietProbes = 3
                    lastQuietProbe = link.now()
                }
                return true
            }
            if !quiet {
                if now - began >= 2 { return true }
            } else if v >= 13.3 && now - lastQuietProbe >= 10 {
                lastQuietProbe = now
                return true
            }
            await link.sleep(now - since < Self.watchFastFor ? Self.watchInterval : 2)
        }
        return false
    }

    /// The adapter's voltage while the engine is not running, read several times a second: the battery at rest
    /// before a start, the step when the ignition is switched on, the dip when the starter turns, the decay
    /// after switching off. Nothing is sent to the car. Shown at once; written to the recording when it differs
    /// from the last reading written, and every 2 s otherwise (a steady voltage would fill the file).
    /// Returns false when the link is gone or the adapter stopped answering.
    @discardableResult
    func watchVoltage() async -> Bool {
        lastStandingVoltage = link.now()
        let (r, p) = await exec("ATRV", ecu: nil)
        if r.status == .disconnected || consecutiveTimeouts >= 3 { return false }
        guard let v = Self.voltage(p) else { return true }
        let now = link.now()
        setVoltage(v)
        if watchLogged.map({ abs($0.v - v) >= 0.05 || now - $0.at >= 2 }) ?? true {
            watchLogged = (now, v)
            sink?.raw(ecu: "ELM", cmd: "ATRV", data: p.recordField, ms: Int((r.duration * 1000).rounded()))
            sink?.value("voltage", String(format: "%.1f", v))
        }
        publish()
        return true
    }

    /// Whether the voltage has moved 0.2 V or more against where it stood half a second to 3 s ago:
    /// −1 down, +1 up, 0 steady (or too few readings yet).
    private func watchStep() -> Int {
        guard let last = watchRing.last else { return 0 }
        let old = watchRing.filter { last.at - $0.at >= 0.5 }.map(\.v).sorted()
        guard !old.isEmpty else { return 0 }
        let ref = old[old.count / 2]
        if last.v <= ref - 0.19 { return -1 }
        if last.v >= ref + 0.19 { return 1 }
        return 0
    }

    func setVoltage(_ v: Double) {
        let now = link.now()
        if !engineRunning(now) {
            // A dip that did not end in a start within 15 s was something else (a load switched on).
            if let d = crankDipAt, now - d > 15 {
                crankDipAt = nil
                crankLowest = nil
                restVoltage = nil
            }
            if crankDipAt == nil {
                let level = standingLevel ?? prevStanding
                if let l = level, l - v >= 1.0 || (prevStanding ?? l) - v >= 1.0 {
                    crankDipAt = now
                    restVoltage = l
                }
            }
            if crankDipAt != nil { crankLowest = min(crankLowest ?? v, v) }
            prevStanding = v
            watchRing.append((now, v))
            while let f = watchRing.first, now - f.at > 3 { watchRing.removeFirst() }
            if crankDipAt == nil, watchRing.count >= 2, let a = watchRing.first, now - a.at >= 1 {
                let vs = watchRing.map(\.v).sorted()
                if vs[vs.count - 1] - vs[0] <= 0.2 { standingLevel = vs[vs.count / 2] }
            }
        }
        state.voltage = v
        state.voltageAt = now
        state.battery = batteryMonitor.update(volts: v, engineRunning: engineRunning(now))
        // The float readings of a stop are corrected with the voltage read closest to them (`FuelLevel`).
        economy.voltage(v, at: now)
        checkParkDone()
    }

    static func voltage(_ p: ELMParsed) -> Double? {
        for line in p.textLines {
            let num = line.uppercased().replacingOccurrences(of: "V", with: "").trimmingCharacters(in: .whitespaces)
            if let v = Double(num), v > 0, v < 40 { return v }
        }
        return nil
    }
}
