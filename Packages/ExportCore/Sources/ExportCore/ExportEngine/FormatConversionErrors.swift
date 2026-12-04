import Foundation

public enum FormatConversionError: Error, LocalizedError, Sendable, Equatable {
    case cannotReadImageSource(URL)
    case cannotDecodeImage(URL)
    case cannotCreateImageDestination(URL)
    case cannotFinalizeImage(URL)
    case cannotCreateExportSession(preset: String)
    case videoExportFailed(String)
    case unsupportedFormat(String)
    case cannotRemoveLocation(URL)

    public var errorDescription: String? {
        switch self {
        case .cannotReadImageSource(let url):
            return "Cannot read image source at \(url.path)"
        case .cannotDecodeImage(let url):
            return "Cannot decode image at \(url.path)"
        case .cannotCreateImageDestination(let url):
            return "Cannot create image destination at \(url.path)"
        case .cannotFinalizeImage(let url):
            return "Cannot finalize image output at \(url.path)"
        case .cannotCreateExportSession(let preset):
            return "Cannot create AVAssetExportSession with preset \(preset)"
        case .videoExportFailed(let reason):
            return "Video export failed: \(reason)"
        case .unsupportedFormat(let format):
            return "Unsupported format: \(format)"
        case .cannotRemoveLocation(let url):
            return "Cannot remove the location from \(url.lastPathComponent). Turn on Include location to export it as is, or skip it."
        }
    }
}
