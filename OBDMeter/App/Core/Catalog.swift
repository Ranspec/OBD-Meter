import Foundation

/// A diagnostic address. Toyota ECUs answer on request ID + 8; body ECUs behind the 750 gateway
/// use ISO 15765 extended addressing (`ext`).
struct ECU: Hashable, Codable, Comparable {
    var tx: UInt16
    var rx: UInt16
    var ext: UInt8?

    init(_ tx: UInt16, ext: UInt8? = nil, rx: UInt16? = nil) {
        self.tx = tx
        self.ext = ext
        self.rx = rx ?? (tx &+ 8)
    }

    var key: String { ext.map { Hex.h3(tx) + "/" + Hex.h2($0) } ?? Hex.h3(tx) }
    var label: String { Catalog.label(self) }

    static func < (a: ECU, b: ECU) -> Bool {
        if a.tx != b.tx { return a.tx < b.tx }
        return (a.ext ?? 0) < (b.ext ?? 0)
    }

    static let engine = ECU(0x7E0)
    static let trans = ECU(0x7E1)
    static let abs = ECU(0x7B0)
    static let meter = ECU(0x7C0)
    static let aircon = ECU(0x7C4)
    static let airbag = ECU(0x780)
}

/// What the 2GR-FE reference cars in OBDb answer, and how often each kind of data is read.
enum Catalog {
    static let knownECUs: [ECU] = [.engine, .trans, .abs, .meter, .aircon, .airbag, ECU(0x7D0)]

    static let reference21: [UInt16: [UInt8]] = [
        0x7E0: [0x01, 0x03, 0x04, 0x05, 0x06, 0x21, 0x24, 0x25, 0x28, 0x37, 0x39, 0x3A, 0x3C, 0x41, 0x44, 0x45,
                0x51, 0x52, 0x54, 0x81, 0x82, 0xB2, 0xC1, 0xE1, 0xE3],
        0x7E1: [0x81, 0x82, 0x85, 0xA0],
        0x7B0: [0x03, 0x05, 0x06, 0x1D, 0x1F, 0x21, 0x3C, 0x3D, 0x42, 0x46, 0x47, 0x5A, 0x5F, 0xA1, 0xA6, 0xBC, 0xBE],
        0x7C0: [0x12, 0x13, 0x21, 0x23, 0x29, 0x41, 0x64, 0x68, 0xA1, 0xA7],
        0x7C4: [0x21, 0x22, 0x24, 0x26, 0x29, 0x3C, 0x3D, 0x41, 0x43, 0x44, 0x4B, 0x4C, 0x53],
        0x780: [0x04],
        0x7D0: [0x62],
    ]

    /// $22 data identifiers seen in the OBDb Toyota/Lexus definitions, tried during a scan on ECUs that exist.
    static let knownDIDs: [UInt16: [UInt16]] = [
        0x700: [0x0103, 0x1002, 0x1017, 0x1018, 0x1019, 0x102A, 0x1041, 0x1043, 0x1046, 0x1059, 0x105C, 0x105E, 0x1062,
                0x106A, 0x106C, 0x106F, 0x1071, 0x1074, 0x1075, 0x1078, 0x107B, 0x1084, 0x1087, 0x1088, 0x1089, 0x108A,
                0x108D, 0x108F, 0x109A, 0x10A2, 0x10A5, 0x10A7, 0x10AA, 0x10CD, 0x1105, 0x112B, 0x112C, 0x112F, 0x1131,
                0x113C, 0x113E, 0x1141, 0x118B, 0x119C, 0x11AF, 0x11B8, 0x11C4, 0x11C5, 0x11CD, 0x15E5, 0x15E7, 0x15E8,
                0x15EE, 0x15F0, 0x15F6, 0x15F7, 0x15F8, 0x15FA, 0x1620, 0x1621, 0x1622, 0x1627, 0x1628, 0x1638, 0x1F2F,
                0x1F3C, 0x1F3D, 0x1F3E, 0x1F3F, 0x1F46, 0x1F5C, 0x1F6D, 0x1F77, 0x1FF8, 0x2820, 0x2827, 0x2829, 0x282C,
                0x2843, 0x2847, 0x2848, 0xF19D],
        0x701: [0x0103, 0x1614, 0x1616, 0x1618, 0x161A, 0x1620, 0x1622, 0x1627, 0x1628, 0x162B, 0x1634],
        0x7B0: [0x1006],
        0x7B1: [0x0103, 0x1003, 0x1009, 0x100E, 0x100F, 0x1026],
        0x7B3: [0x1004],
        0x7C0: [0x1021, 0x1022],
        0x7D2: [0x0102, 0x0103, 0x1002, 0x1039, 0x1040, 0x1069, 0x106A, 0x106C, 0x106E, 0x1075, 0x107E, 0x10A1, 0x10A2,
                0x10A4, 0x10A5, 0x10A6, 0x10A7, 0x10A8, 0x10B0, 0x10B2, 0x1112, 0x111C, 0x111D, 0x111E, 0x111F, 0x15EE,
                0x15F7, 0x15F8, 0x1609, 0x1802, 0x1814, 0x1829, 0x182A, 0x1F05, 0x1F0D, 0x1F42, 0x1F46, 0x1F49, 0x1F4A,
                0x1F5B, 0x1F9A],
    ]
    static let knownExtDIDs: [UInt8: [UInt16]] = [0x2A: [0x1004, 0x1005, 0x2021]]
    static let engineOilDIDs: [UInt16] = [0x1F5C, 0x1310, 0x10E7, 0x107B, 0x1074]

    static func label(_ ecu: ECU) -> String {
        switch ecu.tx {
        case 0x7E0: return "Engine"
        case 0x7E1: return "Transmission"
        case 0x7E2: return "Hybrid system"
        case 0x7B0: return "ABS/VSC"
        case 0x7C0: return "Instrument cluster"
        case 0x7C4: return "Air conditioning"
        case 0x780: return "Airbag"
        case 0x750:
            if ecu.ext == 0x2A { return "Tyre pressure (750/2A)" }
            return "Gateway subsystem " + ecu.key
        default: return "ECU " + ecu.key
        }
    }

    // MARK: read intervals

    /// Mode 01 PIDs read every second (load, throttle, pedal) — three PIDs fit in one CAN frame.
    static let s1PIDs: [UInt8] = [0x04, 0x11, 0x49]
    /// Fuel burned: mass air flow + fuel system status, every 2 s, in one request (fits one CAN frame).
    static let fuelPIDs: [UInt8] = [0x10, 0x03]
    /// Mode 01 PIDs read every 10 s: status/MIL, coolant, intake and ambient temperature, fuel trims, and
    /// 01 31 (km since codes were cleared; distance for the long-term consumption if the odometer is missing).
    static let s10PIDs: [UInt8] = [0x01, 0x05, 0x0F, 0x46, 0x06, 0x07, 0x08, 0x09, 0x31]
    /// Daily plan: rpm, speed, fuel system status, mass air flow, load in one request, every second
    /// (with the injection block 21 3C right after it). Status and load tell deceleration fuel cut;
    /// the air flow is the fallback for the fuel burned and a second opinion in the recording.
    static let fuelFocusPIDs: [UInt8] = [0x0C, 0x0D, 0x03, 0x10, 0x04]
    /// Daily plan, every 30 s for the dashboard: status/MIL, coolant, intake and ambient temperature, and the
    /// voltage the engine computer measures (recorded next to the adapter's own reading, to see how far off
    /// the adapter is; on this car the request stays at two frames).
    static let fuelFocusDashPIDs: [UInt8] = [0x01, 0x05, 0x0F, 0x46, 0x42]
    /// Daily plan, every 2 s: short- and long-term fuel trim of both banks and the two air-fuel sensors (lambda
    /// and pump current). Tells a rich mixture from a lean one, above all in the first seconds after a start.
    static let mixturePIDs: [UInt8] = [0x06, 0x07, 0x08, 0x09, 0x34, 0x38]
    /// Daily plan, every 2 s, a request of its own (the mixture request is full at six PIDs): 01 2E, how far the
    /// engine computer opens the canister purge valve (%). With the trims it tells whether a rich mixture comes
    /// from vapour the engine computer lets in, or from vapour that gets in with the valve shut.
    static let purgePID: UInt8 = 0x2E
    /// Service 06 monitors with the misfire counters: A1 all cylinders, A2 … AD cylinders 1 … 12 (test 0B: the
    /// average of the last ten driving cycles, 0C: this driving cycle, back to 0 at the next engine start).
    static let misfireMIDs: ClosedRange<UInt8> = 0xA1...0xAD
    /// The monitor that counts the misfires of all cylinders together.
    static let misfireAllMID: UInt8 = 0xA1
    /// The test of a misfire monitor that holds the count of the drive that is running (with the engine switched
    /// off: of the last drive; it is reset when the engine is started).
    static let misfireDriveTID: UInt8 = 0x0C
    /// 01 1F: seconds since the engine was started (0 while it stands). When the engine was started tells whether
    /// misfire counts belong to the drive the app already has or to a new one.
    static let runTimePID: UInt8 = 0x1F
    /// Mode 01 PIDs that hardly change: read every 10 minutes. All other supported PIDs: every 30 s.
    static let m10PIDs: Set<UInt8> = [0x13, 0x1C, 0x1D, 0x21, 0x30, 0x41, 0x4D, 0x4E, 0x51, 0x5F]

    /// Read interval of a $21 block and whether it is adaptive (slows to 10 min while its bytes do not change).
    /// The dashboard blocks and the main engine blocks keep a fixed interval.
    static func tier21(_ ecu: ECU, _ lid: UInt8) -> (Tier, Bool) {
        guard ecu.ext == nil else { return (.s60, true) }
        switch (ecu.tx, lid) {
        case (0x7E0, 0x25): return (.s2, false)      // P/R/N/D, S, A/C, cruise
        case (0x7E0, 0x28): return (.s30, false)     // odometer (distance for the long-term consumption)
        case (0x7E0, 0x01), (0x7E0, 0x03), (0x7E0, 0x04): return (.s30, false)   // load, MAF, trims, A/F
        case (0x7E0, 0xC1): return (.m10, false)
        case (0x7E1, 0x82): return (.s10, false)     // ATF temperature
        case (0x7E1, 0x81): return (.s2, false)      // turbine speed: lock-up from the slip (read with the gear block)
        case (0x7B0, 0x47): return (.s30, false)     // lateral / fore-aft g (slope when standing), yaw, steering
        case (0x7C0, 0x64): return (.s60, false)     // outside temperature as the meter shows it (not fuel)
        case (0x7C0, 0x29): return (.s5, false)      // float reading (2 s overloads the full plan); used while standing
        case (0x780, _): return (.m10, false)
        default: return (.s60, true)
        }
    }
}
