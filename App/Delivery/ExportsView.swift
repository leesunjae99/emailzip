import ExportCore
import SwiftUI

/// Finished exports on this iPhone: send them, see how much space they use, delete them (7.7).
struct ExportsView: View {
    let session: ExportSession
    @State private var exports: [StoredExport] = []
    @State private var pendingDelete: [StoredExport] = []
    @State private var confirmDelete = false

    private var totalBytes: UInt64 { exports.reduce(0) { $0 + $1.bytesOnDisk } }

    var body: some View {
        List {
            if !exports.isEmpty {
                Section {
                    LabeledContent("Space used", value: formatBytes(totalBytes))
                } footer: {
                    Text("Exports are full-quality, unencrypted copies of your photos and videos. Delete them once they are safe on your PC, to free up space and keep your photos only where you want them.")
                }
                Section("Exports") {
                    ForEach(exports) { export in row(export) }
                }
                Section {
                    Button("Delete All Exports", role: .destructive) { ask(exports) }
                }
            }
        }
        .overlay {
            if exports.isEmpty {
                ContentUnavailableView(
                    "No exports",
                    systemImage: "tray",
                    description: Text("Finished exports stay here until you delete them.")
                )
            }
        }
        .navigationTitle("Exports")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .confirmationDialog(
            pendingDelete.count == 1 ? "Delete this export?" : "Delete \(pendingDelete.count) exports?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete and Free \(formatBytes(pendingDelete.reduce(0) { $0 + $1.bytesOnDisk }))", role: .destructive) {
                delete(pendingDelete)
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("The zip files are removed from this iPhone. Your photos are not touched.")
        }
    }

    @ViewBuilder
    private func row(_ export: StoredExport) -> some View {
        let label = VStack(alignment: .leading, spacing: 2) {
            Text(export.createdAt.formatted(date: .abbreviated, time: .shortened))
            Text(detail(export)).font(.footnote).foregroundStyle(.secondary)
        }
        Group {
            if export.parts.isEmpty {
                label
            } else {
                NavigationLink { DeliveryView(storage: session.storage, exportID: export.id) } label: { label }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", role: .destructive) { ask([export]) }
        }
    }

    private func detail(_ export: StoredExport) -> String {
        var text = "\(export.parts.count.formatted()) zip file\(export.parts.count == 1 ? "" : "s"), \(formatBytes(export.bytesOnDisk))"
        if !export.isFinished { text += " · unfinished" }
        return text
    }

    private func ask(_ list: [StoredExport]) {
        pendingDelete = list
        confirmDelete = true
    }

    private func delete(_ list: [StoredExport]) {
        for export in list {
            if session.resumable?.id == export.id {
                session.discardUnfinished()
            } else {
                session.storage.removeJob(id: export.id)
            }
        }
        pendingDelete = []
        reload()
    }

    private func reload() {
        exports = session.storage.storedExports()
    }
}
