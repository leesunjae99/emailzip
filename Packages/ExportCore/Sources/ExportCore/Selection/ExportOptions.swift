import Foundation

public struct ExportOptions: Codable, Equatable, Sendable {
    public enum PhotoFormat: String, Codable, CaseIterable, Sendable {
        case jpg
        case png
        case keepOriginal
    }

    public enum VideoFormat: String, Codable, CaseIterable, Sendable {
        case mp4
        case keepOriginal
    }

    public enum LivePhotoHandling: String, Codable, CaseIterable, Sendable {
        case stillOnly
        case stillPlusVideo
    }

    public var photoFormat: PhotoFormat
    public var videoFormat: VideoFormat
    public var includeLocation: Bool
    public var livePhotoHandling: LivePhotoHandling
    public var maxPartSize: UInt64 // in bytes, e.g. 2_000_000_000 for 2 GB

    public init(
        photoFormat: PhotoFormat = .jpg,
        videoFormat: VideoFormat = .mp4,
        includeLocation: Bool = true,
        livePhotoHandling: LivePhotoHandling = .stillOnly,
        maxPartSize: UInt64 = 2_000_000_000
    ) {
        self.photoFormat = photoFormat
        self.videoFormat = videoFormat
        self.includeLocation = includeLocation
        self.livePhotoHandling = livePhotoHandling
        self.maxPartSize = maxPartSize
    }
}
