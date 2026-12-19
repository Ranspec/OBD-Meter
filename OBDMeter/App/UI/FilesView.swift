import SwiftUI
import UIKit

/// "Export": every recording and scan file, shareable one by one or all together as a zip. A swipe to the left
/// on a row deletes the file: at once when the Mac has a copy (`RecordingStore.BackupList`), after a question
/// when it has not. The file being recorded cannot be deleted.
struct FilesView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var files: [RecordingStore.FileInfo] = []
    @State private var share: ShareItem?
    @State private var zipping = false
    @State private var backup: RecordingStore.BackupList?
    @State private var asking: RecordingStore.FileInfo?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        zipAll()
                    } label: {
                        HStack {
                            Label("Share everything (zip)", systemImage: "archivebox")
                            Spacer()
                            if zipping { ProgressView() }
                        }
                    }
                    .disabled(zipping || files.isEmpty)
                } footer: {
                    Text("Send by AirDrop, save to Files, or share by message or mail. All files are also in the iPhone's Files app → On My iPhone → OBD Meter.")
                }
                Section {
                    if files.isEmpty {
                        Text("No files yet").foregroundStyle(.secondary)
                    }
                    ForEach(files) { f in
                        Button {
                            model.flush()
                            share = ShareItem(url: f.url)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(title(f)).font(.system(size: 16, weight: .semibold)).foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        if isBackedUp(f) {
                                            Text("Backed up").font(.system(size: 12, weight: .semibold)).foregroundStyle(.green)
                                        }
                                        Text(f.name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(size(f.size)).font(.system(size: 14)).foregroundStyle(.secondary).monospacedDigit()
                                Image(systemName: "square.and.arrow.up").foregroundStyle(.blue)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !isCurrent(f) {
                                // Not `role: .destructive`: that plays the row's removal at once, and a file the
                                // Mac has no copy of is only deleted after the question.
                                Button { requestDelete(f) } label: { Label("Delete", systemImage: "trash") }.tint(.red)
                            }
                        }
                    }
                } header: {
                    Text(model.recording ? "Recordings and scans (a file being recorded is saved before it is shared)" : "Recordings and scans")
                } footer: {
                    Text("Delete: swipe left on a row. Files marked “Backed up” have an identical copy on the Mac and are deleted at once; for all others the app asks first. Deleting cannot be undone. The file being recorded cannot be deleted.\n" + checkedText)
                }
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $share) { item in ShareSheet(items: [item.url]) }
            .alert("Not backed up to the Mac yet", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                   presenting: asking) { f in
                Button("Delete", role: .destructive) { remove(f) }
                Button("Cancel", role: .cancel) {}
            } message: { f in
                Text(title(f) + " (" + size(f.size) + ")\nDeleting cannot be undone.")
            }
            .onAppear { reload() }
            .refreshable { reload() }
        }
        .preferredColorScheme(.dark)
    }

    private func zipAll() {
        zipping = true
        model.flush()
        let store = model.store
        Task.detached {
            let url = store.zipAll()
            await MainActor.run {
                zipping = false
                if let url = url { share = ShareItem(url: url) }
            }
        }
    }

    private func reload() {
        files = model.files()
        backup = model.backupList()
    }

    private func isCurrent(_ f: RecordingStore.FileInfo) -> Bool { f.name == model.recordFile && model.recording }

    private func isBackedUp(_ f: RecordingStore.FileInfo) -> Bool { !isCurrent(f) && (backup?.has(f) ?? false) }

    /// Judged on the file as it is now, not as it was when the list was drawn.
    private func requestDelete(_ f: RecordingStore.FileInfo) {
        reload()
        guard let now = files.first(where: { $0.name == f.name }), !isCurrent(now) else { return }
        if isBackedUp(now) { remove(now) } else { asking = now }
    }

    private func remove(_ f: RecordingStore.FileInfo) {
        _ = model.delete(f)
        reload()
    }

    private var checkedText: String {
        guard let b = backup else { return "Not compared with a Mac yet: files are marked “Backed up” after tools/phone-sync.sh has run with the phone connected." }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "d MMM HH:mm"
        return "Last compared with the Mac: " + df.string(from: Date(timeIntervalSince1970: b.checked)) + "."
    }

    private func title(_ f: RecordingStore.FileInfo) -> String {
        let kind: String
        if f.name.hasPrefix("aurion-scan") {
            kind = f.name.hasSuffix(".json") ? "Scan result" : "Raw scan data"
        } else if f.name.hasPrefix("aurion-listen") {
            kind = "Bus listen"
        } else {
            kind = "Recording"
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "d MMM HH:mm"
        return kind + " · " + df.string(from: f.modified) + (isCurrent(f) ? " · recording" : "")
    }

    private func size(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
