import SwiftUI

/// Main screen (portrait only). Everything on it is a short name or an abbreviation.
struct DashboardView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    /// The open sheet or dialog. Kept in the view, not in AppModel: SwiftUI writes a presentation binding back while
    /// it updates the view (on dismiss), and a @Published property written then logs
    /// "Publishing changes from within view updates is not allowed".
    @State private var dialog: Dialog?

    enum Dialog { case files, scan, listen, stop, about }

    /// Launch argument "-previewFuel 9" (simulator): the fuel row shows that many litres instead of the estimate,
    /// to look at the low-fuel colours and the blinking.
    private static let previewFuel: Double? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-previewFuel"), i + 1 < a.count else { return nil }
        return Double(a[i + 1])
    }()

    private func shown(_ d: Dialog) -> Binding<Bool> {
        Binding(get: { dialog == d }, set: { if !$0 && dialog == d { dialog = nil } })
    }

    var body: some View {
        VStack(spacing: 8) {
            StatusLine()
            Banners()
            if let scan = model.dash.scan, !scan.finished { ScanBar(scan: scan) }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let d = model.dash
                let up = ProcessInfo.processInfo.systemUptime
                VStack(spacing: 8) {
                    GearCard(dash: d, uptime: up)
                    TempRow(name: "CLT", reading: d.coolant, scale: .coolant, uptime: up)
                    TempRow(name: "ATF", reading: d.atf, scale: .atf, uptime: up)
                    FuelRow(reading: Self.previewFuel.map { Reading(value: $0, at: up) } ?? d.fuel,
                            rangeL100: d.rangeL100, trip: d.tripL100, uptime: up)
                }
            }
            ControlBar(open: { dialog = $0 })
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(Palette.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: shown(.files)) { FilesView().environmentObject(model) }
        .confirmationDialog("Scan vehicle", isPresented: shown(.scan), titleVisibility: .visible) {
            Button("Start scan") { model.requestScan() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Asks every ECU for each data block it can return, to find out what this car actually has; recordings then follow the scan result. Only read requests are sent. Takes about 10 minutes; best done parked in P with the engine running. The dashboard pauses during the scan.")
        }
        .confirmationDialog("Listen to bus", isPresented: shown(.listen), titleVisibility: .visible) {
            Button("Start listening") { model.requestListen() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Receive only: checks whether any of the car's own broadcast traffic reaches the diagnostic plug. Listens without a filter for 10 s, then to each ID heard, on its own, for half a second. Takes 10 s when the plug is silent, otherwise about 1 minute. Best done parked in P with the engine running. The dashboard pauses meanwhile. The result is saved as aurion-listen-….csv.")
        }
        .confirmationDialog("Stop recording?", isPresented: shown(.stop), titleVisibility: .visible) {
            Button("Stop recording", role: .destructive) { model.stopRecording() }
            Button("Keep recording", role: .cancel) {}
        }
        .alert("About OBD Meter", isPresented: shown(.about)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(aboutText)
        }
        .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(phase) }
        .task {
            if ProcessInfo.processInfo.arguments.contains("-showFiles") {
                try? await Task.sleep(for: .seconds(4))
                dialog = .files
            }
        }
    }

    private var aboutText: String {
        let d = model.dash
        var lines = ["Version \(AppVersion.text)"]
        if let days = model.signingDaysLeft { lines.append(days < 1 ? "Signing expires today" : "Signing expires in \(days) day(s)") }
        lines.append(d.economy.map { String(format: "Long-term %.1f L/100km (measured by the App over the last %.0f km)", $0, d.economyKm) }
                     ?? String(format: "Long-term: %.0f L/100km for now; the App uses its own figure after %.0f km (so far %.0f km)",
                               FuelEconomy.defaultL100, FuelEconomy.minKm, d.economyKm))
        lines.append(d.lastFill.map { "Last refuel \(Self.day($0.at)) (\($0.full ? "float reading (C4) at its top stop, taken as full" : String(format: "to %.0f L", $0.to)))" }
                     ?? "No refuel detected yet")
        lines.append(d.misfires.about(day: Self.day))
        return lines.joined(separator: "\n")
    }

    static func day(_ t: Double) -> String { format(t, "d MMM HH:mm") }
    private static func format(_ t: Double, _ f: String) -> String {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX")     // English month names whatever the phone's language
        d.dateFormat = f
        return d.string(from: Date(timeIntervalSince1970: t))
    }
}

enum Palette {
    static let background = Color(red: 0.02, green: 0.024, blue: 0.031)
    static let card = Color(red: 0.067, green: 0.075, blue: 0.09)
    static let cardLine = Color(red: 0.114, green: 0.125, blue: 0.149)
    static let text = Color(red: 0.925, green: 0.933, blue: 0.945)
    static let dim = Color(red: 0.553, green: 0.576, blue: 0.612)
    static let empty = Color(red: 0.137, green: 0.149, blue: 0.173)
    static let control = Color(red: 0.114, green: 0.125, blue: 0.149)
    static let green = Color(red: 0.204, green: 0.78, blue: 0.349)
    static let yellow = Color(red: 1.0, green: 0.8, blue: 0.0)
    static let orange = Color(red: 1.0, green: 0.624, blue: 0.039)
    static let red = Color(red: 1.0, green: 0.271, blue: 0.227)
    static let blue = Color(red: 0.353, green: 0.663, blue: 1.0)
    static let rec = Color(red: 0.788, green: 0.188, blue: 0.173)

    /// P blue, R orange, N white, D green, S red.
    static func selector(_ s: String?) -> Color {
        switch s {
        case "P": return blue
        case "R": return orange
        case "D": return green
        case "S": return red
        default: return text
        }
    }

    static func battery(_ b: BatteryLevel?) -> Color {
        switch b {
        case .ok?: return green
        case .warn?: return yellow
        case .low?: return red
        case nil: return dim
        }
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .background(RoundedRectangle(cornerRadius: 18).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Palette.cardLine, lineWidth: 1))
    }
}

/// A value outside its normal range blinks a few times at once and then every 5 minutes (`warn`) or every
/// minute (`alarm`): three short dips in brightness, see `Dash.blinkDimmed`.
private struct Blink: ViewModifier {
    let level: AlertLevel
    /// When the value got to this level (or the screen appeared with it).
    @State private var since = Date()

    func body(content: Content) -> some View {
        Group {
            if let period = level.blinkPeriod {
                TimelineView(.periodic(from: since, by: Dash.blinkHalf)) { ctx in
                    content.opacity(Dash.blinkDimmed(elapsed: ctx.date.timeIntervalSince(since), period: period) ? 0.15 : 1)
                }
            } else {
                content
            }
        }
        .onChange(of: level) { _, _ in since = Date() }
    }
}

private extension View {
    func blink(_ level: AlertLevel) -> some View { modifier(Blink(level: level)) }
}

// MARK: - status

private struct StatusLine: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let d = model.dash
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(color(d.phase)).frame(width: 8, height: 8)
            Text(text(d)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if d.phase == .live { Text(String(format: "%.1f Hz", d.rtHz)) }
        }
        .font(.system(size: 13, weight: .medium))
        .tracking(0.5)
        .foregroundStyle(Palette.dim)
        .monospacedDigit()
    }

    private func text(_ d: DashState) -> String {
        switch d.phase {
        case .waitingLink: return model.linkStatus
        case .initializing: return "INIT ADAPTER…"
        case .live: return "OBD"
        case .noVehicle: return "NO RESPONSE · IGNITION OFF?"
        case .scanning: return "SCANNING"
        }
    }

    private func color(_ p: EnginePhase) -> Color {
        switch p {
        case .live: return Palette.green
        case .noVehicle: return Palette.orange
        case .scanning: return Palette.blue
        default: return Palette.dim
        }
    }
}

private struct Banners: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            if model.dash.mil == true {
                banner("MIL ON · \(model.dash.dtcCount ?? 0) DTC", .red)
            }
            if let days = model.signingDaysLeft, days <= 2 {
                // Not "from Xcode": pressing Run there keeps the old expiry date, the script renews it.
                banner(days < 1 ? "SIGNING EXPIRES TODAY · RUN phone-sync.sh --install ON THE MAC · DON'T DELETE THE APP"
                                : "SIGNING: \(days) DAY\(days == 1 ? "" : "S") LEFT · RUN phone-sync.sh --install ON THE MAC", .orange)
            }
            if model.lowSpace { banner("STORAGE < 300 MB", .orange) }
            if let b = model.banner {
                Button { model.banner = nil } label: {
                    HStack {
                        Text(b).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                    }
                }
                .buttonStyle(.plain)
                .modifier(BannerStyle(color: .blue))
            }
        }
    }

    private func banner(_ text: String, _ color: Color) -> some View {
        Text(text).frame(maxWidth: .infinity, alignment: .leading).modifier(BannerStyle(color: color))
    }
}

private struct BannerStyle: ViewModifier {
    let color: Color
    func body(content: Content) -> some View {
        content
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.75)))
    }
}

private struct ScanBar: View {
    @EnvironmentObject var model: AppModel
    let scan: ScanProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(scan.stage).lineLimit(1)
                Spacer()
                Text("\(Int(scan.fraction * 100))%").monospacedDigit()
                Button("CANCEL") { model.cancelScan() }.padding(.leading, 6)
            }
            .font(.system(size: 14, weight: .medium))
            ProgressView(value: scan.fraction).tint(Palette.blue)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.card))
    }
}

// MARK: - gear

/// The selector letter and the gear number in two cells of the same size, so they always line up and
/// the letter never moves. Lock-up frames the number. Battery voltage sits in the top-right corner.
private struct GearCard: View {
    let dash: DashState
    let uptime: Double

    var body: some View {
        let stale = dash.gearAt.map { uptime - $0 > Dash.staleAfter } ?? true
        let forward = dash.selector == nil || dash.selector == "D" || dash.selector == "S"
        let number = forward ? dash.gearNumber.map(String.init) : nil
        let letter = dash.selector ?? (number == nil ? "—" : "")
        let framed = number != nil && dash.lockup == true && !dash.gearDerived
        Card {
            GeometryReader { g in
                let cellH = min(g.size.height - 52, 172)
                let cellW = min(cellH * 0.8, (g.size.width - 40) / 2)
                let font = cellH * 0.86
                ZStack {
                    HStack(spacing: 10) {
                        // P turns grey once the stop has read enough for the fuel level.
                        cell(letter, font: font, color: dash.selector == "P" && dash.parkDone ? Palette.dim : Palette.selector(dash.selector),
                             framed: false)
                            .frame(width: cellW, height: cellH)
                        cell(number ?? "", font: font, color: Palette.text, framed: framed)
                            .frame(width: cellW, height: cellH)
                    }
                    .opacity(stale ? 0.4 : 1)
                    .padding(.top, 30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    VStack {
                        HStack(alignment: .firstTextBaseline) {
                            if dash.gearDerived {
                                Text("EST").font(.system(size: 14, weight: .semibold)).tracking(1).foregroundStyle(Palette.dim)
                            }
                            Spacer()
                            voltage
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func cell(_ s: String, font: CGFloat, color: Color, framed: Bool) -> some View {
        Text(s)
            .font(.system(size: font, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(framed ? Palette.text : .clear, lineWidth: 4))
    }

    @ViewBuilder private var voltage: some View {
        if let v = dash.voltage {
            let old = dash.voltageAt.map { uptime - $0 > Dash.staleAfter } ?? true
            Text(String(format: "%.1f V", v))
                .font(.system(size: 22, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(old ? Palette.dim : Palette.battery(dash.battery))
                .blink(old ? .none : dash.battery?.alert ?? .none)
        } else {
            Text("— V").font(.system(size: 22, weight: .semibold)).foregroundStyle(Palette.dim)
        }
    }
}

// MARK: - temperatures

private struct TempRow: View {
    let name: String
    let reading: Reading?
    let scale: TempScale
    let uptime: Double

    var body: some View {
        let stale = reading.map { uptime - $0.at > Dash.staleAfter } ?? true
        Card {
            VStack(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(name).font(.system(size: 22, weight: .semibold)).tracking(1.5).foregroundStyle(Palette.text)
                    Spacer(minLength: 4)
                    if let r = reading {
                        Text(String(format: "%.0f", r.value))
                            .font(.system(size: 40, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(scale.color(r.value))
                            .animation(.easeInOut(duration: 0.8), value: r.value)
                            .blink(stale ? .none : scale.alert(r.value))
                    } else {
                        Text("—").font(.system(size: 34, weight: .semibold)).foregroundStyle(Palette.dim)
                    }
                    Text("°C").font(.system(size: 18, weight: .medium)).foregroundStyle(Palette.dim)
                }
                TempBar(scale: scale, value: reading?.value)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
        .opacity(stale && reading != nil ? 0.4 : 1)
    }
}

/// Temperature colours: cold blue → normal green → hot red, interpolated continuously between the stops.
/// From the orange stop up the number also blinks (`warn`), from the red stop more often (`alarm`).
struct TempScale {
    typealias RGB = (r: Double, g: Double, b: Double)
    let stops: [(t: Double, c: RGB)]
    let warn: Double
    let alarm: Double

    func alert(_ v: Double) -> AlertLevel { Dash.tempAlert(v, warn: warn, alarm: alarm) }

    static let blue: RGB = (0.32, 0.58, 1.00)
    static let teal: RGB = (0.20, 0.80, 0.86)
    static let green: RGB = (0.28, 0.86, 0.42)
    static let orange: RGB = (1.00, 0.62, 0.12)
    static let red: RGB = (1.00, 0.27, 0.23)

    /// Coolant: warmed up 82–100 °C (thermostat ~82 °C, fan ~95 °C).
    static let coolant = TempScale(stops: [(40, blue), (70, teal), (82, green), (100, green), (Dash.coolantWarn, orange), (Dash.coolantAlarm, red)],
                                   warn: Dash.coolantWarn, alarm: Dash.coolantAlarm)
    /// ATF: normal 65–95 °C; above ~105 °C the fluid ages quickly.
    static let atf = TempScale(stops: [(20, blue), (50, teal), (65, green), (95, green), (Dash.atfWarn, orange), (Dash.atfAlarm, red)],
                               warn: Dash.atfWarn, alarm: Dash.atfAlarm)

    func rgb(_ v: Double) -> RGB {
        guard let first = stops.first, let last = stops.last else { return (1, 1, 1) }
        if v <= first.t { return first.c }
        if v >= last.t { return last.c }
        for i in 1..<stops.count where v <= stops[i].t {
            let a = stops[i - 1], b = stops[i]
            let f = (v - a.t) / (b.t - a.t)
            return (a.c.r + (b.c.r - a.c.r) * f, a.c.g + (b.c.g - a.c.g) * f, a.c.b + (b.c.b - a.c.b) * f)
        }
        return last.c
    }

    func color(_ v: Double) -> Color {
        let c = rgb(v)
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    func position(_ v: Double) -> Double {
        guard let first = stops.first, let last = stops.last, last.t > first.t else { return 0 }
        return min(1, max(0, (v - first.t) / (last.t - first.t)))
    }

    var gradient: Gradient {
        Gradient(stops: stops.map { Gradient.Stop(color: Color(red: $0.c.r, green: $0.c.g, blue: $0.c.b), location: position($0.t)) })
    }
}

/// Gradient track with a white dot where the current temperature sits.
private struct TempBar: View {
    let scale: TempScale
    let value: Double?

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(gradient: scale.gradient, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 8)
                    .opacity(value == nil ? 0.35 : 1)
                if let v = value {
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().stroke(Palette.background, lineWidth: 3))
                        .frame(width: 18, height: 18)
                        .offset(x: CGFloat(scale.position(v)) * max(0, g.size.width - 18))
                        .animation(.easeInOut(duration: 0.8), value: v)
                }
            }
            .frame(height: 18)
        }
        .frame(height: 18)
    }
}

// MARK: - fuel

/// The level is the estimate of `FuelLevel` (70 L after a fill, minus the fuel burned, corrected by the float
/// / sender 7C0 21 C4 while standing in P), in whole litres, shown in two parts: what is above the reserve and the reserve ("57 L +8 L").
/// The bar below is 14 blocks of 5 L of the whole level. The range is in the same two parts ("480+70 km"), at
/// the long-term consumption while the tank is above a third and the last 25 km's below a quarter.
/// From the low-fuel lamp's level down everything is orange, with only the reserve left red, and it blinks.
/// Refuels are found from the data.
private struct FuelRow: View {
    let reading: Reading?
    let rangeL100: Double
    let trip: Double?
    let uptime: Double

    var body: some View {
        let stale = reading.map { uptime - $0.at > Dash.staleAfter } ?? true
        let litres = reading?.value
        let alert = litres.map(Dash.fuelAlert) ?? .none
        let tint = alert == .alarm ? Palette.red : alert == .warn ? Palette.orange : Palette.text
        let parts = litres.map(Dash.fuelParts)
        Card {
            VStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("FUEL").font(.system(size: 22, weight: .semibold)).tracking(1.5).foregroundStyle(Palette.text)
                    Spacer(minLength: 4)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(parts.map { String(format: "%.0f", $0.usable) } ?? "—")
                            .font(.system(size: litres == nil ? 34 : 40, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(litres == nil ? Palette.dim : tint)
                        Text("L").font(.system(size: 18, weight: .medium)).foregroundStyle(Palette.dim)
                        if let p = parts {
                            Text(String(format: "+%.0f", p.reserve))
                                .font(.system(size: 24, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(alert == .none ? Palette.dim : tint)
                                .padding(.leading, 4)
                            Text("L").font(.system(size: 18, weight: .medium)).foregroundStyle(Palette.dim)
                        }
                    }
                    .blink(stale ? .none : alert)
                }
                HStack(spacing: 4) {
                    ForEach(0..<Dash.fuelBlockCount, id: \.self) { i in
                        let f = litres.map { Dash.fuelBlockFill(litres: $0, index: i) } ?? 0
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3).fill(Palette.empty)
                                RoundedRectangle(cornerRadius: 3).fill(tint)
                                    .frame(width: g.size.width * f)
                            }
                        }
                        .frame(height: 12)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                }
                .blink(stale ? .none : alert)
                // Narrow screens drop the "L/100" unit rather than wrap.
                ViewThatFits(in: .horizontal) {
                    bottomLine(litres: litres, unit: true)
                    bottomLine(litres: litres, unit: false)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .opacity(stale && litres != nil ? 0.4 : 1)
    }

    private func bottomLine(litres: Double?, unit: Bool) -> some View {
        let figure = Font.system(size: 24, weight: .semibold)
        let small = Font.system(size: 11, weight: .medium)
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(trip.map { String(format: "%.1f", $0) } ?? "—")
                .font(figure).monospacedDigit().foregroundStyle(trip == nil ? Palette.dim : Palette.text)
            Text(String(format: "[ %.1f ]", rangeL100))
                .font(figure).monospacedDigit().foregroundStyle(Palette.blue).padding(.leading, 6)
            if unit { Text("L/100").font(small).foregroundStyle(Palette.dim) }
            Spacer(minLength: 6)
            if let r = litres.map({ Dash.rangeParts(litres: $0, l100: rangeL100) }) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text("\(r.usable)").foregroundStyle(Palette.blue)
                    Text("+\(r.reserve)").foregroundStyle(Palette.blue.opacity(0.65))
                }
                .font(figure)
                .monospacedDigit()
            } else {
                Text("—").font(figure).foregroundStyle(Palette.dim)
            }
            Text("km").font(small).foregroundStyle(Palette.dim)
        }
        .lineLimit(1)
    }
}

// MARK: - controls

private struct ControlBar: View {
    @EnvironmentObject var model: AppModel
    let open: (DashboardView.Dialog) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button { if model.recording { open(.stop) } else { model.startNewRecording() } } label: {
                HStack(spacing: 10) {
                    Circle().fill(Color.white).frame(width: 12, height: 12)
                    if model.recording, model.recordWaiting {
                        Text("REC · WAITING")
                    } else if model.recording, let start = model.recordStart {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text("REC " + elapsed(from: start, to: ctx.date)).monospacedDigit()
                        }
                    } else {
                        Text("REC")
                    }
                }
                .font(.system(size: 18, weight: .semibold))
                .tracking(1)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(RoundedRectangle(cornerRadius: 16).fill(
                    model.recording ? Palette.rec.opacity(model.recordWaiting ? 0.45 : 1) : Palette.control))
            }
            Button { open(.files) } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Palette.control))
            }
            .accessibilityLabel("Share")
            Menu {
                Button { open(.scan) } label: { Label("Scan vehicle…", systemImage: "magnifyingglass") }
                Button { open(.listen) } label: { Label("Listen to bus…", systemImage: "waveform") }
                Button { model.reconnectAdapter() } label: { Label("Reconnect adapter", systemImage: "antenna.radiowaves.left.and.right") }
                Button { open(.about) } label: { Label("About", systemImage: "info.circle") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Palette.control))
            }
            .accessibilityLabel("More")
        }
    }

    private func elapsed(from: Date, to: Date) -> String {
        let s = max(0, Int(to.timeIntervalSince(from)))
        return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }
}
