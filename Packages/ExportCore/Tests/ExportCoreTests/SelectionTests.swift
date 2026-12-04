import Foundation
import Photos
import Testing
@testable import ExportCore

@Suite struct SelectionTests {

    // MARK: - Helpers

    private func library(
        _ items: [(id: String, type: PHAssetMediaType, resources: [FakePhotoAssetResource])]
    ) -> FakePhotoLibrary {
        let lib = FakePhotoLibrary()
        for item in items {
            lib.mockAssets[item.id] = FakePhotoAsset(localIdentifier: item.id, mediaType: item.type)
            lib.mockResources[item.id] = item.resources
        }
        return lib
    }

    private func res(
        _ id: String, _ type: PHAssetResourceType, size: UInt64, local: Bool = true
    ) -> FakePhotoAssetResource {
        FakePhotoAssetResource(
            type: type, originalFilename: "\(id).x", assetLocalIdentifier: id,
            estimatedFileSize: size, isLocallyAvailable: local
        )
    }

    // MARK: - Authorization

    @Test func libraryAccessMapping() {
        #expect(LibraryAccess(.notDetermined) == .notDetermined)
        #expect(LibraryAccess(.authorized) == .full)
        #expect(LibraryAccess(.limited) == .limited)
        #expect(LibraryAccess(.denied) == .denied)
        #expect(LibraryAccess(.restricted) == .restricted)
        #expect(LibraryAccess.full.canBrowse)
        #expect(LibraryAccess.limited.canBrowse)
        #expect(!LibraryAccess.denied.canBrowse)
        #expect(!LibraryAccess.restricted.canBrowse)
        #expect(!LibraryAccess.notDetermined.canBrowse)
    }

    // MARK: - Date range

    @Test func dateRangeIsInclusiveOfBothDays() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let from = cal.date(from: DateComponents(year: 2024, month: 3, day: 10, hour: 15))!
        let to = cal.date(from: DateComponents(year: 2024, month: 3, day: 12, hour: 8))!
        let range = DateRange(from: from, to: to, calendar: cal)

        #expect(range.contains(cal.date(from: DateComponents(year: 2024, month: 3, day: 10, hour: 0, minute: 0))!))
        #expect(range.contains(cal.date(from: DateComponents(year: 2024, month: 3, day: 12, hour: 23, minute: 59))!))
        #expect(!range.contains(cal.date(from: DateComponents(year: 2024, month: 3, day: 9, hour: 23, minute: 59))!))
        #expect(!range.contains(cal.date(from: DateComponents(year: 2024, month: 3, day: 13, hour: 0, minute: 0))!))
    }

    @Test func dateRangeSwapsReversedDates() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let a = cal.date(from: DateComponents(year: 2024, month: 1, day: 1))!
        let b = cal.date(from: DateComponents(year: 2024, month: 1, day: 5))!
        #expect(DateRange(from: b, to: a, calendar: cal) == DateRange(from: a, to: b, calendar: cal))
    }

    @Test func fetchPredicateMatchesMediaTypeAndDate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let day = cal.date(from: DateComponents(year: 2024, month: 5, day: 5, hour: 12))!
        let criteria = SelectionCriteria(mediaFilter: .photos, dateRange: DateRange(from: day, to: day, calendar: cal))
        let predicate = criteria.fetchPredicate()

        let photoInRange: [String: Any] = ["mediaType": PHAssetMediaType.image.rawValue, "creationDate": day]
        let videoInRange: [String: Any] = ["mediaType": PHAssetMediaType.video.rawValue, "creationDate": day]
        let photoOutOfRange: [String: Any] = [
            "mediaType": PHAssetMediaType.image.rawValue,
            "creationDate": day.addingTimeInterval(2 * 86_400),
        ]
        #expect(predicate.evaluate(with: photoInRange))
        #expect(!predicate.evaluate(with: videoInRange))
        #expect(!predicate.evaluate(with: photoOutOfRange))
    }

    // MARK: - Estimate

    @Test func estimateSumsSizesAndCountsICloudOnly() async throws {
        let lib = library([
            ("p1", .image, [res("p1", .photo, size: 3_000_000)]),
            ("p2", .image, [res("p2", .photo, size: 2_000_000, local: false)]),
            ("v1", .video, [res("v1", .video, size: 50_000_000, local: false)]),
        ])
        let estimate = try await SelectionEstimator(library: lib)
            .estimate(identifiers: ["p1", "p2", "v1"], options: ExportOptions())

        #expect(estimate.count == 3)
        #expect(estimate.photoBytes == 5_000_000)
        #expect(estimate.videoBytes == 50_000_000)
        #expect(estimate.estimatedBytes == 55_000_000)
        #expect(estimate.iCloudOnlyCount == 2)
        #expect(!estimate.isApproximate)
    }

    @Test func estimatePrefersEditedResource() async throws {
        let lib = library([
            ("p1", .image, [res("p1", .photo, size: 3_000_000), res("p1", .fullSizePhoto, size: 4_000_000)]),
        ])
        let estimate = try await SelectionEstimator(library: lib).estimate(identifiers: ["p1"], options: ExportOptions())
        #expect(estimate.photoBytes == 4_000_000)
    }

    @Test func estimateUnknownSizeIsApproximateButCounted() async throws {
        let lib = library([
            ("p1", .image, [res("p1", .photo, size: 0)]),
            ("p2", .image, [res("p2", .photo, size: 1_000_000)]),
        ])
        let estimate = try await SelectionEstimator(library: lib)
            .estimate(identifiers: ["p1", "p2"], options: ExportOptions())
        #expect(estimate.count == 2)
        #expect(estimate.photoBytes == 1_000_000)
        #expect(estimate.isApproximate)
    }

    @Test func estimateMissingAssetIsApproximate() async throws {
        let lib = library([("p1", .image, [res("p1", .photo, size: 1_000_000)])])
        let estimate = try await SelectionEstimator(library: lib)
            .estimate(identifiers: ["p1", "gone"], options: ExportOptions())
        #expect(estimate.count == 2)
        #expect(estimate.isApproximate)
    }

    @Test func estimateIncludesLivePhotoVideoOnlyWhenRequested() async throws {
        let lib = library([
            ("l1", .image, [
                res("l1", .photo, size: 3_000_000),
                res("l1", .pairedVideo, size: 8_000_000, local: false),
            ]),
        ])
        let estimator = SelectionEstimator(library: lib)

        let still = try await estimator.estimate(identifiers: ["l1"], options: ExportOptions(livePhotoHandling: .stillOnly))
        #expect(still.estimatedBytes == 3_000_000)
        #expect(still.iCloudOnlyCount == 0)

        let both = try await estimator.estimate(identifiers: ["l1"], options: ExportOptions(livePhotoHandling: .stillPlusVideo))
        #expect(both.photoBytes == 3_000_000)
        #expect(both.videoBytes == 8_000_000)
        #expect(both.iCloudOnlyCount == 1)
    }

    @Test func estimateEmptySelection() async throws {
        let estimate = try await SelectionEstimator(library: FakePhotoLibrary())
            .estimate(identifiers: [], options: ExportOptions())
        #expect(estimate == .empty)
    }

    @Test func estimateProcessesMoreThanOneChunk() async throws {
        var items: [(id: String, type: PHAssetMediaType, resources: [FakePhotoAssetResource])] = []
        for i in 0..<450 { items.append(("a\(i)", .image, [res("a\(i)", .photo, size: 1_000)])) }
        let ids = items.map(\.id)
        let estimate = try await SelectionEstimator(library: library(items)).estimate(identifiers: ids, options: ExportOptions())
        #expect(estimate.count == 450)
        #expect(estimate.photoBytes == 450_000)
    }

    // MARK: - Storage check

    @Test func requiredBytesAppliesTranscodeFactorToVideoOnly() {
        let estimate = SelectionEstimate(count: 2, photoBytes: 1_000, videoBytes: 2_000, iCloudOnlyCount: 0, isApproximate: false)
        #expect(StorageCheck.requiredBytes(for: estimate, options: ExportOptions(videoFormat: .mp4)) == 4_000)
        #expect(StorageCheck.requiredBytes(for: estimate, options: ExportOptions(videoFormat: .keepOriginal)) == 3_000)
    }

    @Test func storageSufficientWithMargin() {
        let estimate = SelectionEstimate(count: 1, photoBytes: 1_000_000_000, videoBytes: 0, iCloudOnlyCount: 0, isApproximate: false)
        // required 1.0 GB, margin max(10% = 100 MB, 256 MB) = 256 MB
        let ok = StorageCheck.evaluate(estimate: estimate, options: ExportOptions(), availableBytes: 1_256_000_000)
        #expect(ok == .sufficient)
    }

    @Test func storageInsufficientReportsShortfall() {
        let estimate = SelectionEstimate(count: 1, photoBytes: 1_000_000_000, videoBytes: 0, iCloudOnlyCount: 0, isApproximate: false)
        let result = StorageCheck.evaluate(estimate: estimate, options: ExportOptions(), availableBytes: 1_000_000_000)
        #expect(result == .insufficient(shortBy: 256_000_000))
    }

    @Test func storageMarginScalesForLargeSelections() {
        let estimate = SelectionEstimate(count: 1, photoBytes: 10_000_000_000, videoBytes: 0, iCloudOnlyCount: 0, isApproximate: false)
        // 10 GB + 10% = 11 GB
        #expect(StorageCheck.evaluate(estimate: estimate, options: ExportOptions(), availableBytes: 11_000_000_000) == .sufficient)
        #expect(StorageCheck.evaluate(estimate: estimate, options: ExportOptions(), availableBytes: 10_999_999_999) == .insufficient(shortBy: 1))
    }

    @Test func availableBytesIsReadable() {
        #expect(StorageCheck.availableBytes() != nil)
    }

    // MARK: - Options persistence

    @Test func optionsStoreDefaultsThenPersists() throws {
        let suite = "ExportOptionsStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ExportOptionsStore(defaults: defaults)

        let initial = store.load()
        #expect(initial == ExportOptions())
        #expect(initial.photoFormat == .jpg)
        #expect(initial.videoFormat == .mp4)
        #expect(initial.includeLocation)
        #expect(initial.livePhotoHandling == .stillOnly)
        #expect(initial.maxPartSize == 2_000_000_000)

        let changed = ExportOptions(photoFormat: .png, videoFormat: .keepOriginal, includeLocation: false,
                                    livePhotoHandling: .stillPlusVideo, maxPartSize: 500_000_000)
        store.save(changed)
        #expect(ExportOptionsStore(defaults: defaults).load() == changed)
    }

    @Test func optionsStoreIgnoresCorruptData() throws {
        let suite = "ExportOptionsStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: "exportOptions.v1")
        #expect(ExportOptionsStore(defaults: defaults).load() == ExportOptions())
    }
}
