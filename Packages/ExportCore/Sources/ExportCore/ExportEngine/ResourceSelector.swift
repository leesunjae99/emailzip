import Foundation
@preconcurrency import Photos

public struct SelectedResource: Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case primaryPhoto
        case primaryVideo
        case livePhotoPairedVideo
    }

    public var resource: PhotoAssetResourceProtocol
    public var role: Role
    public var isEdited: Bool

    public init(resource: PhotoAssetResourceProtocol, role: Role, isEdited: Bool = false) {
        self.resource = resource
        self.role = role
        self.isEdited = isEdited
    }

    public static func == (lhs: SelectedResource, rhs: SelectedResource) -> Bool {
        lhs.resource.originalFilename == rhs.resource.originalFilename &&
        lhs.resource.type == rhs.resource.type &&
        lhs.role == rhs.role &&
        lhs.isEdited == rhs.isEdited
    }
}

public struct AssetExportPlan: Equatable, Sendable {
    public var primary: SelectedResource
    public var pairedVideo: SelectedResource?
    public var isLivePhoto: Bool

    public init(primary: SelectedResource, pairedVideo: SelectedResource? = nil, isLivePhoto: Bool = false) {
        self.primary = primary
        self.pairedVideo = pairedVideo
        self.isLivePhoto = isLivePhoto
    }

    public var allResources: [SelectedResource] {
        if let pairedVideo {
            return [primary, pairedVideo]
        }
        return [primary]
    }
}

public struct ResourceSelector: Sendable {
    public init() {}

    public func plan(
        for asset: PhotoAssetProtocol,
        resources: [PhotoAssetResourceProtocol],
        options: ExportOptions
    ) -> AssetExportPlan? {
        func firstResource(matching types: PHAssetResourceType...) -> (resource: PhotoAssetResourceProtocol, isEdited: Bool)? {
            for type in types {
                if let match = resources.first(where: { $0.type == type }) {
                    let edited = (type == .fullSizePhoto || type == .fullSizeVideo || type == .fullSizePairedVideo)
                    return (match, edited)
                }
            }
            return nil
        }

        if asset.mediaType == .video {
            guard let primary = firstResource(matching: .fullSizeVideo, .video) ?? resources.first.map({ ($0, false) }) else {
                return nil
            }
            return AssetExportPlan(
                primary: SelectedResource(resource: primary.resource, role: .primaryVideo, isEdited: primary.isEdited),
                pairedVideo: nil,
                isLivePhoto: false
            )
        } else {
            guard let primary = firstResource(matching: .fullSizePhoto, .photo, .alternatePhoto) ?? resources.first.map({ ($0, false) }) else {
                return nil
            }

            let paired = firstResource(matching: .fullSizePairedVideo, .pairedVideo)
            let isLivePhoto = paired != nil

            var pairedResource: SelectedResource? = nil
            if isLivePhoto && options.livePhotoHandling == .stillPlusVideo, let paired {
                pairedResource = SelectedResource(resource: paired.resource, role: .livePhotoPairedVideo, isEdited: paired.isEdited)
            }

            return AssetExportPlan(
                primary: SelectedResource(resource: primary.resource, role: .primaryPhoto, isEdited: primary.isEdited),
                pairedVideo: pairedResource,
                isLivePhoto: isLivePhoto
            )
        }
    }

    public func targetExtension(
        for resource: SelectedResource,
        options: ExportOptions
    ) -> String {
        let original = resource.resource.originalFilename
        let ext = (original as NSString).pathExtension.uppercased()

        switch resource.role {
        case .primaryPhoto:
            if ImageConverter.isRawFormat(url: URL(fileURLWithPath: original)) {
                return ext.isEmpty ? "DNG" : ext
            }
            switch options.photoFormat {
            case .jpg:
                return "JPG"
            case .png:
                return "PNG"
            case .keepOriginal:
                return ext.isEmpty ? "JPG" : ext
            }
        case .primaryVideo, .livePhotoPairedVideo:
            switch options.videoFormat {
            case .mp4:
                return "MP4"
            case .keepOriginal:
                return ext.isEmpty ? "MOV" : ext
            }
        }
    }
}
