import SwiftUI
import UIKit

/// "Recordings": every recording and every scan file. A tap on a row opens a small menu: share it, or delete it (as a
/// swipe to the left does): at once when the Mac has a copy (`RecordingStore.BackupList`), after a question when it
/// has not. The file being recorded cannot be deleted. All files together go out as a zip from the toolbar.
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
                let recordings = files.filter { !Self.isScan($0) }, scans = files.filter(Self.isScan)
                if !recordings.isEmpty {
                    Section("Recordings") { ForEach(recordings) { row($0) } }
                }
                if !scans.isEmpty {
                    Section("Scans") { ForEach(scans) { row($0) } }
                }
                if !files.isEmpty {
                    Section {} footer: { Text(checkedText + " All files are also in the Files app, under On My iPhone.") }
                }
            }
            .overlay {
                if files.isEmpty {
                    ContentUnavailableView("No Recordings", systemImage: "folder", description: Text("A recording starts by itself as soon as the car sends data."))
                }
            }
            .navigationTitle("Recordings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if zipping {
                        ProgressView()
                    } else {
                        Button("Share all", systemImage: "square.and.arrow.up") { zipAll() }.disabled(files.isEmpty)
                    }
                }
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
    }

    private func row(_ f: RecordingStore.FileInfo) -> some View {
        Menu {
            Button("Share…", systemImage: "square.and.arrow.up") {
                model.flush()       // the file being recorded: with everything read so far
                share = ShareItem(url: f.url)
            }
            if !isCurrent(f) {
                Button("Delete", systemImage: "trash", role: .destructive) { requestDelete(f) }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(f)).font(.body).foregroundStyle(Color.primary)
                    Text(state(f)).font(.footnote).foregroundStyle(isCurrent(f) ? Color.red : Color.secondary)
                }
                Spacer()
                Text(size(f.size)).font(.subheadline).foregroundStyle(Color.secondary).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isCurrent(f) {
                // Not `role: .destructive`: that plays the row's removal at once, and a file the
                // Mac has no copy of is only deleted after the question.
                Button { requestDelete(f) } label: { Label("Delete", systemImage: "trash") }.tint(.red)
            }
        }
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
        guard let b = backup else { return "Not compared with a Mac yet (tools/phone-sync.sh does that)." }
        return "Compared with the Mac on " + Date(timeIntervalSince1970: b.checked).shortText + "."
    }

    private static func isScan(_ f: RecordingStore.FileInfo) -> Bool {
        f.name.hasPrefix("aurion-scan") || f.name.hasPrefix("aurion-listen")
    }

    /// A recording goes by when it began, a scan file by what it is.
    private func title(_ f: RecordingStore.FileInfo) -> String {
        if f.name.hasPrefix("aurion-scan") { return f.name.hasSuffix(".json") ? "Scan result" : "Raw scan data" }
        if f.name.hasPrefix("aurion-listen") { return "Bus listen" }
        return began(f).shortText
    }

    private func state(_ f: RecordingStore.FileInfo) -> String {
        if isCurrent(f) { return "Recording now" }
        let copy = isBackedUp(f) ? "Backed up" : "Not backed up"
        return Self.isScan(f) ? began(f).shortText + " · " + copy : copy
    }

    /// The time in the file name (when the file was opened); the file's own time when there is none.
    private func began(_ f: RecordingStore.FileInfo) -> Date { RecordingStore.stampDate(in: f.name) ?? f.modified }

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
