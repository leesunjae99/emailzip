import Foundation

public enum ZipError: Error, Equatable {
    case sourceSizeChanged(name: String, expected: UInt64, actual: UInt64)
    case writerFinished
    case nameTooLong(String)
}

/// Streaming zip writer: store method (no compression), Zip64 when needed.
///
/// Each file is streamed from disk in chunks, so memory use is independent of
/// archive size. Output goes to `<url>.partial` and is renamed to `url` only by
/// `finish()`, so an unfinalized archive never appears under its final name.
///
/// Not thread-safe; use from one task at a time.
public final class ZipWriter {
    public let url: URL
    private let partialURL: URL
    private let handle: FileHandle
    private let forceZip64: Bool
    private let chunkSize: Int

    private struct Entry {
        let nameBytes: [UInt8]
        let crc: UInt32
        let size: UInt64
        let localOffset: UInt64
        let dosTime: UInt16
        let dosDate: UInt16
        let sizeIsZip64: Bool
    }

    private var entries: [Entry] = []
    private var offset: UInt64 = 0
    private var centralEstimate: UInt64 = 0
    private var finished = false

    /// - Parameter forceZip64: write Zip64 structures even for small content (used by tests
    ///   to exercise Zip64 without producing multi-GB files).
    public init(url: URL, forceZip64: Bool = false, chunkSize: Int = 1 << 20) throws {
        self.url = url
        self.partialURL = url.appendingPathExtension("partial")
        self.forceZip64 = forceZip64
        self.chunkSize = chunkSize
        let fm = FileManager.default
        try? fm.removeItem(at: partialURL)
        guard fm.createFile(atPath: partialURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        self.handle = try FileHandle(forWritingTo: partialURL)
    }

    public var entryCount: Int { entries.count }
    public var bytesWritten: UInt64 { offset }

    /// Upper bound of the final archive size if a file of `fileSize` bytes were added now
    /// (including central directory and end records).
    public func projectedSize(addingFileOfSize fileSize: UInt64, nameByteCount: Int) -> UInt64 {
        let local = 30 + UInt64(nameByteCount) + 20
        let central = 46 + UInt64(nameByteCount) + 28
        let trailer: UInt64 = 22 + 56 + 20
        return offset + local + fileSize + centralEstimate + central + trailer
    }

    public func addFile(at source: URL, name: String, modified: Date) throws {
        guard !finished else { throw ZipError.writerFinished }
        let nameBytes = Array(name.utf8)
        guard nameBytes.count <= 0xFFFF else { throw ZipError.nameTooLong(name) }

        let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let sizeIsZip64 = forceZip64 || size >= 0xFFFF_FFFF
        let (dosDate, dosTime) = Self.dosDateTime(modified)
        let localOffset = offset

        // Local header with CRC placeholder; CRC is patched after streaming.
        var header = ByteWriter()
        header.u32(0x0403_4B50)
        header.u16(sizeIsZip64 ? 45 : 20)
        header.u16(0x0800)                      // UTF-8 names
        header.u16(0)                           // store
        header.u16(dosTime)
        header.u16(dosDate)
        header.u32(0)                           // CRC (patched)
        header.u32(sizeIsZip64 ? 0xFFFF_FFFF : UInt32(size))
        header.u32(sizeIsZip64 ? 0xFFFF_FFFF : UInt32(size))
        header.u16(UInt16(nameBytes.count))
        header.u16(sizeIsZip64 ? 20 : 0)
        header.bytes(nameBytes)
        if sizeIsZip64 {
            header.u16(0x0001)
            header.u16(16)
            header.u64(size)
            header.u64(size)
        }
        try write(header.data)

        // Stream the content.
        var crc = CRC32()
        var written: UInt64 = 0
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        while true {
            let done: Bool = try autoreleasepool {
                guard let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty else { return true }
                crc.update(chunk)
                try write(chunk)
                written += UInt64(chunk.count)
                return false
            }
            if done { break }
        }
        guard written == size else {
            throw ZipError.sourceSizeChanged(name: name, expected: size, actual: written)
        }

        // Patch CRC into the local header (offset 14).
        let end = offset
        try handle.seek(toOffset: localOffset + 14)
        var patch = ByteWriter()
        patch.u32(crc.checksum)
        try handle.write(contentsOf: patch.data)
        try handle.seek(toOffset: end)

        entries.append(Entry(nameBytes: nameBytes, crc: crc.checksum, size: size,
                             localOffset: localOffset, dosTime: dosTime, dosDate: dosDate,
                             sizeIsZip64: sizeIsZip64))
        centralEstimate += 46 + UInt64(nameBytes.count) + 28
    }

    /// Writes the central directory and end records, then renames the file into place.
    public func finish() throws {
        guard !finished else { throw ZipError.writerFinished }
        let cdOffset = offset
        var anyZip64 = forceZip64

        var cd = ByteWriter()
        for e in entries {
            let offsetIsZip64 = forceZip64 || e.localOffset >= 0xFFFF_FFFF
            let needs64 = e.sizeIsZip64 || offsetIsZip64
            anyZip64 = anyZip64 || needs64

            var extra = ByteWriter()
            if e.sizeIsZip64 { extra.u64(e.size); extra.u64(e.size) }
            if offsetIsZip64 { extra.u64(e.localOffset) }

            cd.u32(0x0201_4B50)
            cd.u16(0x031E)                       // made by: Unix, spec 3.0
            cd.u16(needs64 ? 45 : 20)
            cd.u16(0x0800)
            cd.u16(0)
            cd.u16(e.dosTime)
            cd.u16(e.dosDate)
            cd.u32(e.crc)
            cd.u32(e.sizeIsZip64 ? 0xFFFF_FFFF : UInt32(e.size))
            cd.u32(e.sizeIsZip64 ? 0xFFFF_FFFF : UInt32(e.size))
            cd.u16(UInt16(e.nameBytes.count))
            cd.u16(needs64 ? UInt16(4 + extra.data.count) : 0)
            cd.u16(0)                            // comment length
            cd.u16(0)                            // disk number
            cd.u16(0)                            // internal attrs
            cd.u32(0o100644 << 16)               // external attrs: regular file 0644
            cd.u32(offsetIsZip64 ? 0xFFFF_FFFF : UInt32(e.localOffset))
            cd.bytes(e.nameBytes)
            if needs64 {
                cd.u16(0x0001)
                cd.u16(UInt16(extra.data.count))
                cd.bytes(Array(extra.data))
            }
        }
        try write(cd.data)

        let cdSize = UInt64(cd.data.count)
        let count = UInt64(entries.count)
        let needZip64Eocd = anyZip64 || count >= 0xFFFF || cdSize >= 0xFFFF_FFFF || cdOffset >= 0xFFFF_FFFF

        var tail = ByteWriter()
        if needZip64Eocd {
            let zip64EocdOffset = offset
            tail.u32(0x0606_4B50)
            tail.u64(44)
            tail.u16(45)
            tail.u16(45)
            tail.u32(0)
            tail.u32(0)
            tail.u64(count)
            tail.u64(count)
            tail.u64(cdSize)
            tail.u64(cdOffset)
            tail.u32(0x0706_4B50)
            tail.u32(0)
            tail.u64(zip64EocdOffset)
            tail.u32(1)
        }
        tail.u32(0x0605_4B50)
        tail.u16(0)
        tail.u16(0)
        tail.u16(needZip64Eocd ? 0xFFFF : UInt16(count))
        tail.u16(needZip64Eocd ? 0xFFFF : UInt16(count))
        tail.u32(needZip64Eocd ? 0xFFFF_FFFF : UInt32(cdSize))
        tail.u32(needZip64Eocd ? 0xFFFF_FFFF : UInt32(cdOffset))
        tail.u16(0)
        try write(tail.data)

        try handle.synchronize()
        try handle.close()
        finished = true
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: partialURL, to: url)
    }

    /// Discards an unfinished archive.
    public func abort() {
        guard !finished else { return }
        finished = true
        try? handle.close()
        try? FileManager.default.removeItem(at: partialURL)
    }

    deinit {
        if !finished {
            try? handle.close()
            try? FileManager.default.removeItem(at: partialURL)
        }
    }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    static func dosDateTime(_ date: Date) -> (date: UInt16, time: UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let year: Int = max(1980, min(2107, c.year ?? 1980))
        let month: Int = c.month ?? 1
        let day: Int = c.day ?? 1
        let hour: Int = c.hour ?? 0
        let minute: Int = c.minute ?? 0
        let second: Int = (c.second ?? 0) / 2
        let d: Int = ((year - 1980) << 9) | (month << 5) | day
        let t: Int = (hour << 11) | (minute << 5) | second
        return (UInt16(d), UInt16(t))
    }
}

/// Little-endian byte builder.
struct ByteWriter {
    private(set) var data = Data()
    mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }
}
