import Foundation
import Testing
@preconcurrency import Photos
@testable import ExportCore

// MARK: - Helpers

private func makeTempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func zipEntries(_ zip: URL) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    process.arguments = ["-Z1", zip.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).sorted()
}

private func waitUntil(timeout: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// Scriptable fetcher. The handler decides per file name and 1-based attempt number.
private final class FakeFetcher: ResourceFetching, @unchecked Sendable {
    enum Behavior: Sendable { case ok, stall, fail(String), hang }

    private let lock = NSLock()
    private var handler: @Sendable (String, Int) -> Behavior
    private var attempts: [String: Int] = [:]
    private var current = 0
    private(set) var maxConcurrent = 0
    private(set) var fetchedNames: [String] = []
    let delay: TimeInterval

    init(delay: TimeInterval = 0, handler: @escaping @Sendable (String, Int) -> Behavior = { _, _ in .ok }) {
        self.delay = delay
        self.handler = handler
    }

    func setHandler(_ handler: @escaping @Sendable (String, Int) -> Behavior) {
        lock.withLock { self.handler = handler }
    }

    func attempts(for name: String) -> Int { lock.withLock { attempts[name] ?? 0 } }
    var allFetchedNames: [String] { lock.withLock { fetchedNames } }
    var peakConcurrency: Int { lock.withLock { maxConcurrent } }

    func fetch(
        _ resource: PhotoAssetResourceProtocol,
        to url: URL,
        stallTimeout: TimeInterval,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> ResourceFetchOutcome {
        let name = resource.originalFilename
        let (behavior, _) = lock.withLock { () -> (Behavior, Int) in
            let attempt = (attempts[name] ?? 0) + 1
            attempts[name] = attempt
            fetchedNames.append(name)
            current += 1
            maxConcurrent = max(maxConcurrent, current)
            return (handler(name, attempt), attempt)
        }
        defer { lock.withLock { current -= 1 } }

        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        switch behavior {
        case .ok:
            if Task.isCancelled { return .cancelled }
            progress(0.5)
            let data = Data("data-\(name)".utf8)
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            } catch {
                return .failed(error.localizedDescription)
            }
            return .success(bytes: UInt64(data.count))
        case .stall:
            return .stalled
        case .fail(let message):
            return .failed(message)
        case .hang:
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            return .cancelled
        }
    }
}

/// Library with `count` photos IMG_1.JPG ... IMG_n.JPG (ids a1 ... an), created one minute apart.
private func makeLibrary(count: Int) -> FakePhotoLibrary {
    let library = FakePhotoLibrary()
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    for i in 1...count {
        let id = "a\(i)"
        library.mockAssets[id] = FakePhotoAsset(localIdentifier: id, creationDate: base.addingTimeInterval(Double(i) * 60))
        library.mockResources[id] = [
            FakePhotoAssetResource(type: .photo, originalFilename: "IMG_\(i).JPG", assetLocalIdentifier: id, estimatedFileSize: 100)
        ]
    }
    return library
}

private let fastConfig = ExportConfiguration(retryDelays: [0.01])
private let keepOriginal = ExportOptions(photoFormat: .keepOriginal, videoFormat: .keepOriginal)

private func makeJob(_ library: FakePhotoLibrary, ids: [String], options: ExportOptions = keepOriginal) async -> ExportJob {
    await ExportJobFactory.makeJob(identifiers: ids, options: options, library: library, partBaseName: "T")
}

// MARK: - Model helpers (resume, retry, summary)

@Suite struct ExportJobHelperTests {
    @Test func partIndexParsing() {
        #expect(ExportJob.partIndex(fromName: "EmailZip-003.zip") == 3)
        #expect(ExportJob.partIndex(fromName: "My-Photos-012.zip") == 12)
        #expect(ExportJob.partIndex(fromName: "EmailZip-003.zip.partial") == nil)
        #expect(ExportJob.partIndex(fromName: "manifest.json") == nil)
    }

    @Test func prepareForResumeRebuildsUnfinalizedWork() {
        let now = Date()
        var job = ExportJob(options: ExportOptions(), assets: [
            AssetJob(id: "kept", state: .done, entryName: "a.jpg", creationDate: now, partIndex: 1),
            AssetJob(id: "lostPart", state: .done, entryName: "b.jpg", creationDate: now, partIndex: 2),
            AssetJob(id: "inFlight", state: .downloading(progress: 0.4), creationDate: now, retryCount: 2),
            AssetJob(id: "converting", state: .converting, creationDate: now),
            AssetJob(id: "packaging", state: .packaging, creationDate: now),
            AssetJob(id: "failed", state: .failed(reason: "x"), creationDate: now),
            AssetJob(id: "skipped", state: .skipped, creationDate: now),
            AssetJob(id: "waiting", creationDate: now),
        ], parts: ["T-001.zip", "T-002.zip"])

        job.prepareForResume(existingParts: ["T-001.zip"])

        #expect(job.parts == ["T-001.zip"])
        #expect(job.nextPartIndex == 1)
        let states = Dictionary(uniqueKeysWithValues: job.assets.map { ($0.id, $0.state) })
        #expect(states["kept"] == .done)
        #expect(states["lostPart"] == .waiting)
        #expect(states["inFlight"] == .waiting)
        #expect(states["converting"] == .waiting)
        #expect(states["packaging"] == .waiting)
        #expect(states["failed"] == .failed(reason: "x"))
        #expect(states["skipped"] == .skipped)
        #expect(states["waiting"] == .waiting)
        #expect(job.assets.first { $0.id == "lostPart" }?.entryName == nil)
        #expect(job.assets.first { $0.id == "inFlight" }?.retryCount == 0)
    }

    @Test func prepareForResumeTakesPartsFromDisk() {
        var job = ExportJob(options: ExportOptions(), assets: [], parts: [])
        job.prepareForResume(existingParts: ["T-002.zip", "T-001.zip", "notes.txt"])
        #expect(job.parts == ["T-001.zip", "T-002.zip"])
        #expect(job.nextPartIndex == 2)
    }

    @Test func requeueFailedAndSummary() {
        let now = Date()
        var job = ExportJob(options: ExportOptions(), assets: [
            AssetJob(id: "ok", state: .done, actualSize: 10, creationDate: now),
            AssetJob(id: "bad", state: .failed(reason: "boom"), creationDate: now, retryCount: 3, displayName: "IMG_9.HEIC"),
            AssetJob(id: "skip", state: .skipped, creationDate: now),
        ])
        #expect(job.isFinished)
        #expect(job.summary == ExportSummary(succeeded: 1, skipped: 1, failed: [FailedItem(id: "bad", name: "IMG_9.HEIC", reason: "boom")]))

        #expect(job.requeueFailed() == 1)
        #expect(job.assets[1].state == .waiting)
        #expect(job.assets[1].retryCount == 0)
        #expect(!job.isFinished)
        #expect(job.assets[0].state == .done)
        #expect(job.assets[2].state == .skipped)
    }
}

// MARK: - Manifest persistence

@Suite struct ExportStorageTests {
    @Test func manifestRoundTripAndResumableLookup() throws {
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let now = Date()
        var job = ExportJob(options: ExportOptions(), assets: [
            AssetJob(id: "a", state: .done, entryName: "a.jpg", creationDate: now, partIndex: 1),
            AssetJob(id: "b", state: .downloading(progress: 0.3), creationDate: now),
        ], parts: ["T-001.zip"], partBaseName: "T")
        try storage.prepareJobDirectory(for: job.id)
        try storage.save(job)
        FileManager.default.createFile(atPath: storage.jobDirectory(for: job.id).appendingPathComponent("T-001.zip").path, contents: Data())
        FileManager.default.createFile(atPath: storage.jobDirectory(for: job.id).appendingPathComponent("T-002.zip.partial").path, contents: Data())

        #expect(try storage.load(id: job.id) == job)

        let resumable = try #require(storage.loadResumable())
        #expect(resumable.id == job.id)
        #expect(resumable.assets[0].state == .done)
        #expect(resumable.assets[1].state == .waiting)

        // Finished jobs are not offered.
        job.assets[1].state = .done
        job.assets[1].partIndex = 1
        try storage.save(job)
        #expect(storage.loadResumable() == nil)
    }

    @Test func prepareJobDirectoryClearsTempAndPartials() throws {
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let id = UUID()
        try storage.prepareJobDirectory(for: id)
        let leftover = storage.tempDirectory(for: id).appendingPathComponent("junk.bin")
        FileManager.default.createFile(atPath: leftover.path, contents: Data([1]))
        let partial = storage.jobDirectory(for: id).appendingPathComponent("T-001.zip.partial")
        FileManager.default.createFile(atPath: partial.path, contents: Data([1]))

        try storage.prepareJobDirectory(for: id)

        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        #expect(FileManager.default.fileExists(atPath: storage.tempDirectory(for: id).path))
    }

    @Test func unreadableManifestIsIgnored() throws {
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let id = UUID()
        try storage.prepareJobDirectory(for: id)
        try Data("not json".utf8).write(to: storage.manifestURL(for: id))
        #expect(storage.loadResumable() == nil)
    }
}

// MARK: - Policies

@Suite struct PolicyTests {
    @Test func thermalLevels() {
        #expect(ThermalPolicy.level(for: .nominal) == .normal)
        #expect(ThermalPolicy.level(for: .fair) == .normal)
        #expect(ThermalPolicy.level(for: .serious) == .reduced)
        #expect(ThermalPolicy.level(for: .critical) == .paused)
    }

    @Test func lowBatteryWarning() {
        #expect(LowBatteryCheck.shouldWarn(batteryLevel: 0.1, isCharging: false, estimatedBytes: 5_000_000_000))
        #expect(!LowBatteryCheck.shouldWarn(batteryLevel: 0.1, isCharging: true, estimatedBytes: 5_000_000_000))
        #expect(!LowBatteryCheck.shouldWarn(batteryLevel: 0.5, isCharging: false, estimatedBytes: 5_000_000_000))
        #expect(!LowBatteryCheck.shouldWarn(batteryLevel: 0.1, isCharging: false, estimatedBytes: 10_000_000))
        #expect(!LowBatteryCheck.shouldWarn(batteryLevel: -1, isCharging: false, estimatedBytes: 5_000_000_000))
    }
}

// MARK: - Limiter

@Suite struct AsyncLimiterTests {
    private actor Counter {
        var current = 0
        var peak = 0
        func enter() { current += 1; peak = max(peak, current) }
        func leave() { current -= 1 }
    }

    @Test func neverExceedsLimit() async throws {
        let limiter = AsyncLimiter(limit: 2)
        let counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try? await limiter.acquire()
                    await counter.enter()
                    try? await Task.sleep(for: .milliseconds(5))
                    await counter.leave()
                    await limiter.release()
                }
            }
        }
        #expect(await counter.peak == 2)
    }

    @Test func cancelledWaiterIsRemoved() async throws {
        let limiter = AsyncLimiter(limit: 1)
        try await limiter.acquire()
        let waiter = Task { try await limiter.acquire() }
        try await Task.sleep(for: .milliseconds(50))
        waiter.cancel()
        let result = await waiter.result
        #expect(throws: CancellationError.self) { try result.get() }
        await limiter.release()
        try await limiter.acquire() // would hang if the cancelled waiter held a slot
        await limiter.release()
    }
}

// MARK: - Real fetcher against the fake resource manager (6.2, 6.3)

@Suite struct ResourceFetcherTests {
    private func resource(_ name: String = "IMG_1.JPG") -> FakePhotoAssetResource {
        FakePhotoAssetResource(type: .photo, originalFilename: name, assetLocalIdentifier: "a1", estimatedFileSize: 10)
    }

    @Test func streamsDataToFile() async throws {
        let manager = FakePhotoAssetResourceManager()
        let payload = Data(repeating: 7, count: 200_000)
        manager.mockData["IMG_1.JPG"] = payload
        let url = makeTempDir().appendingPathComponent("out.bin")

        let outcome = await ResourceFetcher(manager: manager).fetch(resource(), to: url, stallTimeout: 5) { _ in }

        #expect(outcome == .success(bytes: UInt64(payload.count)))
        #expect(try Data(contentsOf: url) == payload)
    }

    @Test func stallIsDetectedAndFileRemoved() async throws {
        let manager = FakePhotoAssetResourceManager()
        manager.shouldStall = true
        let url = makeTempDir().appendingPathComponent("out.bin")

        let started = Date()
        let outcome = await ResourceFetcher(manager: manager).fetch(resource(), to: url, stallTimeout: 0.4) { _ in }

        #expect(outcome == .stalled)
        #expect(Date().timeIntervalSince(started) < 3)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func errorIsReported() async throws {
        let manager = FakePhotoAssetResourceManager()
        manager.shouldFail = true
        let url = makeTempDir().appendingPathComponent("out.bin")

        let outcome = await ResourceFetcher(manager: manager).fetch(resource(), to: url, stallTimeout: 5) { _ in }

        #expect(outcome == .failed("Simulated error"))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func taskCancellationCancelsRequest() async throws {
        let manager = FakePhotoAssetResourceManager()
        manager.shouldStall = true
        let url = makeTempDir().appendingPathComponent("out.bin")
        let fetcher = ResourceFetcher(manager: manager)

        let task = Task { await fetcher.fetch(resource(), to: url, stallTimeout: 30) { _ in } }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()

        #expect(await task.value == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}

// MARK: - Coordinator (6.9)

@Suite struct ExportCoordinatorTests {
    private func makeCoordinator(
        job: ExportJob, library: FakePhotoLibrary, storage: ExportStorage, fetcher: FakeFetcher,
        configuration: ExportConfiguration = fastConfig
    ) -> ExportCoordinator {
        ExportCoordinator(job: job, library: library, storage: storage, fetcher: fetcher, configuration: configuration)
    }

    @Test func happyPathProducesValidZipAndCleansUp() async throws {
        let library = makeLibrary(count: 6)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: (1...6).map { "a\($0)" })
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: FakeFetcher())

        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        let snap = await coordinator.snapshot
        #expect(snap.runState == .finished)
        #expect(snap.job.assets.allSatisfy { $0.state == .done })
        #expect(snap.job.parts == ["T-001.zip"])
        #expect(snap.job.summary == ExportSummary(succeeded: 6, skipped: 0, failed: []))
        let zip = storage.jobDirectory(for: job.id).appendingPathComponent("T-001.zip")
        #expect(try zipEntries(zip) == (1...6).map { "IMG_\($0).JPG" }.sorted())
        #expect(!FileManager.default.fileExists(atPath: storage.tempDirectory(for: job.id).path))
        #expect(try storage.load(id: job.id).isFinished)
    }

    @Test func duplicateOriginalNamesGetUniqueEntries() async throws {
        let library = makeLibrary(count: 2)
        library.mockResources["a2"] = [FakePhotoAssetResource(type: .photo, originalFilename: "IMG_1.JPG", assetLocalIdentifier: "a2")]
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1", "a2"])
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: FakeFetcher())

        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        let zip = storage.jobDirectory(for: job.id).appendingPathComponent("T-001.zip")
        #expect(try zipEntries(zip) == ["IMG_1.JPG", "IMG_1_2.JPG"])
    }

    @Test func stalledDownloadIsRetriedAutomatically() async throws {
        let library = makeLibrary(count: 3)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1", "a2", "a3"])
        let fetcher = FakeFetcher { name, attempt in name == "IMG_2.JPG" && attempt == 1 ? .stall : .ok }
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        let snap = await coordinator.snapshot
        #expect(snap.job.assets.allSatisfy { $0.state == .done })
        #expect(fetcher.attempts(for: "IMG_2.JPG") == 2)
        #expect(snap.job.assets[1].retryCount == 2)
        #expect(snap.job.assets[0].retryCount == 1)
    }

    @Test func retryStateIsVisibleWhileWaitingToRetry() async throws {
        let library = makeLibrary(count: 1)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1"])
        let fetcher = FakeFetcher { _, attempt in attempt == 1 ? .stall : .hang }
        let config = ExportConfiguration(retryDelays: [0.01])
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher, configuration: config)

        await coordinator.start()
        // Second attempt is hanging in `downloading` with retryCount 2: the UI can show "retry 2 of 3".
        let seen = await waitUntil {
            let asset = await coordinator.snapshot.job.assets[0]
            if case .downloading = asset.state { return asset.retryCount == 2 }
            return false
        }
        #expect(seen)
        await coordinator.cancel()
    }

    @Test func retriesExhaustedMarksFailedAndQueueContinues() async throws {
        let library = makeLibrary(count: 4)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1", "a2", "a3", "a4"])
        let fetcher = FakeFetcher { name, _ in name == "IMG_2.JPG" ? .stall : .ok }
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        let snap = await coordinator.snapshot
        #expect(snap.runState == .finished)
        #expect(fetcher.attempts(for: "IMG_2.JPG") == 3)
        guard case .failed(let reason) = snap.job.assets[1].state else {
            Issue.record("expected a2 to be failed")
            return
        }
        #expect(reason.contains("stalled"))
        #expect(reason.contains("3 attempts"))
        #expect([0, 2, 3].allSatisfy { snap.job.assets[$0].state == .done })
        #expect(snap.job.summary.succeeded == 3)
        #expect(snap.job.summary.failed == [FailedItem(id: "a2", name: "IMG_2.JPG", reason: reason)])
        let zip = storage.jobDirectory(for: job.id).appendingPathComponent("T-001.zip")
        #expect(try zipEntries(zip) == ["IMG_1.JPG", "IMG_3.JPG", "IMG_4.JPG"])
    }

    @Test func fetchErrorsAreIsolatedPerAsset() async throws {
        let library = makeLibrary(count: 3)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1", "a2", "a3"])
        let fetcher = FakeFetcher { name, _ in name == "IMG_1.JPG" ? .fail("disk on fire") : .ok }
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        let summary = await coordinator.snapshot.job.summary
        #expect(summary.succeeded == 2)
        #expect(summary.failed.count == 1)
        #expect(summary.failed.first?.reason.contains("disk on fire") == true)
    }

    @Test func assetMissingFromLibraryFailsWithoutBlockingOthers() async throws {
        let library = makeLibrary(count: 2)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1", "a2", "gone"])
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: FakeFetcher())

        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        let summary = await coordinator.snapshot.job.summary
        #expect(summary.succeeded == 2)
        #expect(summary.failed.map(\.id) == ["gone"])
    }

    @Test func downloadConcurrencyIsBounded() async throws {
        let library = makeLibrary(count: 12)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: (1...12).map { "a\($0)" })
        let fetcher = FakeFetcher(delay: 0.03)
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        #expect(fetcher.peakConcurrency <= 3)
        #expect(fetcher.peakConcurrency >= 2)
        #expect(await coordinator.snapshot.job.assets.allSatisfy { $0.state == .done })
    }

    @Test func reducedThrottleLimitsToOneDownload() async throws {
        let library = makeLibrary(count: 8)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: (1...8).map { "a\($0)" })
        let fetcher = FakeFetcher(delay: 0.02)
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.setThrottle(.reduced)
        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        #expect(fetcher.peakConcurrency == 1)
        #expect(await coordinator.snapshot.job.assets.allSatisfy { $0.state == .done })
    }

    @Test func criticalThermalPausesUntilCooled() async throws {
        let library = makeLibrary(count: 6)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: (1...6).map { "a\($0)" })
        let fetcher = FakeFetcher()
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.setThrottle(.paused)
        await coordinator.start()
        try await Task.sleep(for: .milliseconds(200))
        #expect(fetcher.allFetchedNames.isEmpty)

        await coordinator.setThrottle(.normal)
        await coordinator.waitUntilRunEnds()
        #expect(await coordinator.snapshot.job.assets.allSatisfy { $0.state == .done })
    }

    @Test func pauseStopsNewWorkAndResumeContinues() async throws {
        let library = makeLibrary(count: 12)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: (1...12).map { "a\($0)" })
        let fetcher = FakeFetcher(delay: 0.05)
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.start()
        _ = await waitUntil { await coordinator.snapshot.job.processedCount >= 1 }
        await coordinator.pause()
        #expect(await waitUntil { await coordinator.snapshot.activeCount == 0 })
        let doneWhenPaused = await coordinator.snapshot.job.processedCount
        #expect(await coordinator.snapshot.runState == .paused)

        try await Task.sleep(for: .milliseconds(300))
        #expect(await coordinator.snapshot.job.processedCount == doneWhenPaused)
        #expect(doneWhenPaused < 12)

        await coordinator.resume()
        await coordinator.waitUntilRunEnds()
        #expect(await coordinator.snapshot.job.assets.allSatisfy { $0.state == .done })
    }

    @Test func skipCancelsStuckDownloadAndQueueContinues() async throws {
        let library = makeLibrary(count: 4)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1", "a2", "a3", "a4"])
        let fetcher = FakeFetcher { name, _ in name == "IMG_1.JPG" ? .hang : .ok }
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.start()
        #expect(await waitUntil {
            if case .downloading = await coordinator.snapshot.job.assets[0].state { return true }
            return false
        })
        await coordinator.skip(assetID: "a1")
        await coordinator.waitUntilRunEnds()

        let snap = await coordinator.snapshot
        #expect(snap.job.assets[0].state == .skipped)
        #expect([1, 2, 3].allSatisfy { snap.job.assets[$0].state == .done })
        #expect(snap.job.summary == ExportSummary(succeeded: 3, skipped: 1, failed: []))
        #expect(snap.runState == .finished)
        let zip = storage.jobDirectory(for: job.id).appendingPathComponent("T-001.zip")
        #expect(try zipEntries(zip) == ["IMG_2.JPG", "IMG_3.JPG", "IMG_4.JPG"])
    }

    @Test func skippingWaitingItemNeverFetchesIt() async throws {
        let library = makeLibrary(count: 3)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1", "a2", "a3"])
        let fetcher = FakeFetcher()
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.skip(assetID: "a2")
        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        #expect(!fetcher.allFetchedNames.contains("IMG_2.JPG"))
        #expect(await coordinator.snapshot.job.assets[1].state == .skipped)
    }

    @Test func cancelStopsWorkAndRemovesEverything() async throws {
        let library = makeLibrary(count: 5)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: (1...5).map { "a\($0)" })
        let fetcher = FakeFetcher { _, _ in .hang }
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.start()
        #expect(await waitUntil { await coordinator.snapshot.activeCount > 0 })
        await coordinator.cancel()

        #expect(await coordinator.snapshot.runState == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: storage.jobDirectory(for: job.id).path))
        try await Task.sleep(for: .milliseconds(1200))
        #expect(!FileManager.default.fileExists(atPath: storage.jobDirectory(for: job.id).path))
    }

    @Test func resumeSkipsAssetsInFinalizedParts() async throws {
        let library = makeLibrary(count: 3)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        var job = await makeJob(library, ids: ["a1", "a2", "a3"])
        // As if the app was killed: a1 packaged in a finalized part, a2 mid-download.
        job.assets[0].state = .done
        job.assets[0].entryName = "IMG_1.JPG"
        job.assets[0].actualSize = 12
        job.assets[0].partIndex = 1
        job.assets[1].state = .downloading(progress: 0.5)
        job.parts = ["T-001.zip"]
        try storage.prepareJobDirectory(for: job.id)
        try storage.save(job)
        FileManager.default.createFile(atPath: storage.jobDirectory(for: job.id).appendingPathComponent("T-001.zip").path, contents: Data())
        FileManager.default.createFile(atPath: storage.jobDirectory(for: job.id).appendingPathComponent("T-002.zip.partial").path, contents: Data([1]))

        let resumed = try #require(storage.loadResumable())
        let fetcher = FakeFetcher()
        let coordinator = makeCoordinator(job: resumed, library: library, storage: storage, fetcher: fetcher)
        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        #expect(fetcher.allFetchedNames.sorted() == ["IMG_2.JPG", "IMG_3.JPG"])
        let snap = await coordinator.snapshot
        #expect(snap.job.assets.allSatisfy { $0.state == .done })
        #expect(snap.job.parts == ["T-001.zip", "T-002.zip"])
        let newPart = storage.jobDirectory(for: job.id).appendingPathComponent("T-002.zip")
        #expect(try zipEntries(newPart) == ["IMG_2.JPG", "IMG_3.JPG"])
    }

    @Test func retryFailedRequeuesOnlyFailedIntoNewPart() async throws {
        let library = makeLibrary(count: 3)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1", "a2", "a3"])
        let fetcher = FakeFetcher { name, _ in name == "IMG_2.JPG" ? .fail("offline") : .ok }
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.start()
        await coordinator.waitUntilRunEnds()
        #expect(await coordinator.snapshot.job.summary.failed.count == 1)
        #expect(await coordinator.snapshot.job.parts == ["T-001.zip"])

        fetcher.setHandler { _, _ in .ok }
        #expect(await coordinator.retryFailed() == 1)
        await coordinator.waitUntilRunEnds()

        let snap = await coordinator.snapshot
        #expect(snap.job.assets.allSatisfy { $0.state == .done })
        #expect(snap.job.parts == ["T-001.zip", "T-002.zip"])
        #expect(fetcher.attempts(for: "IMG_1.JPG") == 1)
        #expect(fetcher.attempts(for: "IMG_3.JPG") == 1)
        let newPart = storage.jobDirectory(for: job.id).appendingPathComponent("T-002.zip")
        #expect(try zipEntries(newPart) == ["IMG_2.JPG"])
    }

    @Test func manifestIsPersistedDuringRun() async throws {
        let library = makeLibrary(count: 3)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        let job = await makeJob(library, ids: ["a1", "a2", "a3"])
        let fetcher = FakeFetcher { name, _ in name == "IMG_3.JPG" ? .hang : .ok }
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: fetcher)

        await coordinator.start()
        #expect(await waitUntil { await coordinator.snapshot.job.assets[0].state == .done })
        await coordinator.checkpoint()

        let onDisk = try storage.load(id: job.id)
        #expect(onDisk.assets[0].state == .done)
        #expect(onDisk.assets[0].entryName == "IMG_1.JPG")
        await coordinator.cancel()
    }

    @Test func nothingToDoFinishesImmediately() async throws {
        let library = makeLibrary(count: 1)
        let storage = ExportStorage(baseDirectory: makeTempDir())
        var job = await makeJob(library, ids: ["a1"])
        job.assets[0].state = .skipped
        let coordinator = makeCoordinator(job: job, library: library, storage: storage, fetcher: FakeFetcher())

        await coordinator.start()
        await coordinator.waitUntilRunEnds()

        #expect(await coordinator.snapshot.runState == .finished)
    }
}
