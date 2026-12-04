import Foundation

/// Writes files into a sequence of independent zip archives
/// (`<base>-001.zip`, `<base>-002.zip`, ...), starting a new part when the next
/// file would push the current one past `maxPartBytes`. A file larger than the
/// limit is placed alone in its own part.
public final class SplitZipWriter {
    private let directory: URL
    private let baseName: String
    private let maxPartBytes: UInt64
    private let forceZip64: Bool

    private var current: ZipWriter?
    private var partIndex = 0
    public private(set) var finishedParts: [URL] = []

    /// - Parameter startingPartIndex: number of parts that already exist; the first new part is the next one.
    public init(directory: URL, baseName: String, maxPartBytes: UInt64, forceZip64: Bool = false,
                startingPartIndex: Int = 0) throws {
        self.directory = directory
        self.baseName = baseName
        self.maxPartBytes = maxPartBytes
        self.forceZip64 = forceZip64
        self.partIndex = startingPartIndex
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Adds a file; returns the 1-based index of the part it landed in.
    @discardableResult
    public func addFile(at source: URL, name: String, modified: Date) throws -> Int {
        let size = ((try FileManager.default.attributesOfItem(atPath: source.path))[.size] as? NSNumber)?.uint64Value ?? 0
        if let writer = current, writer.entryCount > 0,
           writer.projectedSize(addingFileOfSize: size, nameByteCount: name.utf8.count) > maxPartBytes {
            try closeCurrent()
        }
        let writer = try currentWriter()
        try writer.addFile(at: source, name: name, modified: modified)
        return partIndex
    }

    /// Finalizes the open part and returns all finished part URLs in order.
    @discardableResult
    public func finish() throws -> [URL] {
        try closeCurrent()
        return finishedParts
    }

    /// Discards the open (unfinalized) part. Finished parts are kept.
    public func abort() {
        current?.abort()
        current = nil
    }

    private func currentWriter() throws -> ZipWriter {
        if let current { return current }
        partIndex += 1
        let name = String(format: "%@-%03d.zip", baseName, partIndex)
        let writer = try ZipWriter(url: directory.appendingPathComponent(name), forceZip64: forceZip64)
        current = writer
        return writer
    }

    private func closeCurrent() throws {
        guard let writer = current else { return }
        try writer.finish()
        finishedParts.append(writer.url)
        current = nil
    }
}
