import ExportCore
import Observation
import Photos
import SwiftUI

struct AlbumItem: Identifiable {
    /// `nil` collection means the whole library ("All Photos").
    let collection: PHAssetCollection?
    let title: String
    let count: Int
    var id: String { collection?.localIdentifier ?? "all-photos" }
}

/// Bridges `PHPhotoLibraryChangeObserver` (called on an arbitrary queue) to the main actor.
private final class LibraryChangeObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let onChange: @Sendable () -> Void

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }

    func photoLibraryDidChange(_ changeInstance: PHChange) { onChange() }
}

/// State for the Select flow: authorization, albums, the selection set, its estimate and the storage check.
@MainActor @Observable
final class SelectionModel {
    private(set) var access: LibraryAccess
    private(set) var albums: [AlbumItem] = []
    private(set) var selected: Set<String> = []
    private(set) var options: ExportOptions
    private(set) var estimate: SelectionEstimate = .empty
    private(set) var isEstimating = false
    private(set) var availableBytes: UInt64?
    /// Bumped whenever the library changes so grids re-fetch.
    private(set) var libraryVersion = 0

    private let library: PhotoLibraryProtocol
    private let estimator: SelectionEstimator
    private let optionsStore: ExportOptionsStore
    @ObservationIgnored private var estimateTask: Task<Void, Never>?
    @ObservationIgnored private var observer: LibraryChangeObserver?

    init(
        library: PhotoLibraryProtocol = PHPhotoLibraryWrapper.shared,
        optionsStore: ExportOptionsStore = ExportOptionsStore()
    ) {
        self.library = library
        self.estimator = SelectionEstimator(library: library)
        self.optionsStore = optionsStore
        self.options = optionsStore.load()
        self.access = LibraryAccess(library.authorizationStatus())
        if access.canBrowse { startBrowsing() }
    }

    // MARK: Authorization (3.1)

    func requestAccess() async {
        let status = await library.requestAuthorization(for: .readWrite)
        applyAccess(LibraryAccess(status))
    }

    /// Re-read the status, e.g. after returning from Settings.
    func refreshAccess() {
        applyAccess(LibraryAccess(library.authorizationStatus()))
    }

    private func applyAccess(_ new: LibraryAccess) {
        guard new != access else { return }
        access = new
        if new.canBrowse {
            startBrowsing()
        } else {
            observer = nil
            albums = []
            selected = []
            scheduleEstimate()
        }
    }

    private func startBrowsing() {
        if observer == nil {
            observer = LibraryChangeObserver { [weak self] in
                Task { @MainActor in self?.libraryDidChange() }
            }
        }
        reloadAlbums()
    }

    private func libraryDidChange() {
        refreshAccess() // limited selection changes arrive as library changes
        guard access.canBrowse else { return }
        libraryVersion += 1
        reloadAlbums()
        scheduleEstimate()
    }

    // MARK: Albums and assets (3.2)

    private func reloadAlbums() {
        let mediaOnly = SelectionCriteria().fetchOptions()
        var items = [AlbumItem(
            collection: nil,
            title: "All Photos",
            count: PHAsset.fetchAssets(with: mediaOnly).count
        )]

        func add(_ type: PHAssetCollectionType, subtypes: [PHAssetCollectionSubtype]) {
            for subtype in subtypes {
                let result = PHAssetCollection.fetchAssetCollections(with: type, subtype: subtype, options: nil)
                result.enumerateObjects { collection, _, _ in
                    let count = PHAsset.fetchAssets(in: collection, options: mediaOnly).count
                    if count > 0 {
                        items.append(AlbumItem(collection: collection, title: collection.localizedTitle ?? "Album", count: count))
                    }
                }
            }
        }

        add(.smartAlbum, subtypes: [.smartAlbumFavorites, .smartAlbumVideos, .smartAlbumLivePhotos, .smartAlbumScreenshots, .smartAlbumSelfPortraits])
        add(.album, subtypes: [.albumRegular])
        albums = items
    }

    func fetch(album: AlbumItem, criteria: SelectionCriteria) -> PHFetchResult<PHAsset> {
        let options = criteria.fetchOptions()
        if let collection = album.collection {
            return PHAsset.fetchAssets(in: collection, options: options)
        }
        return PHAsset.fetchAssets(with: options)
    }

    // MARK: Selection (3.3)

    func isSelected(_ id: String) -> Bool { selected.contains(id) }

    func toggle(_ id: String) {
        if !selected.insert(id).inserted { selected.remove(id) }
        scheduleEstimate()
    }

    func select(all result: PHFetchResult<PHAsset>) {
        var ids: [String] = []
        ids.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
        selected.formUnion(ids)
        scheduleEstimate()
    }

    func deselect(all result: PHFetchResult<PHAsset>) {
        result.enumerateObjects { asset, _, _ in self.selected.remove(asset.localIdentifier) }
        scheduleEstimate()
    }

    func clearSelection() {
        selected = []
        scheduleEstimate()
    }

    func selectedCount(in result: PHFetchResult<PHAsset>) -> Int {
        var n = 0
        result.enumerateObjects { asset, _, _ in if self.selected.contains(asset.localIdentifier) { n += 1 } }
        return n
    }

    // MARK: Options (3.7)

    func updateOptions(_ change: (inout ExportOptions) -> Void) {
        var copy = options
        change(&copy)
        guard copy != options else { return }
        options = copy
        optionsStore.save(copy)
        scheduleEstimate()
    }

    // MARK: Estimate and storage (3.5, 3.6)

    var storageCheck: StorageCheckResult? {
        guard estimate.count > 0, let availableBytes else { return nil }
        return StorageCheck.evaluate(estimate: estimate, options: options, availableBytes: availableBytes)
    }

    private func scheduleEstimate() {
        estimateTask?.cancel()
        availableBytes = StorageCheck.availableBytes()
        guard !selected.isEmpty else {
            estimate = .empty
            isEstimating = false
            return
        }
        let ids = Array(selected)
        let options = options
        let estimator = estimator
        isEstimating = true
        estimateTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let result = try? await estimator.estimate(identifiers: ids, options: options)
            guard !Task.isCancelled, let self else { return }
            if let result { self.estimate = result }
            self.isEstimating = false
        }
    }
}

extension SelectionCriteria {
    /// Fetch options sorted newest first, restricted to photos/videos and the date range.
    func fetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.predicate = fetchPredicate()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        return options
    }
}

func formatBytes(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
}
