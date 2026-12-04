import ExportCore
import SwiftUI

/// Always-visible summary of the current selection: count, estimated size, iCloud-only count,
/// storage warning (3.5, 3.6) and the way on to the options screen.
struct SelectionSummaryBar: View {
    let model: SelectionModel

    var body: some View {
        if model.estimate.count > 0 || !model.selected.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                AdaptiveRow {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(model.selected.count.formatted()) selected").font(.headline)
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                } trailing: {
                    NavigationLink("Options") { ExportOptionsView(model: model) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityHint("Choose the export format, then start the export")
                }
                if case .insufficient(let shortBy) = model.storageCheck {
                    Label("Not enough free space. About \(formatBytes(shortBy)) more is needed. Reduce the selection or free up space.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            .padding()
            .background(.bar)
        }
    }

    private var detail: String {
        if model.isEstimating && model.estimate.count == 0 { return "Calculating size…" }
        let size = (model.estimate.isApproximate ? "About " : "") + formatBytes(model.estimate.estimatedBytes)
        var text = size + (model.isEstimating ? " (updating…)" : "")
        if model.estimate.iCloudOnlyCount > 0 {
            text += " · \(model.estimate.iCloudOnlyCount.formatted()) to download from iCloud"
        }
        return text
    }
}
