import Foundation

public enum AssetState: Codable, Equatable, Sendable {
    case waiting
    case downloading(progress: Double)
    case converting
    case packaging
    case done
    case failed(reason: String)
    case skipped

    /// A state the queue will not leave without an explicit user action (retry failed).
    public var isTerminal: Bool {
        switch self {
        case .done, .failed, .skipped: true
        case .waiting, .downloading, .converting, .packaging: false
        }
    }
}

public struct AssetJob: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var state: AssetState
    public var estimatedSize: UInt64?
    public var actualSize: UInt64?
    public var entryName: String?
    /// Zip entry name of the Live Photo video, when exported next to the still.
    public var pairedEntryName: String?
    public let creationDate: Date
    /// Download attempts started for the current run of this asset (1-based, 0 = none yet).
    public var retryCount: Int
    /// 1-based index of the zip part holding this asset's (last) entry once it is done.
    public var partIndex: Int?
    /// Original file name, for lists such as the failed items.
    public var displayName: String?

    public init(
        id: String,
        state: AssetState = .waiting,
        estimatedSize: UInt64? = nil,
        actualSize: UInt64? = nil,
        entryName: String? = nil,
        pairedEntryName: String? = nil,
        creationDate: Date,
        retryCount: Int = 0,
        partIndex: Int? = nil,
        displayName: String? = nil
    ) {
        self.id = id
        self.state = state
        self.estimatedSize = estimatedSize
        self.actualSize = actualSize
        self.entryName = entryName
        self.pairedEntryName = pairedEntryName
        self.creationDate = creationDate
        self.retryCount = retryCount
        self.partIndex = partIndex
        self.displayName = displayName
    }
}

public struct ExportJob: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var options: ExportOptions
    public var assets: [AssetJob]
    /// File names of finalized zip parts, in order.
    public var parts: [String]
    /// Parts are named `<partBaseName>-001.zip`, `<partBaseName>-002.zip`, ...
    public var partBaseName: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        options: ExportOptions,
        assets: [AssetJob],
        parts: [String] = [],
        partBaseName: String = "EmailZip",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.options = options
        self.assets = assets
        self.parts = parts
        self.partBaseName = partBaseName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Summary

public struct FailedItem: Equatable, Sendable {
    public var id: String
    public var name: String?
    public var reason: String
}

public struct ExportSummary: Equatable, Sendable {
    public var succeeded: Int
    public var skipped: Int
    public var failed: [FailedItem]
}

// MARK: - Queue and resume helpers

extension ExportJob {
    /// True when every asset is done, failed or skipped.
    public var isFinished: Bool { assets.allSatisfy { $0.state.isTerminal } }

    /// Assets that are done, failed or skipped.
    public var processedCount: Int { assets.reduce(0) { $0 + ($1.state.isTerminal ? 1 : 0) } }

    /// Bytes written into zip entries so far.
    public var bytesCompleted: UInt64 {
        assets.reduce(0) { $0 + ($1.state == .done ? ($1.actualSize ?? 0) : 0) }
    }

    /// Estimated bytes of all assets that are still part of the export (skipped ones excluded).
    public var bytesTotal: UInt64 {
        assets.reduce(0) { $0 + ($1.state == .skipped ? 0 : ($1.actualSize ?? $1.estimatedSize ?? 0)) }
    }

    public var summary: ExportSummary {
        var succeeded = 0
        var skipped = 0
        var failed: [FailedItem] = []
        for asset in assets {
            switch asset.state {
            case .done: succeeded += 1
            case .skipped: skipped += 1
            case .failed(let reason): failed.append(FailedItem(id: asset.id, name: asset.displayName, reason: reason))
            case .waiting, .downloading, .converting, .packaging: break
            }
        }
        return ExportSummary(succeeded: succeeded, skipped: skipped, failed: failed)
    }

    /// Re-queues failed assets; returns how many were re-queued.
    @discardableResult
    public mutating func requeueFailed() -> Int {
        var count = 0
        for index in assets.indices {
            if case .failed = assets[index].state {
                assets[index].reset()
                count += 1
            }
        }
        return count
    }

    /// Part index parsed from a name such as `EmailZip-003.zip`.
    public static func partIndex(fromName name: String) -> Int? {
        guard name.hasSuffix(".zip") else { return nil }
        let stem = name.dropLast(4)
        guard let dash = stem.lastIndex(of: "-") else { return nil }
        return Int(stem[stem.index(after: dash)...])
    }

    /// Index the next new part must use so finalized parts are never overwritten.
    public var nextPartIndex: Int {
        parts.compactMap(Self.partIndex(fromName:)).max() ?? 0
    }

    /// Normalizes a persisted job after the app was terminated (design D6): in-flight assets go back to
    /// waiting, and assets whose zip part was never finalized (or is missing on disk) are rebuilt.
    /// Failed and skipped assets keep their state; Retry Failed handles them.
    /// - Parameter existingParts: file names of finalized `.zip` parts present on disk. They are the source
    ///   of truth for `parts`, because a part can be finalized just before the manifest records it.
    public mutating func prepareForResume(existingParts: Set<String>) {
        parts = existingParts
            .compactMap { name in Self.partIndex(fromName: name).map { (index: $0, name: name) } }
            .sorted { $0.index < $1.index }
            .map(\.name)
        let finalized = Set(parts.compactMap(Self.partIndex(fromName:)))
        for index in assets.indices {
            switch assets[index].state {
            case .downloading, .converting, .packaging:
                assets[index].reset()
            case .done:
                if let part = assets[index].partIndex, finalized.contains(part) { continue }
                assets[index].reset()
            case .waiting, .failed, .skipped:
                break
            }
        }
    }
}

extension AssetJob {
    mutating func reset() {
        state = .waiting
        actualSize = nil
        entryName = nil
        pairedEntryName = nil
        partIndex = nil
        retryCount = 0
    }
}
