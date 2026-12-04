import Foundation
@preconcurrency import Photos

// MARK: - Protocols

public protocol PhotoAssetProtocol: Sendable {
    var localIdentifier: String { get }
    var mediaType: PHAssetMediaType { get }
    var creationDate: Date? { get }
    var pixelWidth: Int { get }
    var pixelHeight: Int { get }
    var duration: TimeInterval { get }
}

public protocol PhotoAssetResourceProtocol: Sendable {
    var type: PHAssetResourceType { get }
    var originalFilename: String { get }
    var assetLocalIdentifier: String { get }
    var estimatedFileSize: UInt64 { get }
    var isLocallyAvailable: Bool { get }
}

public protocol PhotoAssetResourceManagerProtocol: Sendable {
    @discardableResult
    func requestData(
        for resource: PhotoAssetResourceProtocol,
        options: PHAssetResourceRequestOptions?,
        dataReceivedHandler: @escaping @Sendable (Data) -> Void,
        completionHandler: @escaping @Sendable (Error?) -> Void
    ) -> Int32

    func cancelDataRequest(_ requestID: Int32)
}

public protocol PhotoLibraryProtocol: Sendable {
    func authorizationStatus() -> PHAuthorizationStatus
    func requestAuthorization(for accessLevel: PHAccessLevel) async -> PHAuthorizationStatus
    func fetchAssets(withLocalIdentifiers identifiers: [String]) -> [PhotoAssetProtocol]
    func fetchAssetResources(for asset: PhotoAssetProtocol) -> [PhotoAssetResourceProtocol]
}

// MARK: - Production Wrappers

public struct PHPhotoAsset: PhotoAssetProtocol, @unchecked Sendable {
    public let asset: PHAsset

    public var localIdentifier: String { asset.localIdentifier }
    public var mediaType: PHAssetMediaType { asset.mediaType }
    public var creationDate: Date? { asset.creationDate }
    public var pixelWidth: Int { asset.pixelWidth }
    public var pixelHeight: Int { asset.pixelHeight }
    public var duration: TimeInterval { asset.duration }

    public init(asset: PHAsset) {
        self.asset = asset
    }
}

public struct PHPhotoAssetResource: PhotoAssetResourceProtocol, @unchecked Sendable {
    public let resource: PHAssetResource

    public var type: PHAssetResourceType { resource.type }
    public var originalFilename: String { resource.originalFilename }
    public var assetLocalIdentifier: String { resource.assetLocalIdentifier }

    public var estimatedFileSize: UInt64 {
        if let sizeNum = resource.value(forKey: "fileSize") as? NSNumber {
            return sizeNum.uint64Value
        }
        return 0
    }

    public var isLocallyAvailable: Bool {
        if let localNum = resource.value(forKey: "locallyAvailable") as? NSNumber {
            return localNum.boolValue
        }
        return true
    }

    public init(resource: PHAssetResource) {
        self.resource = resource
    }
}

public final class PHPhotoAssetResourceManager: PhotoAssetResourceManagerProtocol, @unchecked Sendable {
    public static let shared = PHPhotoAssetResourceManager()
    private let manager = PHAssetResourceManager.default()

    public init() {}

    @discardableResult
    public func requestData(
        for resource: PhotoAssetResourceProtocol,
        options: PHAssetResourceRequestOptions?,
        dataReceivedHandler: @escaping @Sendable (Data) -> Void,
        completionHandler: @escaping @Sendable (Error?) -> Void
    ) -> Int32 {
        guard let phResource = resource as? PHPhotoAssetResource else {
            completionHandler(NSError(domain: "PHPhotoAssetResourceManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid resource type"]))
            return 0
        }
        return manager.requestData(
            for: phResource.resource,
            options: options,
            dataReceivedHandler: dataReceivedHandler,
            completionHandler: completionHandler
        )
    }

    public func cancelDataRequest(_ requestID: Int32) {
        manager.cancelDataRequest(requestID)
    }
}

public final class PHPhotoLibraryWrapper: PhotoLibraryProtocol, @unchecked Sendable {
    public static let shared = PHPhotoLibraryWrapper()

    public init() {}

    public func authorizationStatus() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    public func requestAuthorization(for accessLevel: PHAccessLevel) async -> PHAuthorizationStatus {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: accessLevel) { status in
                continuation.resume(returning: status)
            }
        }
    }

    public func fetchAssets(withLocalIdentifiers identifiers: [String]) -> [PhotoAssetProtocol] {
        let options = PHFetchOptions()
        let result = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: options)
        var assets: [PhotoAssetProtocol] = []
        result.enumerateObjects { asset, _, _ in
            assets.append(PHPhotoAsset(asset: asset))
        }
        return assets
    }

    public func fetchAssetResources(for asset: PhotoAssetProtocol) -> [PhotoAssetResourceProtocol] {
        guard let phAsset = asset as? PHPhotoAsset else {
            return []
        }
        let resources = PHAssetResource.assetResources(for: phAsset.asset)
        return resources.map { PHPhotoAssetResource(resource: $0) }
    }
}

// MARK: - Test / Preview Fakes

public struct FakePhotoAsset: PhotoAssetProtocol {
    public var localIdentifier: String
    public var mediaType: PHAssetMediaType
    public var creationDate: Date?
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var duration: TimeInterval

    public init(
        localIdentifier: String,
        mediaType: PHAssetMediaType = .image,
        creationDate: Date? = Date(),
        pixelWidth: Int = 3000,
        pixelHeight: Int = 2000,
        duration: TimeInterval = 0
    ) {
        self.localIdentifier = localIdentifier
        self.mediaType = mediaType
        self.creationDate = creationDate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.duration = duration
    }
}

public struct FakePhotoAssetResource: PhotoAssetResourceProtocol {
    public var type: PHAssetResourceType
    public var originalFilename: String
    public var assetLocalIdentifier: String
    public var estimatedFileSize: UInt64
    public var isLocallyAvailable: Bool

    public init(
        type: PHAssetResourceType,
        originalFilename: String,
        assetLocalIdentifier: String,
        estimatedFileSize: UInt64 = 1_000_000,
        isLocallyAvailable: Bool = true
    ) {
        self.type = type
        self.originalFilename = originalFilename
        self.assetLocalIdentifier = assetLocalIdentifier
        self.estimatedFileSize = estimatedFileSize
        self.isLocallyAvailable = isLocallyAvailable
    }
}

public final class FakePhotoAssetResourceManager: PhotoAssetResourceManagerProtocol, @unchecked Sendable {
    public var delay: TimeInterval = 0.0
    public var shouldStall = false
    public var shouldFail = false
    public var mockData: [String: Data] = [:]
    
    private let queue = DispatchQueue(label: "FakePhotoAssetResourceManager.queue")
    private var activeRequests: [Int32: Task<Void, Error>] = [:]
    private var nextRequestID: Int32 = 1

    public init() {}

    @discardableResult
    public func requestData(
        for resource: PhotoAssetResourceProtocol,
        options: PHAssetResourceRequestOptions?,
        dataReceivedHandler: @escaping @Sendable (Data) -> Void,
        completionHandler: @escaping @Sendable (Error?) -> Void
    ) -> Int32 {
        let requestID = queue.sync {
            let rid = nextRequestID
            nextRequestID += 1
            return rid
        }

        let task = Task {
            if delay > 0 {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }

            if shouldStall {
                while true {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                }
            }

            if shouldFail {
                throw NSError(domain: "FakePhotoAssetResourceManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Simulated error"])
            }

            let data = mockData[resource.originalFilename] ?? Data("Fake data content for \(resource.originalFilename)".utf8)
            
            let chunkSize = 64 * 1024
            var offset = 0
            while offset < data.count {
                try Task.checkCancellation()
                let end = min(offset + chunkSize, data.count)
                let chunk = data.subdata(in: offset..<end)
                dataReceivedHandler(chunk)
                offset = end
                
                if delay > 0 {
                    try await Task.sleep(nanoseconds: UInt64(0.01 * 1_000_000_000))
                }
            }

            completionHandler(nil)
        }

        queue.sync {
            activeRequests[requestID] = task
        }

        Task {
            do {
                _ = try await task.value
            } catch is CancellationError {
                completionHandler(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: [NSLocalizedDescriptionKey: "Request cancelled"]))
            } catch {
                completionHandler(error)
            }
            
            self.queue.sync {
                _ = self.activeRequests.removeValue(forKey: requestID)
            }
        }

        return requestID
    }

    public func cancelDataRequest(_ requestID: Int32) {
        let task = queue.sync {
            activeRequests[requestID]
        }
        task?.cancel()
    }
}

public final class FakePhotoLibrary: PhotoLibraryProtocol, @unchecked Sendable {
    public var mockAuthStatus: PHAuthorizationStatus = .authorized
    public var mockAssets: [String: FakePhotoAsset] = [:]
    public var mockResources: [String: [FakePhotoAssetResource]] = [:]

    public init() {}

    public func authorizationStatus() -> PHAuthorizationStatus {
        mockAuthStatus
    }

    public func requestAuthorization(for accessLevel: PHAccessLevel) async -> PHAuthorizationStatus {
        mockAuthStatus
    }

    public func fetchAssets(withLocalIdentifiers identifiers: [String]) -> [PhotoAssetProtocol] {
        identifiers.compactMap { mockAssets[$0] }
    }

    public func fetchAssetResources(for asset: PhotoAssetProtocol) -> [PhotoAssetResourceProtocol] {
        mockResources[asset.localIdentifier] ?? []
    }
}
