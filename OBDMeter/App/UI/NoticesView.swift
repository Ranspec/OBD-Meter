import SwiftUI

/// What the top line of the main screen only has room to name: each message in full, with its button.
struct NoticesView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var changing = false

    var body: some View {
        NavigationStack {
            List {
                let status = model.status
                if status.detail != nil { section(status) }
                ForEach(Array(model.notices.enumerated()), id: \.element.title) { _, n in section(n) }
                if status.detail == nil && model.notices.isEmpty {
                    Text("No messages").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
            }
            .changeAdapterDialog(isPresented: $changing) {
                model.changeAdapter()
                dismiss()
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func section(_ n: Notice) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if let symbol = n.level.symbol { Image(systemName: symbol).foregroundStyle(n.level.color).accessibilityHidden(true) }
                    Text(n.title).font(.headline)
                }
                if let detail = n.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            switch n.action {
            case .openSettings:
                Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            case .changeAdapter:
                Button("Change adapter…") { changing = true }
            case nil:
                EmptyView()
            }
        }
    }
}
