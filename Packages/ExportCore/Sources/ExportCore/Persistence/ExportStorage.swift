import Foundation

/// On-disk layout of exports (design D6, D8):
///
///     <base>/<job id>/manifest.json   atomically written job state
///     <base>/<job id>/<name>-001.zip  finalized parts
///     <base>/<job id>/tmp/            intermediate files, wiped at the start of every run
///
/// The default base is in Application Support and excluded from backup.
public struct ExportStorage: Sendable {
    public let baseDirectory: URL

    public init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
    }

    public static func applicationSupport() throws -> ExportStorage {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return ExportStorage(baseDirectory: support.appendingPathComponent("Exports", isDirectory: true))
    }

    public func jobDirectory(for id: UUID) -> URL {
        baseDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func tempDirectory(for id: UUID) -> URL {
        jobDirectory(for: id).appendingPathComponent("tmp", isDirectory: true)
    }

    public func manifestURL(for id: UUID) -> URL {
        jobDirectory(for: id).appendingPathComponent("manifest.json")
    }

    /// Creates the job directory (excluded from backup, encrypted at rest until first unlock), empties `tmp`,
    /// and removes leftover `.partial` files. `completeUntilFirstUserAuthentication` rather than `complete`:
    /// background export must keep writing while the phone is locked.
    public func prepareJobDirectory(for id: UUID) throws {
        let fileManager = FileManager.default
        var directory = jobDirectory(for: id)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        // Not supported on every host (for example the macOS test runner), so a failure is not fatal.
        try? fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)

        removeTemporaryFiles(for: id)
        try fileManager.createDirectory(at: tempDirectory(for: id), withIntermediateDirectories: true)
        let contents = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in contents where url.pathExtension == "partial" { try? fileManager.removeItem(at: url) }
    }

    public func removeTemporaryFiles(for id: UUID) {
        try? FileManager.default.removeItem(at: tempDirectory(for: id))
    }

    /// Removes everything belonging to the job: manifest, parts and temporary files.
    public func removeJob(id: UUID) {
        try? FileManager.default.removeItem(at: jobDirectory(for: id))
    }

    public func save(_ job: ExportJob) throws {
        try FileManager.default.createDirectory(at: jobDirectory(for: job.id), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(job)
        try data.write(to: manifestURL(for: job.id), options: .atomic)
    }

    public func load(id: UUID) throws -> ExportJob {
        let data = try Data(contentsOf: manifestURL(for: id))
        return try JSONDecoder().decode(ExportJob.self, from: data)
    }

    /// Names of the finalized `.zip` parts in the job directory.
    public func finalizedPartNames(for id: UUID) -> Set<String> {
        let contents = (try? FileManager.default.contentsOfDirectory(at: jobDirectory(for: id), includingPropertiesForKeys: nil)) ?? []
        return Set(contents.filter { $0.pathExtension == "zip" }.map(\.lastPathComponent))
    }

    /// The most recently updated unfinished job, normalized with `prepareForResume`; nil if there is none.
    /// Unreadable manifests are ignored.
    public func loadResumable() -> ExportJob? {
        let directories = (try? FileManager.default.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil)) ?? []
        var best: ExportJob?
        for directory in directories {
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  var job = try? load(id: id) else { continue }
            job.prepareForResume(existingParts: finalizedPartNames(for: id))
            guard !job.isFinished else { continue }
            if best == nil || job.updatedAt > best!.updatedAt { best = job }
        }
        return best
    }
}
