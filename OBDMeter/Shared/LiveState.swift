import ActivityKit
import Foundation

/// The Live Activity behind the Dynamic Island: what the app hands to the widget extension (`Live/`).
/// The app works everything out (`IslandFace` in the core, the colours of the main screen); the extension
/// only draws.
struct OBDMeterLiveAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Whole °C; nil: no fresh reading ("—").
        var coolant: Int?
        var atf: Int?
        /// Volts at the OBD port, one decimal.
        var volts: Double?
        /// Range above the reserve and on the reserve, km (rounded to 10 as on the main screen).
        var usableKm: Int?
        var reserveKm: Int?
        /// 0xRRGGBB, the colours these values have on the main screen.
        var coolantColor: UInt32 = 0
        var atfColor: UInt32 = 0
        var voltColor: UInt32 = 0
        var fuelColor: UInt32 = 0
        /// The item furthest out of range — "coolant", "atf", "voltage" or "fuel" — nil when all is in order.
        var worst: String?
        /// The engine computers are being read. Otherwise the island is grey.
        var live = false
        /// One character: P, R, N, S, or the gear in D (1–6). nil: nothing is drawn (no fresh reading).
        /// Optional, like `locked`, so that an island started by an older build still decodes.
        var gear: String?
        /// The torque converter is locked up: the gear sits in a box.
        var locked: Bool?
        /// The stop in P has read enough for the fuel level: the P is drawn grey. Optional, so that an island
        /// started by an older build still decodes, and an older extension ignores it.
        var parkDone: Bool?
        /// Simulator demo only: the minimal dot is drawn where the voltage is. (The minimal form itself only
        /// appears when a second app has a Live Activity, which the simulator cannot be made to have.)
        var dotDemo: Bool?
    }
}
