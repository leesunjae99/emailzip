import ExportCore
import PhotosUI
import SwiftUI

struct AlbumListView: View {
    let model: SelectionModel

    var body: some View {
        List {
            if model.access == .limited {
                Section {
                    Text("You gave EmailZip access to only some of your photos.")
                    Button("Manage Selected Photos", action: presentLimitedPicker)
                    Button("Open Settings", action: openSettings)
                }
            }
            Section("Albums") {
                ForEach(model.albums) { album in
                    NavigationLink(value: album.id) {
                        AdaptiveRow {
                            Text(album.title)
                        } trailing: {
                            Text(album.count.formatted()).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(album.title), \(album.count) items")
                }
            }
        }
        .navigationDestination(for: String.self) { id in
            if let album = model.albums.first(where: { $0.id == id }) {
                AssetGridView(model: model, album: album)
            }
        }
        .safeAreaInset(edge: .bottom) { SelectionSummaryBar(model: model) }
        .overlay {
            if model.albums.first?.count == 0 {
                emptyLibrary
            }
        }
    }

    /// Empty library (8.4). With limited access this is usually "no photos shared yet", so offer the picker.
    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label("No photos or videos", systemImage: "photo")
        } description: {
            Text(model.access == .limited
                 ? "EmailZip can only see the photos you shared with it, and none are shared yet."
                 : "Nothing in the library is available to export.")
        } actions: {
            if model.access == .limited {
                Button("Manage Selected Photos", action: presentLimitedPicker)
                    .buttonStyle(.borderedProminent)
                Button("Open Settings", action: openSettings)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    private func presentLimitedPicker() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let root = scene?.keyWindow?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}
