import Combine
import SwiftUI

/// Main screen (portrait only). The cards carry short names and abbreviations; messages are a few words in the top
/// line with the rest behind a tap.
/// This view does not observe the model (it only calls it): everything that changes with the readings is in the
/// views below it, so the toolbar is not built anew several times a second under an open menu.
struct DashboardView: View {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    /// The open sheet or dialog. Kept in the view, not in AppModel: SwiftUI writes a presentation binding back while
    /// it updates the view (on dismiss), and a @Published property written then logs
    /// "Publishing changes from within view updates is not allowed".
    @State private var dialog: Dialog?

    enum Dialog { case files, scan, listen, stop, about, notices, changeAdapter }

    private func shown(_ d: Dialog) -> Binding<Bool> {
        Binding(get: { dialog == d }, set: { if !$0 && dialog == d { dialog = nil } })
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                TopLine(dialog: $dialog)
                Readings()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("OBD Meter")
            .toolbar(.hidden, for: .navigationBar)
            .toolbar { bottomBar }
        }
        .environmentObject(model)
        .sheet(isPresented: shown(.files)) { FilesView().environmentObject(model) }
        .sheet(isPresented: shown(.about)) { AboutView().environmentObject(model) }
        .sheet(isPresented: shown(.notices), onDismiss: { model.clearMessage() }) { NoticesView().environmentObject(model) }
        .confirmationDialog("Scan vehicle?", isPresented: shown(.scan), titleVisibility: .visible) {
            Button("Start scan") { model.requestScan() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Finds every data block this car can return. Takes about 10 minutes; best in P with the engine running. The dashboard is paused meanwhile.")
        }
        .confirmationDialog("Listen to bus?", isPresented: shown(.listen), titleVisibility: .visible) {
            Button("Start listening") { model.requestListen() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Checks whether the car's own traffic reaches the diagnostic plug. Takes up to about 1 minute; best in P with the engine running. The dashboard is paused meanwhile.")
        }
        .confirmationDialog("Stop recording?", isPresented: shown(.stop), titleVisibility: .visible) {
            Button("Stop recording", role: .destructive) { model.stopRecording() }
            Button("Keep recording", role: .cancel) {}
        }
        .changeAdapterDialog(isPresented: shown(.changeAdapter)) { model.changeAdapter() }
        .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(phase) }
        .task {
            if ProcessInfo.processInfo.arguments.contains("-showFiles") {
                try? await Task.sleep(for: .seconds(4))
                dialog = .files
            }
        }
    }

    @ToolbarContentBuilder private var bottomBar: some ToolbarContent {
        ToolbarItem(placement: .bottomBar) { RecordButton(model: model, dialog: $dialog) }
        if #available(iOS 26, *) {
            ToolbarSpacer(.flexible, placement: .bottomBar)
        } else {
            ToolbarItem(placement: .bottomBar) { Spacer() }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button("Recordings", systemImage: "folder") { dialog = .files }
            MoreMenu(dialog: $dialog)
        }
    }
}

extension View {
    /// Forgetting the saved adapter is asked about first: it ends the connection at once.
    func changeAdapterDialog(isPresented: Binding<Bool>, change: @escaping () -> Void) -> some View {
        confirmationDialog("Change adapter?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Forget and search", role: .destructive, action: change)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The app disconnects from the saved adapter, forgets it and connects to one nearby.")
        }
    }
}

/// The four cards. Looked at every second, so that a reading that is no longer updated dims.
private struct Readings: View {
    @EnvironmentObject var model: AppModel

    /// Launch argument "-previewFuel 9" (simulator): the fuel row shows that many litres instead of the estimate,
    /// to look at the low-fuel colours and the blinking.
    private static let previewFuel: Double? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-previewFuel"), i + 1 < a.count else { return nil }
        return Double(a[i + 1])
    }()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let d = model.dash
            let up = ProcessInfo.processInfo.systemUptime
            VStack(spacing: 8) {
                GearCard(dash: d, uptime: up)
                TempRow(name: "CLT", spoken: "Coolant temperature", reading: d.coolant, scale: .coolant, uptime: up)
                TempRow(name: "ATF", spoken: "Transmission fluid temperature", reading: d.atf, scale: .atf, uptime: up)
                FuelRow(reading: Self.previewFuel.map { Reading(value: $0, at: up) } ?? d.fuel,
                        rangeL100: d.rangeL100, trip: d.tripL100, uptime: up)
            }
        }
    }
}

enum Palette {
    static let background = Color(red: 0.02, green: 0.024, blue: 0.031)
    static let card = Color(red: 0.067, green: 0.075, blue: 0.09)
    static let cardLine = Color(red: 0.114, green: 0.125, blue: 0.149)
    static let text = Color(red: 0.925, green: 0.933, blue: 0.945)
    static let dim = Color(red: 0.553, green: 0.576, blue: 0.612)
    static let empty = Color(red: 0.137, green: 0.149, blue: 0.173)
    static let green = Color(red: 0.204, green: 0.78, blue: 0.349)
    static let yellow = Color(red: 1.0, green: 0.8, blue: 0.0)
    static let orange = Color(red: 1.0, green: 0.624, blue: 0.039)
    static let red = Color(red: 1.0, green: 0.271, blue: 0.227)
    static let blue = Color(red: 0.353, green: 0.663, blue: 1.0)
    static let rec = Color(red: 0.788, green: 0.188, blue: 0.173)
    static let recWaiting = Color(red: 0.365, green: 0.11, blue: 0.106)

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When the value got to this level (or the screen appeared with it).
    @State private var since = Date()

    func body(content: Content) -> some View {
        Group {
            if let period = level.blinkPeriod, !reduceMotion {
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

/// One line of a fixed height, so that no message ever pushes the cards. While data comes in: the most important
/// message, or "OBD" when there is none, and the read rate. Otherwise what the app is doing, and the message next to
/// it. Whatever has more to say opens the details with a tap.
private struct TopLine: View {
    @EnvironmentObject var model: AppModel
    @Binding var dialog: DashboardView.Dialog?
    @ScaledMetric(relativeTo: .subheadline) private var height = 44.0

    var body: some View {
        let d = model.dash
        let notices = model.notices
        HStack(spacing: 8) {
            Circle().fill(color(d.phase)).frame(width: 8, height: 8).accessibilityHidden(true)
            // A message that has just come up (often the answer to a tap) takes the place of the status: next to it
            // there is only room for a symbol.
            if let first = notices.first, d.phase == .live || (model.messageIsFresh && d.phase != .scanning) {
                NoticeButton(notice: first, more: notices.count - 1) { dialog = .notices }
            } else {
                status(d)
                if let first = notices.first {
                    ViewThatFits(in: .horizontal) {
                        NoticeButton(notice: first, more: notices.count - 1) { dialog = .notices }
                        // No room for the words: the symbol of the most serious one.
                        NoticeButton(notice: notices.max { $0.level.rawValue < $1.level.rawValue } ?? first, iconOnly: true) { dialog = .notices }
                    }
                }
            }
            Spacer(minLength: 4)
            if d.phase == .live {
                Text(String(format: "%.1f Hz", d.rtHz)).accessibilityLabel(String(format: "updated %.1f times per second", d.rtHz))
            } else if d.phase == .scanning {
                Button { model.cancelScan() } label: {
                    Text("Cancel").fontWeight(.semibold).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.blue)
            }
        }
        .font(.subheadline)
        .monospacedDigit()
        .foregroundStyle(Palette.dim)
        .lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .frame(height: height)
    }

    @ViewBuilder private func status(_ d: DashState) -> some View {
        let s = model.status
        if d.phase == .scanning, let scan = d.scan {
            Button { dialog = .notices } label: {
                Text("\(s.title) \(Int(scan.fraction * 100))%").frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            ProgressView(value: scan.fraction).tint(Palette.blue).frame(minWidth: 30).accessibilityHidden(true)
        } else if s.detail != nil {
            NoticeButton(notice: s) { dialog = .notices }.layoutPriority(1)
        } else {
            Text(s.title).layoutPriority(1)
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

/// A message in the top line: symbol, a few words, and how many more there are.
private struct NoticeButton: View {
    let notice: Notice
    var more = 0
    var iconOnly = false
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                if iconOnly {
                    Image(systemName: notice.level.symbol ?? "info.circle")
                } else {
                    if let symbol = notice.level.symbol { Image(systemName: symbol) }
                    Text(notice.title).minimumScaleFactor(0.8)
                    if more > 0 { Text("+\(more)") }
                    Image(systemName: "chevron.forward").imageScale(.small)
                }
            }
            .fontWeight(notice.level == .info ? .regular : .semibold)
            .foregroundStyle(notice.level.color)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(notice.title + (more > 0 ? ", \(more) more" : ""))
        .accessibilityHint("Shows the details")
    }
}

extension Notice.Level {
    var color: Color {
        switch self {
        case .info: return Palette.text
        case .warning: return Palette.orange
        case .alarm: return Palette.red
        }
    }
    var symbol: String? {
        switch self {
        case .info: return nil
        case .warning: return "exclamationmark.triangle.fill"
        case .alarm: return "engine.combustion.fill"
        }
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Gear")
        .accessibilityValue(spoken(letter: letter, number: number, locked: framed, stale: stale))
    }

    private func spoken(letter: String, number: String?, locked: Bool, stale: Bool) -> String {
        var out = [letter == "—" ? "no reading" : [letter, number ?? ""].filter { !$0.isEmpty }.joined(separator: " ")]
        if dash.gearDerived { out.append("estimated") }
        if locked { out.append("converter locked") }
        if stale, letter != "—" { out.append("not up to date") }
        if let v = dash.voltage {
            let old = dash.voltageAt.map { uptime - $0 > Dash.staleAfter } ?? true
            let level = old ? "not up to date" : dash.battery == .ok ? "normal" : dash.battery == .warn ? "outside the normal range" : dash.battery == .low ? "far outside the normal range" : ""
            out.append(String(format: "battery %.1f volts", v) + (level.isEmpty ? "" : ", " + level))
        }
        return out.joined(separator: ", ")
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

private extension View {
    /// The dash of a missing reading takes as much height as a figure: the card, and with it the gear card, does not
    /// change its size when the first reading comes in.
    func asHighAsAFigure() -> some View {
        ZStack(alignment: Alignment(horizontal: .trailing, vertical: .firstTextBaseline)) {
            Text("0").font(.system(size: 40, weight: .semibold)).hidden()
            self
        }
    }
}

// MARK: - temperatures

private struct TempRow: View {
    let name: String
    /// The name in full, for VoiceOver.
    let spoken: String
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
                        Text("—").font(.system(size: 34, weight: .semibold)).foregroundStyle(Palette.dim).asHighAsAFigure()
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityValue(reading.map { r in
            String(format: "%.0f degrees Celsius", r.value)
                + (stale ? ", not up to date" : scale.alert(r.value) == .alarm ? ", far too hot" : scale.alert(r.value) == .warn ? ", too hot" : "")
        } ?? "no reading")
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
                            .asHighAsAFigure()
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fuel")
        .accessibilityValue(spoken(litres: litres, alert: alert, stale: stale))
    }

    private func spoken(litres: Double?, alert: AlertLevel, stale: Bool) -> String {
        guard let l = litres else { return "no reading" }
        let p = Dash.fuelParts(litres: l), r = Dash.rangeParts(litres: l, l100: rangeL100)
        var out = [String(format: "%.0f litres and %.0f in reserve", p.usable, p.reserve), "range \(r.usable) and \(r.reserve) kilometres",
                   String(format: "worked out with %.1f litres per 100 kilometres", rangeL100)]
        if let t = trip { out.append(String(format: "this trip %.1f", t)) }
        if alert != .none { out.append(alert == .alarm ? "only the reserve left" : "low") }
        if stale { out.append("not up to date") }
        return out.joined(separator: ", ")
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

/// The recording switch. Recording: red with the time since the file began. Waiting for the car: dark red, so that it
/// shows at a glance that the switch is on although nothing is being written yet.
private struct RecordButton: View {
    @ObservedObject var model: AppModel
    @Binding var dialog: DashboardView.Dialog?
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if model.recording, !model.recordWaiting, let start = model.recordStart {
                Button { dialog = .stop } label: {
                    face(Self.elapsed(from: start, to: now), "stop.fill").monospacedDigit().foregroundStyle(.white)
                }
                .prominentInBar()
                .tint(Palette.rec)
                .accessibilityLabel("Stop recording")
                .accessibilityValue(Self.elapsed(from: start, to: now))
            } else if model.recording {
                Button { dialog = .stop } label: { face(Self.waiting, "circle.fill").foregroundStyle(.white) }
                    .prominentInBar()
                    .tint(Palette.recWaiting)
                    .accessibilityLabel("Stop recording")
                    .accessibilityValue("Waiting for the car")
            } else {
                Button { model.startNewRecording() } label: { face("Record", "record.circle") }
            }
        }
        .onReceive(tick) { now = $0 }
    }

    /// Not a `Label`: the toolbar shows only the symbol of one, whatever its label style says (seen on the phone).
    /// Always as wide as the longest text, so that the button keeps its size when its state changes.
    private func face(_ text: String, _ symbol: String) -> some View {
        ZStack {
            row(Self.waiting, "circle.fill").hidden()
            row(text, symbol)
        }
        .padding(.horizontal, 14)       // on top of the button's own: the text looked squeezed in
        .fixedSize()
    }

    private func row(_ text: String, _ symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
            Text(text)
        }
    }

    private static let waiting = "REC · WAITING"

    private static func elapsed(from: Date, to: Date) -> String {
        let s = max(0, Int(to.timeIntervalSince(from)))
        return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }
}

private extension View {
    @ViewBuilder func prominentInBar() -> some View {
        if #available(iOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }
}

private struct MoreMenu: View {
    @Binding var dialog: DashboardView.Dialog?

    var body: some View {
        Menu("More", systemImage: "ellipsis") {
            Button("Scan vehicle…", systemImage: "magnifyingglass") { dialog = .scan }
            Button("Listen to bus…", systemImage: "waveform") { dialog = .listen }
            Button("Change adapter…", systemImage: "antenna.radiowaves.left.and.right") { dialog = .changeAdapter }
            Divider()
            Button("About", systemImage: "info.circle") { dialog = .about }
        }
        .menuOrder(.fixed)      // opened upwards, the system would turn the order round
    }
}
