import Foundation

public enum StorageCheckResult: Equatable, Sendable {
    case sufficient
    /// `shortBy` is how many more bytes are needed, including the safety margin.
    case insufficient(shortBy: UInt64)
}

public enum StorageCheck {
    /// Worst-case growth when a video is transcoded to H.264 (design.md D8).
    public static let videoTranscodeFactor = 1.5
    /// Minimum free space kept beyond the estimate.
    public static let minimumMargin: UInt64 = 256_000_000
    /// Margin as a fraction of the required space (the larger of this and `minimumMargin` applies).
    public static let marginFraction = 0.10

    /// Worst-case space needed for the output, before the safety margin.
    public static func requiredBytes(for estimate: SelectionEstimate, options: ExportOptions) -> UInt64 {
        let videoFactor = options.videoFormat == .mp4 ? videoTranscodeFactor : 1.0
        let video = UInt64((Double(estimate.videoBytes) * videoFactor).rounded(.up))
        return estimate.photoBytes + video
    }

    public static func evaluate(
        estimate: SelectionEstimate,
        options: ExportOptions,
        availableBytes: UInt64
    ) -> StorageCheckResult {
        let required = requiredBytes(for: estimate, options: options)
        let margin = max(UInt64((Double(required) * marginFraction).rounded(.up)), minimumMargin)
        let needed = required + margin
        return availableBytes >= needed ? .sufficient : .insufficient(shortBy: needed - availableBytes)
    }

    /// Free space the app may use on the volume containing `url`, or nil if it cannot be read.
    public static func availableBytes(at url: URL = FileManager.default.temporaryDirectory) -> UInt64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values?.volumeAvailableCapacityForImportantUsage, capacity >= 0 else { return nil }
        return UInt64(capacity)
    }
}
