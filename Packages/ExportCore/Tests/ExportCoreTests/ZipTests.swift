import Foundation
import Testing
@testable import ExportCore

// MARK: - helpers

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ExportCoreTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeFile(in dir: URL, name: String, bytes: Int, seed: UInt8 = 7) throws -> URL {
    let url = dir.appendingPathComponent(name)
    var data = Data(count: bytes)
    for i in 0..<bytes { data[i] = UInt8(truncatingIfNeeded: i &* 31 &+ Int(seed)) }
    try data.write(to: url)
    return url
}

@discardableResult
private func run(_ tool: String, _ args: [String]) throws -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

private func unzipTest(_ zip: URL) throws -> (status: Int32, output: String) {
    try run("/usr/bin/unzip", ["-t", zip.path])
}

// MARK: - CRC32

@Suite struct CRC32Tests {
    @Test func knownVector() {
        var c = CRC32()
        c.update(Data("123456789".utf8))
        #expect(c.checksum == 0xCBF4_3926)
    }

    @Test func emptyIsZero() {
        #expect(CRC32().checksum == 0)
    }

    @Test func incrementalMatchesOneShot() {
        let data = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        var whole = CRC32()
        whole.update(data)
        var parts = CRC32()
        parts.update(data.prefix(3))
        parts.update(data.dropFirst(3).prefix(4097))
        parts.update(data.dropFirst(4100))
        #expect(whole.checksum == parts.checksum)
    }
}

// MARK: - ZipWriter

@Suite struct ZipWriterTests {
    @Test func smallArchiveIsValidAndContentMatches() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try makeFile(in: dir, name: "a.bin", bytes: 1000)
        let b = try makeFile(in: dir, name: "b.bin", bytes: 3_000_000, seed: 3)
        let empty = dir.appendingPathComponent("empty.bin")
        try Data().write(to: empty)

        let zipURL = dir.appendingPathComponent("out.zip")
        let w = try ZipWriter(url: zipURL, chunkSize: 64 * 1024)
        try w.addFile(at: a, name: "a.bin", modified: Date(timeIntervalSince1970: 1_600_000_000))
        try w.addFile(at: b, name: "folder/b.bin", modified: Date(timeIntervalSince1970: 1_600_000_000))
        try w.addFile(at: empty, name: "empty.bin", modified: Date())
        try w.finish()

        let result = try unzipTest(zipURL)
        #expect(result.status == 0, "\(result.output)")
        #expect(result.output.contains("No errors detected"))

        let out = dir.appendingPathComponent("extracted")
        let extract = try run("/usr/bin/unzip", ["-q", zipURL.path, "-d", out.path])
        #expect(extract.status == 0, "\(extract.output)")
        #expect(try Data(contentsOf: out.appendingPathComponent("a.bin")) == Data(contentsOf: a))
        #expect(try Data(contentsOf: out.appendingPathComponent("folder/b.bin")) == Data(contentsOf: b))
        #expect(try Data(contentsOf: out.appendingPathComponent("empty.bin")).isEmpty)
    }

    @Test func forcedZip64IsValid() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try makeFile(in: dir, name: "a.bin", bytes: 12_345)
        let b = try makeFile(in: dir, name: "b.bin", bytes: 500_000, seed: 9)

        let zipURL = dir.appendingPathComponent("z64.zip")
        let w = try ZipWriter(url: zipURL, forceZip64: true)
        try w.addFile(at: a, name: "a.bin", modified: Date())
        try w.addFile(at: b, name: "b.bin", modified: Date())
        try w.finish()

        let result = try unzipTest(zipURL)
        #expect(result.status == 0, "\(result.output)")
        #expect(result.output.contains("No errors detected"))

        let info = try run("/usr/bin/zipinfo", [zipURL.path])
        #expect(info.output.contains("2 files"), "\(info.output)")
    }

    @Test func unfinishedArchiveNeverAppearsUnderFinalName() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try makeFile(in: dir, name: "a.bin", bytes: 100)
        let zipURL = dir.appendingPathComponent("never.zip")
        do {
            let w = try ZipWriter(url: zipURL)
            try w.addFile(at: a, name: "a.bin", modified: Date())
            #expect(!FileManager.default.fileExists(atPath: zipURL.path))
            w.abort()
        }
        #expect(!FileManager.default.fileExists(atPath: zipURL.path))
        #expect(!FileManager.default.fileExists(atPath: zipURL.path + ".partial"))
    }

    @Test func dosDateClampsAndEncodes() {
        let (d, t) = ZipWriter.dosDateTime(Date(timeIntervalSince1970: 0)) // 1970 -> clamps to 1980
        #expect(d >> 9 == 0)
        _ = t
    }

    @Test func zeroFilesArchiveIsValid() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let zipURL = dir.appendingPathComponent("none.zip")
        let w = try ZipWriter(url: zipURL)
        try w.finish()
        #expect(FileManager.default.fileExists(atPath: zipURL.path))
    }
}

// MARK: - SplitZipWriter

@Suite struct SplitZipWriterTests {
    @Test func splitsIntoIndependentValidParts() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)

        let out = dir.appendingPathComponent("out")
        let split = try SplitZipWriter(directory: out, baseName: "export", maxPartBytes: 250_000)
        var names: [String] = []
        for i in 0..<6 {
            let f = try makeFile(in: src, name: "f\(i).bin", bytes: 100_000, seed: UInt8(i))
            names.append("f\(i).bin")
            try split.addFile(at: f, name: "f\(i).bin", modified: Date())
        }
        let parts = try split.finish()

        #expect(parts.count >= 3)
        #expect(parts.first?.lastPathComponent == "export-001.zip")
        var total = 0
        for part in parts {
            let r = try unzipTest(part)
            #expect(r.status == 0, "\(part.lastPathComponent): \(r.output)")
            let size = (try FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.intValue ?? 0
            #expect(size <= 250_000 + 200)
            let list = try run("/usr/bin/unzip", ["-Z1", part.path])
            total += list.output.split(separator: "\n").count
        }
        #expect(total == 6)
    }

    @Test func oversizedFileGetsOwnPart() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let small = try makeFile(in: dir, name: "s.bin", bytes: 1_000)
        let big = try makeFile(in: dir, name: "big.bin", bytes: 600_000)
        let small2 = try makeFile(in: dir, name: "s2.bin", bytes: 1_000)

        let split = try SplitZipWriter(directory: dir.appendingPathComponent("out"), baseName: "p", maxPartBytes: 100_000)
        let p1 = try split.addFile(at: small, name: "s.bin", modified: Date())
        let p2 = try split.addFile(at: big, name: "big.bin", modified: Date())
        let p3 = try split.addFile(at: small2, name: "s2.bin", modified: Date())
        let parts = try split.finish()

        #expect(p1 == 1 && p2 == 2 && p3 == 3)
        #expect(parts.count == 3)
        for part in parts { #expect(try unzipTest(part).status == 0) }
    }

    @Test func abortKeepsFinishedPartsOnly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try makeFile(in: dir, name: "a.bin", bytes: 80_000)
        let b = try makeFile(in: dir, name: "b.bin", bytes: 80_000)
        let out = dir.appendingPathComponent("out")
        let split = try SplitZipWriter(directory: out, baseName: "x", maxPartBytes: 100_000)
        try split.addFile(at: a, name: "a.bin", modified: Date())
        try split.addFile(at: b, name: "b.bin", modified: Date()) // finalizes part 1, opens part 2
        split.abort()

        let files = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        #expect(files == ["x-001.zip"])
        #expect(split.finishedParts.count == 1)
    }
}

// MARK: - EntryNamer

@Suite struct EntryNamerTests {
    @Test func replacesIllegalCharacters() {
        var n = EntryNamer()
        #expect(n.uniqueName(for: "a<b>c:d\"e/f\\g|h?i*j.jpg") == "a_b_c_d_e_f_g_h_i_j.jpg")
    }

    @Test func deduplicatesCaseInsensitively() {
        var n = EntryNamer()
        #expect(n.uniqueName(for: "IMG_1.JPG") == "IMG_1.JPG")
        #expect(n.uniqueName(for: "img_1.jpg") == "img_1_2.jpg")
        #expect(n.uniqueName(for: "IMG_1.JPG") == "IMG_1_3.JPG")
    }

    @Test func avoidsReservedNames() {
        var n = EntryNamer()
        #expect(n.uniqueName(for: "CON.txt") == "_CON.txt")
        #expect(n.uniqueName(for: "nul") == "_nul")
    }

    @Test func trimsTrailingDotsAndSpacesAndHandlesEmpty() {
        var n = EntryNamer()
        #expect(n.uniqueName(for: "name. ") == "name")
        #expect(n.uniqueName(for: "") == "file")
    }

    @Test func truncatesLongNamesKeepingExtension() {
        var n = EntryNamer(maxLength: 20)
        let name = n.uniqueName(for: String(repeating: "x", count: 100) + ".mp4")
        #expect(name.count == 20)
        #expect(name.hasSuffix(".mp4"))
    }
}

// MARK: - Real >4 GB (opt-in: EXPORTCORE_BIG=1 swift test --filter bigEntry)

@Suite struct BigZipTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXPORTCORE_BIG"] == "1"))
    func bigEntryOver4GBIsValid() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Sparse 4.5 GB source plus a small file after it (forces offset >= 4 GB too).
        let big = dir.appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let h = try FileHandle(forWritingTo: big)
        let size: UInt64 = 4_500_000_000
        try h.truncate(atOffset: size)
        try h.close()
        let small = try makeFile(in: dir, name: "small.bin", bytes: 1234)

        let zipURL = dir.appendingPathComponent("big.zip")
        let w = try ZipWriter(url: zipURL)
        try w.addFile(at: big, name: "big.bin", modified: Date())
        try w.addFile(at: small, name: "small.bin", modified: Date())
        try w.finish()

        let r = try unzipTest(zipURL)
        #expect(r.status == 0, "\(r.output)")
        #expect(r.output.contains("No errors detected"))
    }
}
