import Foundation
import Testing
@testable import ExportCore

@Suite struct ModelTests {
    
    // MARK: - Codable Tests
    
    @Test func exportOptionsCodable() throws {
        let options = ExportOptions(
            photoFormat: .png,
            videoFormat: .keepOriginal,
            includeLocation: false,
            livePhotoHandling: .stillPlusVideo,
            maxPartSize: 5_000_000_000
        )
        
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(options)
        
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(ExportOptions.self, from: data)
        
        #expect(decoded == options)
        #expect(decoded.photoFormat == .png)
        #expect(decoded.videoFormat == .keepOriginal)
        #expect(decoded.includeLocation == false)
        #expect(decoded.livePhotoHandling == .stillPlusVideo)
        #expect(decoded.maxPartSize == 5_000_000_000)
    }
    
    @Test func exportJobAndAssetStateCodable() throws {
        let options = ExportOptions()
        let asset1 = AssetJob(id: "asset_1", state: .waiting, creationDate: Date())
        let asset2 = AssetJob(id: "asset_2", state: .downloading(progress: 0.45), creationDate: Date())
        let asset3 = AssetJob(id: "asset_3", state: .converting, creationDate: Date())
        let asset4 = AssetJob(id: "asset_4", state: .packaging, creationDate: Date())
        let asset5 = AssetJob(id: "asset_5", state: .done, actualSize: 1024, entryName: "test.jpg", creationDate: Date())
        let asset6 = AssetJob(id: "asset_6", state: .failed(reason: "Network timeout"), creationDate: Date(), retryCount: 3)
        let asset7 = AssetJob(id: "asset_7", state: .skipped, creationDate: Date())
        
        let job = ExportJob(
            options: options,
            assets: [asset1, asset2, asset3, asset4, asset5, asset6, asset7],
            parts: ["export-001.zip"]
        )
        
        let encoder = JSONEncoder()
        let data = try encoder.encode(job)
        
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(ExportJob.self, from: data)
        
        #expect(decoded.id == job.id)
        #expect(decoded.assets.count == 7)
        
        #expect(decoded.assets[0].state == .waiting)
        
        if case .downloading(let progress) = decoded.assets[1].state {
            #expect(progress == 0.45)
        } else {
            Issue.record("Expected state to be downloading")
        }
        
        #expect(decoded.assets[2].state == .converting)
        #expect(decoded.assets[3].state == .packaging)
        
        #expect(decoded.assets[4].state == .done)
        #expect(decoded.assets[4].actualSize == 1024)
        #expect(decoded.assets[4].entryName == "test.jpg")
        
        if case .failed(let reason) = decoded.assets[5].state {
            #expect(reason == "Network timeout")
        } else {
            Issue.record("Expected state to be failed")
        }
        #expect(decoded.assets[5].retryCount == 3)
        
        #expect(decoded.assets[6].state == .skipped)
        #expect(decoded.parts == ["export-001.zip"])
    }
    
    // MARK: - Fake Photo Library / Resource Manager Tests
    
    @Test func fakePhotoLibraryFetch() throws {
        let fakeLibrary = FakePhotoLibrary()
        
        let assetId = "test_photo_1"
        let fakeAsset = FakePhotoAsset(localIdentifier: assetId)
        fakeLibrary.mockAssets[assetId] = fakeAsset
        
        let fakeResource = FakePhotoAssetResource(
            type: .photo,
            originalFilename: "IMG_1234.HEIC",
            assetLocalIdentifier: assetId,
            estimatedFileSize: 2_500_000,
            isLocallyAvailable: false
        )
        fakeLibrary.mockResources[assetId] = [fakeResource]
        
        // Test asset fetching
        let fetchedAssets = fakeLibrary.fetchAssets(withLocalIdentifiers: [assetId])
        #expect(fetchedAssets.count == 1)
        #expect(fetchedAssets[0].localIdentifier == assetId)
        
        // Test resource fetching
        let fetchedResources = fakeLibrary.fetchAssetResources(for: fetchedAssets[0])
        #expect(fetchedResources.count == 1)
        #expect(fetchedResources[0].originalFilename == "IMG_1234.HEIC")
        #expect(fetchedResources[0].estimatedFileSize == 2_500_000)
        #expect(fetchedResources[0].isLocallyAvailable == false)
    }
    
    @Test func fakePhotoAssetResourceManagerStreaming() async throws {
        let resourceManager = FakePhotoAssetResourceManager()
        let resource = FakePhotoAssetResource(type: .photo, originalFilename: "test.png", assetLocalIdentifier: "asset1")
        
        let mockContent = Data("This is custom mock data content for testing".utf8)
        resourceManager.mockData["test.png"] = mockContent
        
        var receivedData = Data()
        let dataReceivedExpectation = SyncAccumulator()
        
        let reqID = resourceManager.requestData(
            for: resource,
            options: nil,
            dataReceivedHandler: { chunk in
                Task {
                    await dataReceivedExpectation.append(chunk)
                }
            },
            completionHandler: { error in
                #expect(error == nil)
                Task {
                    await dataReceivedExpectation.complete()
                }
            }
        )
        
        #expect(reqID > 0)
        
        try await dataReceivedExpectation.waitForCompletion()
        receivedData = await dataReceivedExpectation.data
        #expect(receivedData == mockContent)
    }
    
    @Test func fakePhotoAssetResourceManagerCancellation() async throws {
        let resourceManager = FakePhotoAssetResourceManager()
        resourceManager.delay = 0.5 // Add some delay to allow cancellation
        let resource = FakePhotoAssetResource(type: .photo, originalFilename: "test.png", assetLocalIdentifier: "asset1")
        
        let completionExpectation = SyncAccumulator()
        
        let reqID = resourceManager.requestData(
            for: resource,
            options: nil,
            dataReceivedHandler: { _ in },
            completionHandler: { error in
                #expect(error != nil)
                Task {
                    await completionExpectation.complete()
                }
            }
        )
        
        // Cancel the request immediately
        resourceManager.cancelDataRequest(reqID)
        
        try await completionExpectation.waitForCompletion()
    }
}

// MARK: - Test Helper for Async Concurrency

private actor SyncAccumulator {
    var data = Data()
    var isCompleted = false
    private var continuation: CheckedContinuation<Void, Error>?
    
    func append(_ chunk: Data) {
        data.append(chunk)
    }
    
    func complete() {
        isCompleted = true
        continuation?.resume()
        continuation = nil
    }
    
    func waitForCompletion() async throws {
        if isCompleted { return }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
        }
    }
}
