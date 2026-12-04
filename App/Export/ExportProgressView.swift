import ExportCore
import SwiftUI

/// Overall and per-item progress, controls, and the failed-items list (6.10).
struct ExportProgressView: View {
    let session: ExportSession
    @State private var confirmCancel = false

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot = session.snapshot {
                    content(snapshot)
                } else {
                    ProgressView("Preparing export…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .confirmationDialog("Cancel the export?", isPresented: $confirmCancel, titleVisibility: .visible) {
                Button("Cancel Export and Delete Files", role: .destructive) { session.cancel() }
                Button("Keep Exporting", role: .cancel) {}
            } message: {
                Text("All work stops and the files created so far are deleted.")
            }
        }
        .interactiveDismissDisabled()
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if let snapshot = session.snapshot, snapshot.runState == .finished || snapshot.runState == .idle {
                Button("Done") { session.close() }
            } else {
                Button("Cancel", role: .destructive) { confirmCancel = true }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if let snapshot = session.snapshot {
                switch snapshot.runState {
                case .running: Button("Pause") { session.pause() }
                case .paused: Button("Resume") { session.resume() }
                case .idle, .finished, .cancelled: EmptyView()
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ snapshot: ExportSnapshot) -> some View {
        let job = snapshot.job
        List {
            Section {
                overall(snapshot)
            }

            if let notice = session.notice {
                Section { Label(notice, systemImage: "pause.circle").font(.callout) }
            }
            if snapshot.throttle == .reduced {
                Section {
                    Label("The device is warm, so EmailZip is working on one item at a time.", systemImage: "thermometer.medium")
                        .font(.callout).foregroundStyle(.orange)
                }
            } else if snapshot.throttle == .paused {
                Section {
                    Label("The device is very hot. The export is on hold until it cools down.", systemImage: "thermometer.high")
                        .font(.callout).foregroundStyle(.red)
                }
            }
            if let message = snapshot.errorMessage {
                Section { Label(message, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange) }
            }

            if job.isFinished && snapshot.runState != .running {
                resultSection(snapshot)
            }

            let active = job.assets.filter { isActive($0.state) }
            if !active.isEmpty {
                Section("In progress") {
                    ForEach(active) { row($0, canSkip: true) }
                }
            }

            let failed = job.assets.filter { if case .failed = $0.state { true } else { false } }
            if !failed.isEmpty {
                Section("Failed items") {
                    ForEach(failed) { row($0, canSkip: false) }
                }
            }

            let waiting = job.assets.filter { $0.state == .waiting }
            if !waiting.isEmpty {
                Section("Waiting (\(waiting.count.formatted()))") {
                    ForEach(waiting.prefix(50)) { row($0, canSkip: true) }
                    if waiting.count > 50 {
                        Text("and \((waiting.count - 50).formatted()) more").foregroundStyle(.secondary)
                    }
                }
            }

            let skipped = job.assets.filter { $0.state == .skipped }
            if !skipped.isEmpty {
                Section("Skipped (\(skipped.count.formatted()))") {
                    ForEach(skipped.prefix(50)) { row($0, canSkip: false) }
                }
            }
        }
    }

    private func overall(_ snapshot: ExportSnapshot) -> some View {
        let job = snapshot.job
        let total = job.assets.count
        let processed = job.processedCount
        return VStack(alignment: .leading, spacing: 8) {
            Text(headline(snapshot)).font(.headline)
            ProgressView(value: Double(processed), total: Double(max(total, 1)))
            AdaptiveRow {
                Text("\(processed.formatted()) of \(total.formatted()) items")
            } trailing: {
                Text("\(formatBytes(job.bytesCompleted)) of about \(formatBytes(job.bytesTotal))")
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func headline(_ snapshot: ExportSnapshot) -> String {
        switch snapshot.runState {
        case .running: "Exporting…"
        case .paused: snapshot.activeCount > 0 ? "Pausing…" : "Paused"
        case .finished: "Export finished"
        case .idle: snapshot.job.isFinished ? "Export finished" : "Export stopped"
        case .cancelled: "Export cancelled"
        }
    }

    @ViewBuilder
    private func resultSection(_ snapshot: ExportSnapshot) -> some View {
        let summary = snapshot.job.summary
        Section("Result") {
            Label("\(summary.succeeded.formatted()) succeeded", systemImage: "checkmark.circle")
            if !summary.failed.isEmpty {
                Label("\(summary.failed.count.formatted()) failed", systemImage: "xmark.circle").foregroundStyle(.red)
            }
            if summary.skipped > 0 {
                Label("\(summary.skipped.formatted()) skipped", systemImage: "forward.circle")
            }
            if !snapshot.job.parts.isEmpty {
                LabeledContent("Zip files", value: snapshot.job.parts.count.formatted())
                NavigationLink("Send to PC") {
                    DeliveryView(storage: session.storage, exportID: snapshot.job.id)
                }
            }
            if !summary.failed.isEmpty {
                Button("Retry Failed (\(summary.failed.count.formatted()))") { session.retryFailed() }
            }
        }
    }

    private func isActive(_ state: AssetState) -> Bool {
        switch state {
        case .downloading, .converting, .packaging: true
        case .waiting, .done, .failed, .skipped: false
        }
    }

    @ViewBuilder
    private func row(_ asset: AssetJob, canSkip: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            AdaptiveRow {
                Text(asset.displayName ?? "Photo or video").lineLimit(1)
            } trailing: {
                Text(stateText(asset)).font(.footnote).foregroundStyle(.secondary)
            }
            if case .downloading(let progress) = asset.state {
                ProgressView(value: progress)
                    .accessibilityHidden(true) // the percentage is already part of the row's spoken state
            }
            if case .failed(let reason) = asset.state {
                Text(reason).font(.footnote).foregroundStyle(.red)
            }
            if asset.state == .waiting && asset.retryCount > 0 {
                Text("Download did not finish. Retrying…").font(.footnote).foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Skip This Item") { if canSkip { session.skip(assetID: asset.id) } }
        .swipeActions(edge: .trailing) {
            if canSkip {
                Button("Skip") { session.skip(assetID: asset.id) }.tint(.orange)
            }
        }
        .contextMenu {
            if canSkip { Button("Skip This Item") { session.skip(assetID: asset.id) } }
        }
    }

    private func stateText(_ asset: AssetJob) -> String {
        switch asset.state {
        case .waiting: asset.retryCount > 0 ? "Retry \(asset.retryCount + 1) of 3" : "Waiting"
        case .downloading(let progress):
            (asset.retryCount > 1 ? "Retry \(asset.retryCount) of 3 · " : "") + "Downloading \(Int(progress * 100))%"
        case .converting: "Converting"
        case .packaging: "Packaging"
        case .done: "Done"
        case .failed: "Failed"
        case .skipped: "Skipped"
        }
    }
}
