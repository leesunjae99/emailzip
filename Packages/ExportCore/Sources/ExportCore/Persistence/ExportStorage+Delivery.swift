import Foundation

/// A finalized zip part on disk.
public struct ExportPartFile: Identifiable, Equatable, Sendable {
    public var name: String
    public var url: URL
    public var size: UInt64
    public var id: String { name }
}

/// One export directory on disk, for delivery and the storage usage display.
public struct StoredExport: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var parts: [ExportPartFile]
    /// Everything in the job directory, including a manifest, temporary and unfinished files.
    public var bytesOnDisk: UInt64
    /// False when the manifest says assets are still waiting (an unfinished, resumable export).
    public var isFinished: Bool

    public var partBytes: UInt64 { parts.reduce(0) { $0 + $1.size } }
}

extension ExportStorage {
    /// Finalized `.zip` parts of a job, ordered by part number.
    public func partFiles(for id: UUID) -> [ExportPartFile] {
        let directory = jobDirectory(for: id)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls
            .filter { $0.pathExtension == "zip" }
            .map { url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return ExportPartFile(name: url.lastPathComponent, url: url, size: UInt64(max(size, 0)))
            }
            .sorted { (ExportJob.partIndex(fromName: $0.name) ?? 0, $0.name) < (ExportJob.partIndex(fromName: $1.name) ?? 0, $1.name) }
    }

    /// Bytes used by every file under a job directory.
    public func bytesOnDisk(for id: UUID) -> UInt64 {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: jobDirectory(for: id), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: UInt64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total += UInt64(max(values.fileSize ?? 0, 0))
        }
        return total
    }

    /// Every export directory, newest first.
    public func storedExports() -> [StoredExport] {
        let directories = (try? FileManager.default.contentsOfDirectory(
            at: baseDirectory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        var result: [StoredExport] = []
        for directory in directories {
            guard let id = UUID(uuidString: directory.lastPathComponent) else { continue }
            let job = try? load(id: id)
            let created = job?.createdAt
                ?? (try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? .distantPast
            result.append(StoredExport(
                id: id,
                createdAt: created,
                parts: partFiles(for: id),
                bytesOnDisk: bytesOnDisk(for: id),
                isFinished: job?.isFinished ?? true
            ))
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    /// Total bytes used by all exports.
    public func totalBytesOnDisk() -> UInt64 {
        storedExports().reduce(0) { $0 + $1.bytesOnDisk }
    }
}
