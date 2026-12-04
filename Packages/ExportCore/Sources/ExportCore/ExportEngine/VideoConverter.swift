import Foundation
@preconcurrency import AVFoundation
import CoreMedia

public struct VideoConversionOptions: Sendable, Equatable {
    public var format: ExportOptions.VideoFormat
    public var includeLocation: Bool

    public init(format: ExportOptions.VideoFormat = .mp4, includeLocation: Bool = true) {
        self.format = format
        self.includeLocation = includeLocation
    }

    public init(options: ExportOptions) {
        self.format = options.videoFormat
        self.includeLocation = options.includeLocation
    }
}

public protocol VideoConverterProtocol: Sendable {
    func convert(
        from sourceURL: URL,
        to destinationURL: URL,
        options: VideoConversionOptions,
        progressHandler: (@Sendable (Double) -> Void)?
    ) async throws
}

public struct VideoConverter: VideoConverterProtocol, Sendable {
    public init() {}

    public func convert(
        from sourceURL: URL,
        to destinationURL: URL,
        options: VideoConversionOptions,
        progressHandler: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let fileManager = FileManager.default
        let destinationDir = destinationURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: destinationDir.path) {
            try fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        }
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }

        // 1. Keep original video format. With location off the original is remuxed to QuickTime without
        //    re-encoding and without location metadata.
        if options.format == .keepOriginal && options.includeLocation {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
            progressHandler?(1.0)
            return
        }

        // 2. MP4 conversion (remux or transcode), or the location-free keep-original remux
        let keepOriginal = options.format == .keepOriginal
        // The keep-original destination carries the original extension, so the container follows it.
        let outputType: AVFileType = {
            guard keepOriginal else { return .mp4 }
            switch destinationURL.pathExtension.lowercased() {
            case "mp4": return .mp4
            case "m4v": return .m4v
            default: return .mov
            }
        }()
        let asset = AVURLAsset(url: sourceURL)
        let isH264AndAAC = await Self.isH264AndAAC(asset: asset)

        var preset = (isH264AndAAC || keepOriginal) ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality

        // Keep original always uses passthrough (never re-encode an original); if the export fails the
        // asset fails. Other conversions fall back to a compatible preset.
        if !keepOriginal {
            var compatiblePresets: [String] = []
            for candidate in AVAssetExportSession.allExportPresets() {
                if await AVAssetExportSession.compatibility(ofExportPreset: candidate, with: asset, outputFileType: outputType) {
                    compatiblePresets.append(candidate)
                }
            }
            if !compatiblePresets.contains(preset) {
                if compatiblePresets.contains(AVAssetExportPresetHighestQuality) {
                    preset = AVAssetExportPresetHighestQuality
                } else if let first = compatiblePresets.first {
                    preset = first
                }
            }
        }

        guard let exportSession = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw FormatConversionError.cannotCreateExportSession(preset: preset)
        }

        exportSession.outputURL = destinationURL
        exportSession.outputFileType = outputType
        exportSession.shouldOptimizeForNetworkUse = false
        if !options.includeLocation {
            exportSession.metadataItemFilter = AVMetadataItemFilter.forSharing()
        }

        let runner = ExportSessionRunner(session: exportSession)

        let progressTask = Task { [runner] in
            while !Task.isCancelled {
                let p = runner.progress
                progressHandler?(p)
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }

        defer {
            progressTask.cancel()
        }

        let status: AVAssetExportSession.Status = await withTaskCancellationHandler {
            await runner.run()
        } onCancel: {
            runner.cancel()
        }

        if Task.isCancelled || status == .cancelled {
            try? fileManager.removeItem(at: destinationURL)
            throw CancellationError()
        }

        if status == .failed || status != .completed {
            try? fileManager.removeItem(at: destinationURL)
            let message = exportSession.error?.localizedDescription ?? "Status: \(status.rawValue)"
            throw FormatConversionError.videoExportFailed(message)
        }

        // Fail closed: with location off, do not hand back a file that still carries location.
        if !options.includeLocation, await Self.hasLocationMetadata(asset: AVURLAsset(url: destinationURL)) {
            try? fileManager.removeItem(at: destinationURL)
            throw FormatConversionError.cannotRemoveLocation(sourceURL)
        }

        progressHandler?(1.0)
    }

    /// True when the asset has a QuickTime location item (`.mov`) or a 3GPP location item (`.mp4`).
    public static func hasLocationMetadata(asset: AVAsset) async -> Bool {
        var items: [AVMetadataItem] = (try? await asset.load(.metadata)) ?? []
        for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
            items += (try? await asset.loadMetadata(for: format)) ?? []
        }
        return items.contains { item in
            guard let raw = item.identifier?.rawValue.lowercased() else { return false }
            return raw.contains("location") || raw.hasSuffix("/loci")
        }
    }

    public static func isH264AndAAC(asset: AVAsset) async -> Bool {
        do {
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty else { return false }

            for track in videoTracks {
                let descriptions = try await track.load(.formatDescriptions)
                guard !descriptions.isEmpty else { return false }
                for desc in descriptions {
                    let subType = CMFormatDescriptionGetMediaSubType(desc)
                    if subType != kCMVideoCodecType_H264 && subType != FourCharCode(0x61766331) /* 'avc1' */ {
                        return false
                    }
                }
            }

            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            for track in audioTracks {
                let descriptions = try await track.load(.formatDescriptions)
                for desc in descriptions {
                    let subType = CMFormatDescriptionGetMediaSubType(desc)
                    if subType != kAudioFormatMPEG4AAC && subType != FourCharCode(0x61616320) /* 'aac ' */ {
                        return false
                    }
                }
            }

            return true
        } catch {
            return false
        }
    }
}

private final class ExportSessionRunner: @unchecked Sendable {
    private let session: AVAssetExportSession

    init(session: AVAssetExportSession) {
        self.session = session
    }

    var progress: Double {
        Double(session.progress)
    }

    func cancel() {
        session.cancelExport()
    }

    func run() async -> AVAssetExportSession.Status {
        await withCheckedContinuation { continuation in
            session.exportAsynchronously { [weak self] in
                continuation.resume(returning: self?.session.status ?? .failed)
            }
        }
    }
}
