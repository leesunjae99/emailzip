import Foundation
import Testing
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
@preconcurrency import AVFoundation
import CoreMedia
@preconcurrency import Photos
@testable import ExportCore

@Suite("FormatConversionTests")
struct FormatConversionTests {
    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _values: [Double] = []

        func append(_ value: Double) {
            lock.lock()
            defer { lock.unlock() }
            _values.append(value)
        }

        var values: [Double] {
            lock.lock()
            defer { lock.unlock() }
            return _values
        }
    }

    private let tempDir: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    // MARK: - Helper Methods

    private func createTestImage(
        utType: UTType = .heic,
        colorSpaceName: CFString = CGColorSpace.sRGB,
        includeGPS: Bool = false,
        includeExif: Bool = true,
        orientation: UInt32 = 1
    ) throws -> URL {
        let width = 64
        let height = 64
        let colorSpace = CGColorSpace(name: colorSpaceName) ?? CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw FormatConversionError.cannotCreateImageDestination(tempDir)
        }

        context.setFillColor(CGColor(colorSpace: colorSpace, components: [0.8, 0.2, 0.4, 1.0])!)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage() else {
            throw FormatConversionError.cannotDecodeImage(tempDir)
        }

        let ext = utType.preferredFilenameExtension ?? "heic"
        let fileURL = tempDir.appendingPathComponent("test_\(UUID().uuidString).\(ext)")

        guard let destination = CGImageDestinationCreateWithURL(
            fileURL as CFURL,
            utType.identifier as CFString,
            1,
            nil
        ) else {
            throw FormatConversionError.cannotCreateImageDestination(fileURL)
        }

        var properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation
        ]

        if includeExif {
            properties[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifDateTimeOriginal: "2026:12:04 12:00:00",
                kCGImagePropertyExifUserComment: "ExportCore Test Image"
            ]
        }

        if includeGPS {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 37.7749,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.4194,
                kCGImagePropertyGPSLongitudeRef: "W",
                kCGImagePropertyGPSAltitude: 15.0
            ]
        }

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw FormatConversionError.cannotFinalizeImage(fileURL)
        }

        return fileURL
    }

    private func createTestVideo(codec: AVVideoCodecType = .h264, isHDR: Bool = false) async throws -> URL {
        let outputURL = tempDir.appendingPathComponent("test_video_\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)

        var videoSettings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: 160,
            AVVideoHeightKey: 120
        ]

        if isHDR {
            videoSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
        }

        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        writerInput.expectsMediaDataInRealTime = false

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
            kCVPixelBufferWidthKey as String: 160,
            kCVPixelBufferHeightKey as String: 120
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: attributes
        )

        guard writer.canAdd(writerInput) else {
            throw FormatConversionError.videoExportFailed("Cannot add video input to writer")
        }
        writer.add(writerInput)

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault,
            160,
            120,
            kCVPixelFormatType_32ARGB,
            attributes as CFDictionary,
            &pixelBuffer
        )

        guard let buffer = pixelBuffer else {
            throw FormatConversionError.videoExportFailed("Cannot create pixel buffer")
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 128, CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        adaptor.append(buffer, withPresentationTime: .zero)
        adaptor.append(buffer, withPresentationTime: CMTime(value: 30, timescale: 30))

        writerInput.markAsFinished()
        await writer.finishWriting()

        return outputURL
    }

    // MARK: - Task 5.1 & 5.2: Image Conversion (HEIC to JPG, P3 to sRGB, PNG)

    @Test
    func heicToJpgConversionWithExifAndOrientation() throws {
        let sourceURL = try createTestImage(utType: .heic, orientation: 6)
        let destURL = tempDir.appendingPathComponent("output.jpg")

        let converter = ImageConverter()
        let options = ImageConversionOptions(format: .jpg, quality: 0.9, includeLocation: true, convertP3ToSRGB: true)

        try converter.convert(from: sourceURL, to: destURL, options: options)

        #expect(FileManager.default.fileExists(atPath: destURL.path))

        guard let imageSource = CGImageSourceCreateWithURL(destURL as CFURL, nil) else {
            Issue.record("Failed to create image source from output")
            return
        }

        let type = CGImageSourceGetType(imageSource) as String?
        #expect(type == UTType.jpeg.identifier)

        let properties = (CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]) ?? [:]
        let orientation = properties[kCGImagePropertyOrientation] as? UInt32
        #expect(orientation == 6)

        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif != nil)
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:04 12:00:00")
    }

    @Test
    func displayP3ToSRGBConversion() throws {
        let sourceURL = try createTestImage(utType: .heic, colorSpaceName: CGColorSpace.displayP3)
        let destURL = tempDir.appendingPathComponent("output_srgb.jpg")

        let converter = ImageConverter()
        let options = ImageConversionOptions(format: .jpg, quality: 0.9, convertP3ToSRGB: true)

        try converter.convert(from: sourceURL, to: destURL, options: options)

        guard let imageSource = CGImageSourceCreateWithURL(destURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            Issue.record("Failed to load output image")
            return
        }

        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
    }

    @Test
    func pngOutputOption() throws {
        let sourceURL = try createTestImage(utType: .heic)
        let destURL = tempDir.appendingPathComponent("output.png")

        let converter = ImageConverter()
        let options = ImageConversionOptions(format: .png)

        try converter.convert(from: sourceURL, to: destURL, options: options)

        #expect(FileManager.default.fileExists(atPath: destURL.path))

        guard let imageSource = CGImageSourceCreateWithURL(destURL as CFURL, nil) else {
            Issue.record("Failed to load png image source")
            return
        }

        let type = CGImageSourceGetType(imageSource) as String?
        #expect(type == UTType.png.identifier)
    }

    // MARK: - Task 5.3: GPS Stripping

    @Test
    func gpsStrippingWhenLocationDisabled() throws {
        let sourceURL = try createTestImage(utType: .heic, includeGPS: true)
        let destURL = tempDir.appendingPathComponent("output_no_gps.jpg")

        let converter = ImageConverter()
        let options = ImageConversionOptions(format: .jpg, includeLocation: false)

        try converter.convert(from: sourceURL, to: destURL, options: options)

        guard let imageSource = CGImageSourceCreateWithURL(destURL as CFURL, nil) else {
            Issue.record("Failed to load image source")
            return
        }

        let properties = (CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]) ?? [:]
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
    }

    @Test
    func gpsPreservedWhenLocationEnabled() throws {
        let sourceURL = try createTestImage(utType: .heic, includeGPS: true)
        let destURL = tempDir.appendingPathComponent("output_with_gps.jpg")

        let converter = ImageConverter()
        let options = ImageConversionOptions(format: .jpg, includeLocation: true)

        try converter.convert(from: sourceURL, to: destURL, options: options)

        guard let imageSource = CGImageSourceCreateWithURL(destURL as CFURL, nil) else {
            Issue.record("Failed to load image source")
            return
        }

        let properties = (CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]) ?? [:]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        #expect(gps != nil)
        #expect(gps?[kCGImagePropertyGPSLatitude] as? Double == 37.7749)
    }

    // MARK: - Task 5.4: Pass-through for JPEG / PNG / DNG

    @Test
    func rawDngPassesThroughUnmodified() throws {
        let rawContent = "RAW_DNG_MOCK_DATA".data(using: .utf8)!
        let sourceURL = tempDir.appendingPathComponent("photo.dng")
        try rawContent.write(to: sourceURL)

        let destURL = tempDir.appendingPathComponent("output.dng")
        let converter = ImageConverter()
        let options = ImageConversionOptions(format: .jpg)

        try converter.convert(from: sourceURL, to: destURL, options: options)

        #expect(FileManager.default.fileExists(atPath: destURL.path))
        let readData = try Data(contentsOf: destURL)
        #expect(readData == rawContent)
    }

    @Test
    func jpegPassesThroughWhenOptionsMatch() throws {
        let sourceURL = try createTestImage(utType: .jpeg, includeGPS: true)
        let destURL = tempDir.appendingPathComponent("output_passthrough.jpg")

        let converter = ImageConverter()
        let options = ImageConversionOptions(format: .jpg, includeLocation: true, convertP3ToSRGB: false)

        try converter.convert(from: sourceURL, to: destURL, options: options)

        #expect(FileManager.default.fileExists(atPath: destURL.path))
        let sourceSize = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? UInt64) ?? 0
        let destSize = (try? FileManager.default.attributesOfItem(atPath: destURL.path)[.size] as? UInt64) ?? 0
        #expect(sourceSize == destSize)
    }

    // MARK: - Location privacy (harden-privacy-and-delivery 2.3, 3.4)

    private func imageProperties(_ url: URL) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
        return (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
    }

    @Test(arguments: [UTType.heic, UTType.jpeg, UTType.png])
    func keepOriginalWithLocationOffRemovesGPSAndKeepsContent(type: UTType) throws {
        let sourceURL = try createTestImage(utType: type, includeGPS: true, orientation: 6)
        let destURL = tempDir.appendingPathComponent("keep_no_gps.\(type.preferredFilenameExtension ?? "bin")")

        try ImageConverter().convert(
            from: sourceURL, to: destURL, options: ImageConversionOptions(format: .keepOriginal, includeLocation: false)
        )

        let source = imageProperties(sourceURL)
        let output = imageProperties(destURL)
        #expect(source[kCGImagePropertyGPSDictionary] != nil)
        #expect(output[kCGImagePropertyGPSDictionary] == nil)
        #expect(output[kCGImagePropertyPixelWidth] as? Int == source[kCGImagePropertyPixelWidth] as? Int)
        #expect(output[kCGImagePropertyPixelHeight] as? Int == source[kCGImagePropertyPixelHeight] as? Int)
        // PNG has no EXIF orientation tag, so only check it where the format stores it.
        if type != .png { #expect(output[kCGImagePropertyOrientation] as? UInt32 == 6) }
        let exif = output[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:04 12:00:00")
        let outputSource = try #require(CGImageSourceCreateWithURL(destURL as CFURL, nil))
        #expect(CGImageSourceGetType(outputSource) as String? == type.identifier)
    }

    @Test
    func keepOriginalWithLocationOnIsByteIdentical() throws {
        let sourceURL = try createTestImage(utType: .heic, includeGPS: true)
        let destURL = tempDir.appendingPathComponent("keep_with_gps.heic")

        try ImageConverter().convert(
            from: sourceURL, to: destURL, options: ImageConversionOptions(format: .keepOriginal, includeLocation: true)
        )

        #expect(try Data(contentsOf: destURL) == Data(contentsOf: sourceURL))
    }

    @Test
    func keepOriginalWithLocationOffAndNoGPSIsByteIdentical() throws {
        let sourceURL = try createTestImage(utType: .heic, includeGPS: false)
        let destURL = tempDir.appendingPathComponent("keep_clean.heic")

        try ImageConverter().convert(
            from: sourceURL, to: destURL, options: ImageConversionOptions(format: .keepOriginal, includeLocation: false)
        )

        #expect(try Data(contentsOf: destURL) == Data(contentsOf: sourceURL))
    }

    @Test
    func rawWithoutGPSIsCopiedWhenLocationIsOff() throws {
        // A DNG-named file that ImageIO cannot read has no GPS to leak only if it is readable, so use a TIFF
        // payload (the DNG container) without a GPS dictionary.
        let tiff = try createTestImage(utType: .tiff, includeGPS: false)
        let sourceURL = tempDir.appendingPathComponent("clean.dng")
        try FileManager.default.copyItem(at: tiff, to: sourceURL)
        let destURL = tempDir.appendingPathComponent("clean_out.dng")

        try ImageConverter().convert(
            from: sourceURL, to: destURL, options: ImageConversionOptions(format: .jpg, includeLocation: false)
        )

        #expect(try Data(contentsOf: destURL) == Data(contentsOf: sourceURL))
    }

    @Test
    func rawWithGPSFailsClosedWhenLocationIsOff() throws {
        let tiff = try createTestImage(utType: .tiff, includeGPS: true)
        let sourceURL = tempDir.appendingPathComponent("geotagged.dng")
        try FileManager.default.copyItem(at: tiff, to: sourceURL)
        let destURL = tempDir.appendingPathComponent("geotagged_out.dng")

        #expect(throws: FormatConversionError.cannotRemoveLocation(sourceURL)) {
            try ImageConverter().convert(
                from: sourceURL, to: destURL, options: ImageConversionOptions(format: .jpg, includeLocation: false)
            )
        }
        #expect(!FileManager.default.fileExists(atPath: destURL.path))
    }

    @Test
    func rawWithGPSIsCopiedWhenLocationIsOn() throws {
        let tiff = try createTestImage(utType: .tiff, includeGPS: true)
        let sourceURL = tempDir.appendingPathComponent("geotagged_on.dng")
        try FileManager.default.copyItem(at: tiff, to: sourceURL)
        let destURL = tempDir.appendingPathComponent("geotagged_on_out.dng")

        try ImageConverter().convert(
            from: sourceURL, to: destURL, options: ImageConversionOptions(format: .jpg, includeLocation: true)
        )

        #expect(try Data(contentsOf: destURL) == Data(contentsOf: sourceURL))
    }

    @Test
    func unreadableFileFailsClosedWhenLocationIsOff() throws {
        let sourceURL = tempDir.appendingPathComponent("garbage.heic")
        try Data("not an image".utf8).write(to: sourceURL)
        let destURL = tempDir.appendingPathComponent("garbage_out.heic")

        #expect(throws: FormatConversionError.cannotRemoveLocation(sourceURL)) {
            try ImageConverter().convert(
                from: sourceURL, to: destURL, options: ImageConversionOptions(format: .keepOriginal, includeLocation: false)
            )
        }
    }

    private func createTestVideoWithLocation() async throws -> URL {
        let outputURL = tempDir.appendingPathComponent("geo_video_\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 120,
        ])
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
            kCVPixelBufferWidthKey as String: 160,
            kCVPixelBufferHeightKey as String: 120,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)

        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMutableMetadataItem {
            let metadataItem = AVMutableMetadataItem()
            metadataItem.identifier = identifier
            metadataItem.dataType = kCMMetadataBaseDataType_UTF8 as String
            metadataItem.value = value as NSString
            return metadataItem
        }
        writer.metadata = [
            item(.quickTimeMetadataLocationISO6709, "+37.7749-122.4194+015.000/"),
            item(.quickTimeMetadataCreationDate, "2026-12-04T12:00:00+0000"),
        ]
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32ARGB, attributes as CFDictionary, &pixelBuffer)
        let buffer = try #require(pixelBuffer)
        adaptor.append(buffer, withPresentationTime: .zero)
        adaptor.append(buffer, withPresentationTime: CMTime(value: 30, timescale: 30))
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
        return outputURL
    }

    private func metadataIdentifiers(_ url: URL) async -> [String] {
        let asset = AVURLAsset(url: url)
        var ids: [String] = []
        ids += ((try? await asset.load(.metadata)) ?? []).compactMap { $0.identifier?.rawValue }
        for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
            ids += ((try? await asset.loadMetadata(for: format)) ?? []).compactMap { $0.identifier?.rawValue }
        }
        return ids
    }

    @Test
    func mp4ConversionWithLocationOffRemovesLocationAndKeepsH264() async throws {
        let sourceURL = try await createTestVideoWithLocation()
        let destURL = tempDir.appendingPathComponent("geo_off.mp4")
        #expect(await VideoConverter.hasLocationMetadata(asset: AVURLAsset(url: sourceURL)))

        try await VideoConverter().convert(
            from: sourceURL, to: destURL, options: VideoConversionOptions(format: .mp4, includeLocation: false), progressHandler: nil
        )

        #expect(!(await VideoConverter.hasLocationMetadata(asset: AVURLAsset(url: destURL))))
        #expect(await VideoConverter.isH264AndAAC(asset: AVURLAsset(url: destURL)))
        let tracks = try await AVURLAsset(url: destURL).loadTracks(withMediaType: .video)
        #expect(!tracks.isEmpty)
    }

    @Test
    func mp4ConversionWithLocationOnKeepsLocation() async throws {
        let sourceURL = try await createTestVideoWithLocation()
        let destURL = tempDir.appendingPathComponent("geo_on.mp4")

        try await VideoConverter().convert(
            from: sourceURL, to: destURL, options: VideoConversionOptions(format: .mp4, includeLocation: true), progressHandler: nil
        )

        #expect(await VideoConverter.hasLocationMetadata(asset: AVURLAsset(url: destURL)))
    }

    @Test
    func keepOriginalVideoWithLocationOffRemovesLocationAndKeepsQuickTime() async throws {
        let sourceURL = try await createTestVideoWithLocation()
        let destURL = tempDir.appendingPathComponent("geo_keep_off.mov")

        try await VideoConverter().convert(
            from: sourceURL, to: destURL, options: VideoConversionOptions(format: .keepOriginal, includeLocation: false), progressHandler: nil
        )

        #expect(!(await VideoConverter.hasLocationMetadata(asset: AVURLAsset(url: destURL))))
        let ids = await metadataIdentifiers(destURL)
        #expect(ids.contains { $0.contains("creationdate") })
        #expect(!(try Data(contentsOf: destURL) == Data(contentsOf: sourceURL)))
    }

    @Test
    func keepOriginalVideoWithLocationOnIsByteIdentical() async throws {
        let sourceURL = try await createTestVideoWithLocation()
        let destURL = tempDir.appendingPathComponent("geo_keep_on.mov")

        try await VideoConverter().convert(
            from: sourceURL, to: destURL, options: VideoConversionOptions(format: .keepOriginal, includeLocation: true), progressHandler: nil
        )

        #expect(try Data(contentsOf: destURL) == Data(contentsOf: sourceURL))
    }

    // MARK: - Task 5.5: Video Remux and Transcode

    @Test
    func videoRemuxAndTranscode() async throws {
        let sourceURL = try await createTestVideo(codec: .h264)
        let destURL = tempDir.appendingPathComponent("output.mp4")

        let converter = VideoConverter()
        let progressBox = ProgressBox()

        try await converter.convert(
            from: sourceURL,
            to: destURL,
            options: VideoConversionOptions(format: .mp4),
            progressHandler: { p in
                progressBox.append(p)
            }
        )

        #expect(FileManager.default.fileExists(atPath: destURL.path))
        let values = progressBox.values
        #expect(!values.isEmpty)
        #expect(values.last == 1.0)

        let asset = AVURLAsset(url: destURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        #expect(!videoTracks.isEmpty)
    }

    @Test
    func hdrVideoTranscode() async throws {
        let sourceURL = try await createTestVideo(codec: .hevc, isHDR: true)
        let destURL = tempDir.appendingPathComponent("output_hdr.mp4")

        let converter = VideoConverter()
        try await converter.convert(
            from: sourceURL,
            to: destURL,
            options: VideoConversionOptions(format: .mp4)
        )

        #expect(FileManager.default.fileExists(atPath: destURL.path))
        let asset = AVURLAsset(url: destURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        #expect(!videoTracks.isEmpty)
    }

    // MARK: - Task 5.6: Live Photo & Edited vs Original Resource Selection

    @Test
    func resourceSelectorPrefersEditedResource() {
        let selector = ResourceSelector()
        let asset = FakePhotoAsset(localIdentifier: "A1", mediaType: .image)
        let resources = [
            FakePhotoAssetResource(type: .photo, originalFilename: "IMG_0001.HEIC", assetLocalIdentifier: "A1"),
            FakePhotoAssetResource(type: .fullSizePhoto, originalFilename: "IMG_0001_E.HEIC", assetLocalIdentifier: "A1")
        ]

        let plan = selector.plan(for: asset, resources: resources, options: ExportOptions())
        #expect(plan != nil)
        #expect(plan?.primary.resource.originalFilename == "IMG_0001_E.HEIC")
        #expect(plan?.primary.isEdited == true)
        #expect(plan?.pairedVideo == nil)
    }

    @Test
    func resourceSelectorHandlesLivePhotoStillOnlyAndStillPlusVideo() {
        let selector = ResourceSelector()
        let asset = FakePhotoAsset(localIdentifier: "LP1", mediaType: .image)
        let resources = [
            FakePhotoAssetResource(type: .photo, originalFilename: "IMG_0002.HEIC", assetLocalIdentifier: "LP1"),
            FakePhotoAssetResource(type: .pairedVideo, originalFilename: "IMG_0002.MOV", assetLocalIdentifier: "LP1")
        ]

        let stillOnlyPlan = selector.plan(
            for: asset,
            resources: resources,
            options: ExportOptions(livePhotoHandling: .stillOnly)
        )
        #expect(stillOnlyPlan?.isLivePhoto == true)
        #expect(stillOnlyPlan?.primary.resource.originalFilename == "IMG_0002.HEIC")
        #expect(stillOnlyPlan?.pairedVideo == nil)

        let stillPlusVideoPlan = selector.plan(
            for: asset,
            resources: resources,
            options: ExportOptions(livePhotoHandling: .stillPlusVideo)
        )
        #expect(stillPlusVideoPlan?.isLivePhoto == true)
        #expect(stillPlusVideoPlan?.primary.resource.originalFilename == "IMG_0002.HEIC")
        #expect(stillPlusVideoPlan?.pairedVideo?.resource.originalFilename == "IMG_0002.MOV")
        #expect(stillPlusVideoPlan?.pairedVideo?.role == .livePhotoPairedVideo)
    }

    @Test
    func resourceSelectorTargetExtensions() {
        let selector = ResourceSelector()
        let photoRes = SelectedResource(
            resource: FakePhotoAssetResource(type: .photo, originalFilename: "IMG_1.HEIC", assetLocalIdentifier: "1"),
            role: .primaryPhoto
        )
        let rawRes = SelectedResource(
            resource: FakePhotoAssetResource(type: .photo, originalFilename: "IMG_2.DNG", assetLocalIdentifier: "2"),
            role: .primaryPhoto
        )
        let videoRes = SelectedResource(
            resource: FakePhotoAssetResource(type: .video, originalFilename: "IMG_3.MOV", assetLocalIdentifier: "3"),
            role: .primaryVideo
        )

        #expect(selector.targetExtension(for: photoRes, options: ExportOptions(photoFormat: .jpg)) == "JPG")
        #expect(selector.targetExtension(for: photoRes, options: ExportOptions(photoFormat: .png)) == "PNG")
        #expect(selector.targetExtension(for: photoRes, options: ExportOptions(photoFormat: .keepOriginal)) == "HEIC")

        #expect(selector.targetExtension(for: rawRes, options: ExportOptions(photoFormat: .jpg)) == "DNG")

        #expect(selector.targetExtension(for: videoRes, options: ExportOptions(videoFormat: .mp4)) == "MP4")
        #expect(selector.targetExtension(for: videoRes, options: ExportOptions(videoFormat: .keepOriginal)) == "MOV")
    }

    // MARK: - Task 5.7: Keep Original Option

    @Test
    func keepOriginalPhotoOption() throws {
        let sourceURL = try createTestImage(utType: .heic)
        let destURL = tempDir.appendingPathComponent("output_original.heic")

        let converter = ImageConverter()
        let options = ImageConversionOptions(format: .keepOriginal)

        try converter.convert(from: sourceURL, to: destURL, options: options)

        #expect(FileManager.default.fileExists(atPath: destURL.path))
        let sourceData = try Data(contentsOf: sourceURL)
        let destData = try Data(contentsOf: destURL)
        #expect(sourceData == destData)
    }

    @Test
    func keepOriginalVideoOption() async throws {
        let sourceURL = try await createTestVideo(codec: .h264)
        let destURL = tempDir.appendingPathComponent("output_original.mov")

        let converter = VideoConverter()
        let options = VideoConversionOptions(format: .keepOriginal)

        try await converter.convert(from: sourceURL, to: destURL, options: options)

        #expect(FileManager.default.fileExists(atPath: destURL.path))
        let sourceData = try Data(contentsOf: sourceURL)
        let destData = try Data(contentsOf: destURL)
        #expect(sourceData == destData)
    }
}
