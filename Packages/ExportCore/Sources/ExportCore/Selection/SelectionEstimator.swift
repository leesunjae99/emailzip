import Foundation
@preconcurrency import Photos

public struct SelectionEstimate: Equatable, Sendable {
    public var count: Int
    public var photoBytes: UInt64
    public var videoBytes: UInt64
    /// Selected items whose original is not on the device and must be downloaded.
    public var iCloudOnlyCount: Int
    /// True when at least one size is unknown or an asset could not be found.
    public var isApproximate: Bool

    public var estimatedBytes: UInt64 { photoBytes + videoBytes }

    public static let empty = SelectionEstimate(count: 0, photoBytes: 0, videoBytes: 0, iCloudOnlyCount: 0, isApproximate: false)

    public init(count: Int, photoBytes: UInt64, videoBytes: UInt64, iCloudOnlyCount: Int, isApproximate: Bool) {
        self.count = count
        self.photoBytes = photoBytes
        self.videoBytes = videoBytes
        self.iCloudOnlyCount = iCloudOnlyCount
        self.isApproximate = isApproximate
    }
}

public struct SelectionEstimator: Sendable {
    private let library: PhotoLibraryProtocol
    private let chunkSize = 200

    public init(library: PhotoLibraryProtocol = PHPhotoLibraryWrapper.shared) {
        self.library = library
    }

    /// Sums resource sizes for the given assets. Throws `CancellationError` if the task is cancelled.
    /// Assets with an unknown size still count and mark the result approximate.
    public func estimate(identifiers: [String], options: ExportOptions) async throws -> SelectionEstimate {
        var result = SelectionEstimate.empty
        result.count = identifiers.count
        var found = 0

        var index = 0
        while index < identifiers.count {
            try Task.checkCancellation()
            let chunk = Array(identifiers[index..<min(index + chunkSize, identifiers.count)])
            index += chunkSize

            let assets = library.fetchAssets(withLocalIdentifiers: chunk)
            found += assets.count
            for asset in assets {
                let item = Self.summarize(
                    mediaType: asset.mediaType,
                    resources: library.fetchAssetResources(for: asset),
                    options: options
                )
                if asset.mediaType == .video {
                    result.videoBytes += item.primaryBytes
                } else {
                    result.photoBytes += item.primaryBytes
                }
                result.videoBytes += item.pairedVideoBytes
                if item.isICloudOnly { result.iCloudOnlyCount += 1 }
                if item.hasUnknownSize { result.isApproximate = true }
            }
            await Task.yield()
        }

        if found < identifiers.count { result.isApproximate = true }
        return result
    }

    struct AssetSummary: Equatable {
        var primaryBytes: UInt64 = 0
        var pairedVideoBytes: UInt64 = 0
        var isICloudOnly = false
        var hasUnknownSize = false
    }

    /// Picks the resources that would be exported: the edited rendition when present, otherwise the original,
    /// plus the Live Photo video when requested.
    static func summarize(
        mediaType: PHAssetMediaType,
        resources: [PhotoAssetResourceProtocol],
        options: ExportOptions
    ) -> AssetSummary {
        func first(_ types: PHAssetResourceType...) -> PhotoAssetResourceProtocol? {
            for type in types {
                if let match = resources.first(where: { $0.type == type }) { return match }
            }
            return nil
        }

        var summary = AssetSummary()

        let primary = mediaType == .video
            ? first(.fullSizeVideo, .video)
            : first(.fullSizePhoto, .photo)
        if let primary, primary.estimatedFileSize > 0 {
            summary.primaryBytes = primary.estimatedFileSize
        } else {
            summary.hasUnknownSize = true
        }
        if let primary, !primary.isLocallyAvailable {
            summary.isICloudOnly = true
        }

        if mediaType == .image, options.livePhotoHandling == .stillPlusVideo,
           let paired = first(.fullSizePairedVideo, .pairedVideo) {
            if paired.estimatedFileSize > 0 {
                summary.pairedVideoBytes = paired.estimatedFileSize
            } else {
                summary.hasUnknownSize = true
            }
            if !paired.isLocallyAvailable { summary.isICloudOnly = true }
        }

        return summary
    }
}
