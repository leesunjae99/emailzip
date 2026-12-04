import Foundation
@preconcurrency import Photos

public enum ExportJobFactory {
    /// Builds a queue from selected asset identifiers: oldest first, with size estimates and display
    /// names. Identifiers that no longer exist become failed items so they show up in the failed list.
    public static func makeJob(
        identifiers: [String],
        options: ExportOptions,
        library: PhotoLibraryProtocol,
        partBaseName: String = "EmailZip"
    ) async -> ExportJob {
        let selector = ResourceSelector()
        var found: [AssetJob] = []
        var foundIDs = Set<String>()
        let chunkSize = 200

        var index = 0
        while index < identifiers.count {
            let chunk = Array(identifiers[index..<min(index + chunkSize, identifiers.count)])
            index += chunkSize
            for asset in library.fetchAssets(withLocalIdentifiers: chunk) {
                let resources = library.fetchAssetResources(for: asset)
                let summary = SelectionEstimator.summarize(mediaType: asset.mediaType, resources: resources, options: options)
                let size = summary.primaryBytes + summary.pairedVideoBytes
                let plan = selector.plan(for: asset, resources: resources, options: options)
                found.append(AssetJob(
                    id: asset.localIdentifier,
                    estimatedSize: size > 0 ? size : nil,
                    creationDate: asset.creationDate ?? .distantPast,
                    displayName: (resources.first { $0.type == .photo || $0.type == .video }
                        ?? plan?.primary.resource ?? resources.first)?.originalFilename
                ))
                foundIDs.insert(asset.localIdentifier)
            }
            await Task.yield()
        }

        found.sort { $0.creationDate < $1.creationDate }
        let missing = identifiers.filter { !foundIDs.contains($0) }.map {
            AssetJob(id: $0, state: .failed(reason: "No longer in the photo library"), creationDate: Date())
        }
        return ExportJob(options: options, assets: found + missing, partBaseName: partBaseName)
    }
}
