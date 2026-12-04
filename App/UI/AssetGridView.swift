import ExportCore
import Photos
import SwiftUI

/// Grid of one album with media-type and date filters, multi-select and select-all (3.2 - 3.4).
struct AssetGridView: View {
    let model: SelectionModel
    let album: AlbumItem

    @State private var criteria = SelectionCriteria()
    @State private var result: PHFetchResult<PHAsset>?
    @State private var showDateSheet = false

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 2)]

    var body: some View {
        ScrollView {
            if let result, result.count > 0 {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(0..<result.count, id: \.self) { index in
                        let asset = result.object(at: index)
                        AssetCell(asset: asset, isSelected: model.isSelected(asset.localIdentifier))
                            .onTapGesture { model.toggle(asset.localIdentifier) }
                            .accessibilityElement()
                            .accessibilityLabel(label(for: asset))
                            .accessibilityAddTraits(model.isSelected(asset.localIdentifier) ? [.isButton, .isSelected] : .isButton)
                    }
                }
            }
        }
        .overlay {
            if let result, result.count == 0 {
                ContentUnavailableView("Nothing matches", systemImage: "photo", description: Text("Change the filters to see more items."))
            }
        }
        .navigationTitle(album.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { filterMenu }
            ToolbarItem(placement: .topBarTrailing) { selectMenu }
        }
        .safeAreaInset(edge: .bottom) { SelectionSummaryBar(model: model) }
        .sheet(isPresented: $showDateSheet) { DateRangeSheet(range: criteria.dateRange) { criteria.dateRange = $0 } }
        .task(id: FetchKey(criteria: criteria, version: model.libraryVersion)) {
            result = model.fetch(album: album, criteria: criteria)
        }
    }

    private struct FetchKey: Equatable {
        let criteria: SelectionCriteria
        let version: Int
    }

    private var filterMenu: some View {
        Menu {
            Picker("Show", selection: $criteria.mediaFilter) {
                Text("Photos and Videos").tag(MediaTypeFilter.all)
                Text("Photos").tag(MediaTypeFilter.photos)
                Text("Videos").tag(MediaTypeFilter.videos)
            }
            Button("Date Range…") { showDateSheet = true }
            if criteria.dateRange != nil {
                Button("Clear Date Range", role: .destructive) { criteria.dateRange = nil }
            }
        } label: {
            Image(systemName: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("Filter")
    }

    private var selectMenu: some View {
        Menu("Select") {
            if let result, result.count > 0 {
                Button("Select All (\(result.count.formatted()))") { model.select(all: result) }
                Button("Deselect All in This View") { model.deselect(all: result) }
            }
            Button("Clear Entire Selection", role: .destructive) { model.clearSelection() }
        }
    }

    private var isFiltered: Bool { criteria.mediaFilter != .all || criteria.dateRange != nil }

    private func label(for asset: PHAsset) -> String {
        let kind = asset.mediaType == .video ? "Video" : "Photo"
        let date = asset.creationDate?.formatted(date: .abbreviated, time: .omitted) ?? "unknown date"
        if asset.mediaType == .video {
            return "\(kind), \(date), \(Duration.seconds(asset.duration.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))"
        }
        return "\(kind), \(date)"
    }
}

private struct AssetCell: View {
    let asset: PHAsset
    let isSelected: Bool
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if asset.mediaType == .video {
                    Label(formatDuration(asset.duration), systemImage: "video.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(4)
                }
            }
            .overlay {
                if isSelected { Color.accentColor.opacity(0.35) }
            }
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(4)
                }
            }
            .contentShape(Rectangle())
            .task(id: asset.localIdentifier) {
                for await next in Self.thumbnails(for: asset) { image = next }
            }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Streams a fast low-res image followed by the final one; cancels the request when the cell goes away.
    private static func thumbnails(for asset: PHAsset) -> AsyncStream<UIImage> {
        AsyncStream { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = false
            let id = PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 240, height: 240),
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                if let image { continuation.yield(image) }
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                if !degraded || cancelled || image == nil { continuation.finish() }
            }
            continuation.onTermination = { _ in PHImageManager.default().cancelImageRequest(id) }
        }
    }
}

private struct DateRangeSheet: View {
    let onApply: (DateRange?) -> Void
    @State private var from: Date
    @State private var to: Date
    @Environment(\.dismiss) private var dismiss

    init(range: DateRange?, onApply: @escaping (DateRange?) -> Void) {
        self.onApply = onApply
        _from = State(initialValue: range?.start ?? Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now)
        _to = State(initialValue: range?.inclusiveEnd ?? .now)
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("From", selection: $from, in: ...Date.now, displayedComponents: .date)
                DatePicker("To", selection: $to, in: ...Date.now, displayedComponents: .date)
            }
            .navigationTitle("Date Range")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        onApply(DateRange(from: from, to: to))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
