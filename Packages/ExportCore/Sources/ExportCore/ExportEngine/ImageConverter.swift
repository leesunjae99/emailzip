import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

public struct ImageConversionOptions: Sendable, Equatable {
    public var format: ExportOptions.PhotoFormat
    public var quality: Double
    public var includeLocation: Bool
    public var convertP3ToSRGB: Bool

    public init(
        format: ExportOptions.PhotoFormat = .jpg,
        quality: Double = 0.9,
        includeLocation: Bool = true,
        convertP3ToSRGB: Bool = true
    ) {
        self.format = format
        self.quality = quality
        self.includeLocation = includeLocation
        self.convertP3ToSRGB = convertP3ToSRGB
    }

    public init(options: ExportOptions) {
        self.format = options.photoFormat
        self.quality = 0.9
        self.includeLocation = options.includeLocation
        self.convertP3ToSRGB = true
    }
}

public protocol ImageConverterProtocol: Sendable {
    func convert(
        from sourceURL: URL,
        to destinationURL: URL,
        options: ImageConversionOptions
    ) throws
}

public struct ImageConverter: ImageConverterProtocol, Sendable {
    private static let rawExtensions: Set<String> = [
        "dng", "raw", "cr2", "cr3", "nef", "arw", "orf", "rw2", "pef", "raf"
    ]

    public init() {}

    public func convert(
        from sourceURL: URL,
        to destinationURL: URL,
        options: ImageConversionOptions
    ) throws {
        let fileManager = FileManager.default
        let destinationDir = destinationURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: destinationDir.path) {
            try fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        }
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }

        // 1. Keep original or RAW formats pass through without modification, except that location is
        //    removed when the user turned it off.
        if options.format == .keepOriginal || Self.isRawFormat(url: sourceURL) {
            if options.includeLocation {
                try fileManager.copyItem(at: sourceURL, to: destinationURL)
            } else {
                try Self.copyRemovingLocation(from: sourceURL, to: destinationURL)
            }
            return
        }

        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw FormatConversionError.cannotReadImageSource(sourceURL)
        }

        let sourceType = CGImageSourceGetType(source) as String?
        let isSourceJPEG = sourceType == UTType.jpeg.identifier || sourceURL.pathExtension.lowercased() == "jpg" || sourceURL.pathExtension.lowercased() == "jpeg"
        let isSourcePNG = sourceType == UTType.png.identifier || sourceURL.pathExtension.lowercased() == "png"

        // Check if source is already JPEG / PNG and needs no modification
        if options.format == .jpg && isSourceJPEG && options.includeLocation && !options.convertP3ToSRGB {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
            return
        }
        if options.format == .png && isSourcePNG && options.includeLocation && !options.convertP3ToSRGB {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
            return
        }

        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw FormatConversionError.cannotDecodeImage(sourceURL)
        }

        var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]

        // Strip GPS if location metadata is disabled
        if !options.includeLocation {
            properties.removeValue(forKey: kCGImagePropertyGPSDictionary)
        }

        var finalImage = image

        // Color space conversion: Display P3 to sRGB
        if options.convertP3ToSRGB,
           let colorSpace = image.colorSpace,
           let srgb = CGColorSpace(name: CGColorSpace.sRGB) {
            let isP3 = colorSpace.name == CGColorSpace.displayP3 ||
                       colorSpace.name == CGColorSpace.extendedDisplayP3 ||
                       colorSpace.name == CGColorSpace.dcip3
            if isP3 || colorSpace != srgb {
                if let context = CGContext(
                    data: nil,
                    width: image.width,
                    height: image.height,
                    bitsPerComponent: 8,
                    bytesPerRow: image.width * 4,
                    space: srgb,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) {
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                    if let rendered = context.makeImage() {
                        finalImage = rendered
                    }
                } else if let converted = image.copy(colorSpace: srgb) {
                    finalImage = converted
                }

                // Remove wide-gamut profile metadata and tag as sRGB
                properties.removeValue(forKey: kCGImagePropertyProfileName)
                properties.removeValue(forKey: "ProfileName" as CFString)
                properties.removeValue(forKey: "ICCProfile" as CFString)

                // Update EXIF ColorSpace tag to 1 (sRGB)
                var exif = (properties[kCGImagePropertyExifDictionary] as? [CFString: Any]) ?? [:]
                exif[kCGImagePropertyExifColorSpace] = 1
                properties[kCGImagePropertyExifDictionary] = exif
            }
        }

        let targetUTType: UTType
        switch options.format {
        case .jpg:
            targetUTType = .jpeg
            properties[kCGImageDestinationLossyCompressionQuality] = options.quality as NSNumber
        case .png:
            targetUTType = .png
        case .keepOriginal:
            targetUTType = .jpeg
        }

        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            targetUTType.identifier as CFString,
            1,
            nil
        ) else {
            throw FormatConversionError.cannotCreateImageDestination(destinationURL)
        }

        CGImageDestinationAddImage(destination, finalImage, properties as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw FormatConversionError.cannotFinalizeImage(destinationURL)
        }
    }

    /// Copies a file as is when it has no GPS data; otherwise rewrites it in the same type without GPS.
    /// Fails closed: if the location cannot be removed the file is not exported. `CopyImageSource` is not
    /// used because it leaves GPS in PNG and HEIC; `AddImageFromSource` with a null GPS dictionary removes
    /// it and keeps EXIF, orientation and capture date. ImageIO cannot write RAW/DNG.
    private static func copyRemovingLocation(from sourceURL: URL, to destinationURL: URL) throws {
        // An unreadable file cannot be checked for GPS, so it fails closed.
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete else {
            throw FormatConversionError.cannotRemoveLocation(sourceURL)
        }
        guard hasGPS(source) else {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            return
        }
        guard !isRawFormat(url: sourceURL),
              let type = CGImageSourceGetType(source),
              ((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []).contains(type as String),
              let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, type, 1, nil) else {
            throw FormatConversionError.cannotRemoveLocation(sourceURL)
        }
        let options: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: kCFNull as Any,
            kCGImageDestinationLossyCompressionQuality: 1.0 as NSNumber,
        ]
        CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let written = CGImageSourceCreateWithURL(destinationURL as CFURL, nil),
              !hasGPS(written) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw FormatConversionError.cannotRemoveLocation(sourceURL)
        }
    }

    private static func hasGPS(_ source: CGImageSource) -> Bool {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return properties?[kCGImagePropertyGPSDictionary] != nil
    }

    public static func isRawFormat(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if rawExtensions.contains(ext) {
            return true
        }
        if let uti = UTType(filenameExtension: ext), uti.conforms(to: .rawImage) {
            return true
        }
        return false
    }
}
