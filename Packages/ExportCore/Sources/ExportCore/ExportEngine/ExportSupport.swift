import Foundation

// MARK: - Thermal and battery (6.8)

public enum ThrottleLevel: Sendable, Equatable {
    case normal
    /// Downloads and conversions are limited to one at a time.
    case reduced
    /// No new work starts until the device cools down.
    case paused
}

public enum ThermalPolicy {
    public static func level(for state: ProcessInfo.ThermalState) -> ThrottleLevel {
        switch state {
        case .nominal, .fair: .normal
        case .serious: .reduced
        case .critical: .paused
        @unknown default: .reduced
        }
    }
}

public enum LowBatteryCheck {
    public static let lowLevel: Float = 0.20
    public static let largeExportBytes: UInt64 = 1_000_000_000

    /// True when a large export is about to start on a low battery without power.
    /// `batteryLevel` is 0...1, or negative when unknown (then no warning is given).
    public static func shouldWarn(batteryLevel: Float, isCharging: Bool, estimatedBytes: UInt64) -> Bool {
        batteryLevel >= 0 && batteryLevel < lowLevel && !isCharging && estimatedBytes >= largeExportBytes
    }
}

// MARK: - Packaging seam

/// What the coordinator needs from the zip layer; `SplitZipWriter` is the production implementation.
public protocol ExportPackager: AnyObject {
    /// Adds a file and returns the 1-based index of the part it landed in.
    func addFile(at source: URL, name: String, modified: Date) throws -> Int
    /// File names of the parts finalized so far.
    var finalizedPartNames: [String] { get }
    /// Finalizes the open part.
    func finishAllParts() throws
    /// Discards the open part.
    func abort()
}

extension SplitZipWriter: ExportPackager {
    public var finalizedPartNames: [String] { finishedParts.map(\.lastPathComponent) }
    public func finishAllParts() throws { try finish() }
}

public typealias ExportPackagerFactory = @Sendable (
    _ directory: URL, _ baseName: String, _ maxPartBytes: UInt64, _ startingPartIndex: Int
) throws -> ExportPackager

public enum ExportPackagers {
    public static let splitZip: ExportPackagerFactory = { directory, baseName, maxPartBytes, startingPartIndex in
        try SplitZipWriter(directory: directory, baseName: baseName, maxPartBytes: maxPartBytes,
                           startingPartIndex: startingPartIndex)
    }
}

struct PackagedEntry: Sendable {
    var partIndex: Int
    var finalizedParts: [String]
}

/// Serializes all zip writing ("1 zip writer", design D3) off the coordinator.
actor PackageSink {
    private let packager: ExportPackager

    init(make: () throws -> ExportPackager) throws {
        packager = try make()
    }

    func add(fileAt url: URL, name: String, modified: Date) throws -> PackagedEntry {
        let part = try packager.addFile(at: url, name: name, modified: modified)
        return PackagedEntry(partIndex: part, finalizedParts: packager.finalizedPartNames)
    }

    func finish() throws -> [String] {
        try packager.finishAllParts()
        return packager.finalizedPartNames
    }

    func abort() {
        packager.abort()
    }
}
