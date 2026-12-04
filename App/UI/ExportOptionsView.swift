import ExportCore
import SwiftUI

/// Export options with persisted choices (3.7) and the storage check result (3.6).
struct ExportOptionsView: View {
    let model: SelectionModel
    @Environment(ExportSession.self) private var session
    @State private var confirmLowBattery = false

    private static let partSizes: [(label: String, bytes: UInt64)] = [
        ("500 MB", 500_000_000),
        ("1 GB", 1_000_000_000),
        ("2 GB", 2_000_000_000),
        ("4 GB", 4_000_000_000),
    ]

    var body: some View {
        Form {
            Section("Selection") {
                LabeledContent("Items", value: model.estimate.count.formatted())
                LabeledContent("Estimated size", value: (model.estimate.isApproximate ? "About " : "") + formatBytes(model.estimate.estimatedBytes))
                if model.estimate.iCloudOnlyCount > 0 {
                    LabeledContent("To download from iCloud", value: model.estimate.iCloudOnlyCount.formatted())
                }
                if let available = model.availableBytes {
                    LabeledContent("Free space", value: formatBytes(available))
                }
                switch model.storageCheck {
                case .insufficient(let shortBy):
                    Label("About \(formatBytes(shortBy)) more space is needed. Reduce the selection, lower the part size, or free up space. The export will not start automatically.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                case .sufficient:
                    Label("Enough free space", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                case nil:
                    EmptyView()
                }
            }

            Section("Photos") {
                Picker("Format", selection: binding(\.photoFormat)) {
                    Text("JPG").tag(ExportOptions.PhotoFormat.jpg)
                    Text("PNG").tag(ExportOptions.PhotoFormat.png)
                    Text("Keep original").tag(ExportOptions.PhotoFormat.keepOriginal)
                }
                Toggle("Include location", isOn: binding(\.includeLocation))
                Picker("Live Photos", selection: binding(\.livePhotoHandling)) {
                    Text("Still only").tag(ExportOptions.LivePhotoHandling.stillOnly)
                    Text("Still and video").tag(ExportOptions.LivePhotoHandling.stillPlusVideo)
                }
            }

            Section("Videos") {
                Picker("Format", selection: binding(\.videoFormat)) {
                    Text("MP4 (H.264)").tag(ExportOptions.VideoFormat.mp4)
                    Text("Keep original").tag(ExportOptions.VideoFormat.keepOriginal)
                }
            }

            Section {
                Picker("Zip part size", selection: binding(\.maxPartSize)) {
                    ForEach(Self.partSizes, id: \.bytes) { Text($0.label).tag($0.bytes) }
                }
            } footer: {
                Text("Large exports are split into several zip files of about this size.")
            }

            Section {
                Button("Start Export") { requestStart() }
                    .disabled(!canStart)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let reason = startBlockedReason { Text(reason).foregroundStyle(.orange) }
                    Text("Keep EmailZip open while it exports. Items stored only in iCloud are downloaded first.")
                }
            }
        }
        .confirmationDialog("Low battery", isPresented: $confirmLowBattery, titleVisibility: .visible) {
            Button("Export Anyway") { startExport() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This is a large export and the battery is low. Connect the charger so the export is not interrupted.")
        }
        .navigationTitle("Options")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var canStart: Bool { startBlockedReason == nil }

    /// Why Start Export is disabled, shown under the button (8.4). `nil` when the export can start.
    private var startBlockedReason: String? {
        if model.selected.isEmpty { return "Select at least one photo or video first." }
        if session.isBusy { return "Another export is already running." }
        if model.isEstimating { return "Calculating the export size…" }
        if case .insufficient = model.storageCheck { return "Not enough free space. See the warning above." }
        return nil
    }

    private func requestStart() {
        if session.shouldWarnLowBattery(estimatedBytes: model.estimate.estimatedBytes) {
            confirmLowBattery = true
        } else {
            startExport()
        }
    }

    private func startExport() {
        session.start(identifiers: Array(model.selected), options: model.options)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ExportOptions, Value>) -> Binding<Value> {
        Binding(
            get: { model.options[keyPath: keyPath] },
            set: { newValue in model.updateOptions { $0[keyPath: keyPath] = newValue } }
        )
    }
}
