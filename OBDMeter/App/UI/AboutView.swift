import SwiftUI

/// Version and signature, and the figures the app has worked out over many drives.
struct AboutView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let d = model.dash
        NavigationStack {
            List {
                Section("App") {
                    LabeledContent("Version", value: AppVersion.text)
                    if let days = model.signingDaysLeft {
                        LabeledContent("Signature") {
                            Text(days < 1 ? "Expires today" : "Expires in \(days) day\(days == 1 ? "" : "s")")
                                .foregroundStyle(days <= 2 ? Palette.orange : .secondary)
                        }
                    }
                }
                Section {
                    LabeledContent("Long-term", value: String(format: "%.1f L/100 km", d.economy ?? FuelEconomy.defaultL100))
                    LabeledContent("Measured over", value: String(format: "%.0f km", d.economyKm))
                    if let f = d.lastFill {
                        LabeledContent("Last refuel", value: Date(timeIntervalSince1970: f.at).shortText)
                        LabeledContent("Filled to", value: f.full ? "Full" : String(format: "%.0f L", f.to))
                    } else {
                        LabeledContent("Last refuel", value: "None detected yet")
                    }
                } header: {
                    Text("Fuel")
                } footer: {
                    if d.economy == nil {
                        Text(String(format: "%.0f L/100 km is a starting value. The app uses its own figure after %.0f km.", FuelEconomy.defaultL100, FuelEconomy.minKm))
                    } else if d.lastFill?.full == true {
                        Text("Full: the fuel float was at its top stop.")
                    }
                }
                Section("Misfires") {
                    if let since = d.misfires.since {
                        LabeledContent("Since \(Date(timeIntervalSince1970: since).shortText)", value: MisfireLog.text(d.misfires.totals) ?? "None")
                        if let drive = MisfireLog.text(d.misfires.drive) { LabeledContent("This drive", value: drive) }
                    } else {
                        Text("Not read yet").foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
            }
        }
    }
}
