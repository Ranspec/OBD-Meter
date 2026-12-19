import ActivityKit
import SwiftUI
import WidgetKit

@main
struct OBDMeterLiveBundle: WidgetBundle {
    var body: some Widget { OBDMeterLiveActivity() }
}

struct OBDMeterLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OBDMeterLiveAttributes.self) { context in
            FourUp(state: context.state, stale: context.isStale)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            let stale = context.isStale
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    FourUp(state: s, stale: stale)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
            } compactLeading: {
                HStack(spacing: 6) {
                    Figure(text: s.coolant.map { "\($0)°" }, color: s.coolantColor, stale: stale)
                    Figure(text: s.atf.map { "\($0)°" }, color: s.atfColor, stale: stale)
                }
                .padding(.leading, 2)
            } compactTrailing: {
                if s.dotDemo == true {
                    Dot(state: s, stale: stale)
                } else {
                    HStack(spacing: 5) {
                        // A gear that is no longer current is worse than none: not drawn once stale.
                        if let g = s.gear, !stale { GearMark(text: g, locked: s.locked == true, done: g == "P" && s.parkDone == true) }
                        Figure(text: s.volts.map { String(format: "%.1fV", $0) }, color: s.voltColor, stale: stale)
                    }
                    .padding(.trailing, 2)
                }
            } minimal: {
                Dot(state: s, stale: stale)
            }
        }
    }
}

enum Tint {
    static let dim = Color(red: 0.553, green: 0.576, blue: 0.612)
    static let green = Color(red: 0.204, green: 0.78, blue: 0.349)

    static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// One figure of the compact island.
private struct Figure: View {
    let text: String?
    let color: UInt32
    let stale: Bool

    /// Condensed, 20 pt: as wide as the standard width at 15 pt ("108° 86°" is 68 pt either way).
    static let font = Font.system(size: 20, weight: .semibold).width(.condensed)

    var body: some View {
        Text(text ?? "—")
            .font(Self.font)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(text == nil || stale ? Tint.dim : Tint.rgb(color))
    }
}

/// The gear of the compact island: one character, in a box while the torque converter is locked up.
/// The same size with and without the box, so that the voltage next to it does not move.
private struct GearMark: View {
    let text: String
    let locked: Bool
    /// P, and the stop has read enough for the fuel level: grey.
    var done = false

    var body: some View {
        Text(text)
            .font(Figure.font)
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(done ? Tint.dim : .white)
            .frame(minWidth: 17, minHeight: 24)
            .overlay {
                if locked {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white, lineWidth: 1.5)
                }
            }
    }
}

/// The minimal island.
private struct Dot: View {
    let state: OBDMeterLiveAttributes.ContentState
    let stale: Bool

    var body: some View {
        if stale || !state.live && state.worst == nil {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Tint.dim)
        } else if let w = state.worst {
            Image(systemName: Self.symbol(w))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Tint.rgb(Self.color(w, state)))
        } else {
            breathing
        }
    }

    /// All in order: a green dot that breathes, where the system animates symbols inside a Live Activity.
    @ViewBuilder private var breathing: some View {
        let dot = Image(systemName: "circle.fill")
            .font(.system(size: 12))
            .foregroundStyle(Tint.green)
        if #available(iOS 18.0, *) {
            dot.symbolEffect(.breathe, options: .repeat(.continuous))
        } else {
            dot.symbolEffect(.pulse, options: .repeating)
        }
    }

    static func symbol(_ item: String) -> String {
        switch item {
        case "coolant": return "thermometer.and.liquid.waves"
        case "atf": return "thermometer.transmission"
        case "voltage": return "minus.plus.batteryblock.fill"
        default: return "fuelpump.fill"
        }
    }

    static func color(_ item: String, _ s: OBDMeterLiveAttributes.ContentState) -> UInt32 {
        switch item {
        case "coolant": return s.coolantColor
        case "atf": return s.atfColor
        case "voltage": return s.voltColor
        default: return s.fuelColor
        }
    }
}

/// The four figures with their names: the expanded island and the Lock Screen.
private struct FourUp: View {
    let state: OBDMeterLiveAttributes.ContentState
    let stale: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            cell("BAT", state.volts.map { String(format: "%.1f", $0) }, unit: "V", color: state.voltColor)
            Spacer(minLength: 4)
            cell("CLT", state.coolant.map(String.init), unit: "°C", color: state.coolantColor)
            Spacer(minLength: 4)
            cell("ATF", state.atf.map(String.init), unit: "°C", color: state.atfColor)
            Spacer(minLength: 4)
            cell("RANGE", state.usableKm.map(String.init), plus: state.reserveKm.map { "+\($0)" }, unit: "km", color: state.fuelColor)
        }
    }

    private func cell(_ name: String, _ value: String?, plus: String? = nil, unit: String, color: UInt32) -> some View {
        let tint = value == nil || stale ? Tint.dim : Tint.rgb(color)
        return VStack(alignment: .leading, spacing: 1) {
            Text(name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Tint.dim)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value ?? "—")
                    .font(.system(size: 23, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                if let plus, value != nil {
                    Text(plus)
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                }
                Text(unit)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Tint.dim)
                    .padding(.leading, 2)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }
}
