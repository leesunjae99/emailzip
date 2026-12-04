import Foundation
@preconcurrency import Photos

public struct ExportConfiguration: Sendable, Equatable {
    public var maxDownloads: Int
    public var maxConversions: Int
    /// Seconds without data or progress before a download is cancelled.
    public var stallTimeout: TimeInterval
    /// Download attempts per resource before the asset is marked failed.
    public var maxAttempts: Int
    /// Delay before attempt 2, 3, ...; the last value repeats.
    public var retryDelays: [TimeInterval]

    public init(
        maxDownloads: Int = 3,
        maxConversions: Int = 1,
        stallTimeout: TimeInterval = 60,
        maxAttempts: Int = 3,
        retryDelays: [TimeInterval] = [2, 8]
    ) {
        self.maxDownloads = max(1, maxDownloads)
        self.maxConversions = max(1, maxConversions)
        self.stallTimeout = stallTimeout
        self.maxAttempts = max(1, maxAttempts)
        self.retryDelays = retryDelays.isEmpty ? [0] : retryDelays
    }
}

public enum ExportRunState: Sendable, Equatable {
    /// Not running: before start, or stopped by an error (see `errorMessage`).
    case idle
    case running
    case paused
    /// Every asset is done, failed or skipped and all zip parts are finalized.
    case finished
    case cancelled
}

public struct ExportSnapshot: Sendable {
    public var job: ExportJob
    public var runState: ExportRunState
    public var throttle: ThrottleLevel
    /// Assets currently being processed. While paused and above zero the pause is still taking effect.
    public var activeCount: Int
    public var errorMessage: String?
}

/// Runs an `ExportJob`: per asset `fetch -> convert -> zip-append -> cleanup` (design D3), with bounded
/// download/conversion concurrency, one zip writer, stall retry, pause/skip/cancel and manifest persistence.
public actor ExportCoordinator {
    public nonisolated let updates: AsyncStream<ExportSnapshot>
    private let continuation: AsyncStream<ExportSnapshot>.Continuation

    private let library: PhotoLibraryProtocol
    private let storage: ExportStorage
    private let fetcher: ResourceFetching
    private let imageConverter: ImageConverterProtocol
    private let videoConverter: VideoConverterProtocol
    private let packagerFactory: ExportPackagerFactory
    private let configuration: ExportConfiguration
    private let selector = ResourceSelector()
    private let downloads: AsyncLimiter
    private let conversions: AsyncLimiter

    private var job: ExportJob
    private let indexByID: [String: Int]

    private var runState: ExportRunState = .idle
    private var throttle: ThrottleLevel = .normal
    private var errorMessage: String?
    private var paused = false
    private var cancelled = false
    private var runTask: Task<Void, Never>?
    private var sink: PackageSink?
    /// Parts finalized before the current run (resume, retry-failed); the writer only knows its own.
    private var priorParts: [String] = []
    private var namer = EntryNamer()
    private var cursor = 0
    private var inFlight: [String: Task<Void, Never>] = [:]
    private var skipRequests: Set<String> = []
    private var holdWaiters: [CheckedContinuation<Void, Never>] = []

    private var manifestDirty = false
    private var lastSave = Date.distantPast
    private var lastPublish = Date.distantPast
    private var trailingScheduled = false

    private struct PipelineFailure: Error { let reason: String }

    public init(
        job: ExportJob,
        library: PhotoLibraryProtocol,
        storage: ExportStorage,
        fetcher: ResourceFetching = ResourceFetcher(),
        imageConverter: ImageConverterProtocol = ImageConverter(),
        videoConverter: VideoConverterProtocol = VideoConverter(),
        packagerFactory: @escaping ExportPackagerFactory = ExportPackagers.splitZip,
        configuration: ExportConfiguration = ExportConfiguration()
    ) {
        let stream = AsyncStream.makeStream(of: ExportSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        self.updates = stream.stream
        self.continuation = stream.continuation
        self.job = job
        self.library = library
        self.storage = storage
        self.fetcher = fetcher
        self.imageConverter = imageConverter
        self.videoConverter = videoConverter
        self.packagerFactory = packagerFactory
        self.configuration = configuration
        self.downloads = AsyncLimiter(limit: configuration.maxDownloads)
        self.conversions = AsyncLimiter(limit: configuration.maxConversions)
        self.indexByID = Dictionary(job.assets.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Public control

    public var snapshot: ExportSnapshot {
        ExportSnapshot(job: job, runState: runState, throttle: throttle, activeCount: inFlight.count, errorMessage: errorMessage)
    }

    /// Starts (or restarts after `retryFailed`) processing of waiting assets.
    public func start() {
        guard runTask == nil, !cancelled else { return }
        errorMessage = nil
        paused = false
        runState = .running
        runTask = Task { await self.run() }
        didChange(discrete: true, force: true)
    }

    /// Stops starting new assets; assets already in flight finish.
    public func pause() {
        guard runTask != nil, !paused else { return }
        paused = true
        runState = .paused
        didChange(discrete: true, force: true)
    }

    public func resume() {
        guard runTask != nil, paused else { return }
        paused = false
        runState = .running
        releaseHold()
        didChange(discrete: true, force: true)
    }

    /// Stops all work and removes the job directory (temporary files, parts and manifest).
    public func cancel() async {
        guard !cancelled else { return }
        cancelled = true
        for task in inFlight.values { task.cancel() }
        runTask?.cancel()
        releaseHold()
        await runTask?.value
        storage.removeJob(id: job.id)
        runState = .cancelled
        didChange(discrete: false, force: true)
        continuation.finish()
    }

    /// Cancels a downloading/converting asset or drops a waiting one; the queue continues.
    public func skip(assetID: String) {
        guard let index = indexByID[assetID] else { return }
        switch job.assets[index].state {
        case .done, .skipped, .failed:
            return
        case .waiting where inFlight[assetID] == nil:
            job.assets[index].reset()
            job.assets[index].state = .skipped
            didChange(discrete: true)
        default:
            skipRequests.insert(assetID)
            inFlight[assetID]?.cancel()
        }
    }

    /// Re-queues failed assets and starts a new run (new zip part). Only when no run is active.
    @discardableResult
    public func retryFailed() -> Int {
        guard runTask == nil, !cancelled else { return 0 }
        let count = job.requeueFailed()
        if count > 0 { start() }
        return count
    }

    public func setThrottle(_ level: ThrottleLevel) async {
        guard level != throttle else { return }
        throttle = level
        let reduced = level != .normal
        await downloads.setLimit(reduced ? 1 : configuration.maxDownloads)
        await conversions.setLimit(reduced ? 1 : configuration.maxConversions)
        if !isHeld { releaseHold() }
        didChange(discrete: false, force: true)
    }

    /// Saves the manifest now (e.g. when the app is backgrounded).
    public func checkpoint() {
        saveManifest()
        publishNow()
    }

    /// Returns when the current run has ended (finished, or cancelled). Immediate if no run is active.
    public func waitUntilRunEnds() async {
        await runTask?.value
    }

    // MARK: Run loop

    private func run() async {
        do {
            try storage.prepareJobDirectory(for: job.id)
            priorParts = job.parts
            let directory = storage.jobDirectory(for: job.id)
            let baseName = job.partBaseName
            let maxPart = job.options.maxPartSize
            let start = job.nextPartIndex
            let factory = packagerFactory
            sink = try PackageSink { try factory(directory, baseName, maxPart, start) }
        } catch {
            errorMessage = "Could not prepare the export: \(error.localizedDescription)"
            runState = .idle
            runTask = nil
            didChange(discrete: false, force: true)
            return
        }

        namer = EntryNamer()
        for asset in job.assets where asset.state == .done {
            if let name = asset.entryName { namer.reserve(name) }
            if let name = asset.pairedEntryName { namer.reserve(name) }
        }
        cursor = 0

        let workers = configuration.maxDownloads + configuration.maxConversions
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<workers {
                group.addTask { await self.workerLoop() }
            }
        }

        if cancelled {
            await sink?.abort()
            sink = nil
            runTask = nil
            return
        }

        do {
            if let sink { job.parts = priorParts + (try await sink.finish()) }
        } catch {
            errorMessage = "Could not finish the zip files: \(error.localizedDescription)"
        }
        sink = nil
        storage.removeTemporaryFiles(for: job.id)
        runState = job.isFinished ? .finished : .idle
        runTask = nil
        didChange(discrete: true, force: true)
    }

    private func workerLoop() async {
        while !cancelled && !Task.isCancelled {
            await waitWhileHeld()
            if cancelled || Task.isCancelled { break }
            guard let index = claimNext() else { break }
            let id = job.assets[index].id
            let task = Task { await self.process(index: index) }
            inFlight[id] = task
            didChange(discrete: false)
            await task.value
            inFlight[id] = nil
        }
    }

    private func claimNext() -> Int? {
        while cursor < job.assets.count {
            let index = cursor
            cursor += 1
            if job.assets[index].state == .waiting { return index }
        }
        return nil
    }

    private var isHeld: Bool { paused || throttle == .paused }

    private func waitWhileHeld() async {
        while isHeld && !cancelled {
            await withCheckedContinuation { holdWaiters.append($0) }
        }
    }

    private func releaseHold() {
        let waiters = holdWaiters
        holdWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    // MARK: Per-asset pipeline

    private func process(index: Int) async {
        let id = job.assets[index].id
        do {
            try await runPipeline(index: index)
        } catch is CancellationError {
            if skipRequests.remove(id) != nil {
                job.assets[index].reset()
                job.assets[index].state = .skipped
            } else {
                job.assets[index].reset()
            }
            didChange(discrete: true)
        } catch let failure as PipelineFailure {
            job.assets[index].state = .failed(reason: failure.reason)
            didChange(discrete: true)
        } catch {
            job.assets[index].state = .failed(reason: error.localizedDescription)
            didChange(discrete: true)
        }
    }

    private func runPipeline(index: Int) async throws {
        try Task.checkCancellation()
        let id = job.assets[index].id
        guard let asset = library.fetchAssets(withLocalIdentifiers: [id]).first else {
            throw PipelineFailure(reason: "No longer in the photo library")
        }
        let resources = library.fetchAssetResources(for: asset)
        guard let plan = selector.plan(for: asset, resources: resources, options: job.options) else {
            throw PipelineFailure(reason: "No exportable file found for this item")
        }
        guard let sink else { throw CancellationError() }

        let workDirectory = storage.tempDirectory(for: job.id).appendingPathComponent(String(index), isDirectory: true)
        try? FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        // Edited photos report names like "FullSizeRender.jpg"; the original resource has the real name.
        let nameSource = resources.first { $0.type == .photo || $0.type == .video } ?? plan.primary.resource
        let stem = (nameSource.originalFilename as NSString).deletingPathExtension

        var outputs: [(url: URL, entryName: String)] = []
        for selected in plan.allResources {
            let source = try await download(selected, index: index, directory: workDirectory)
            let converted = try await convert(selected, source: source, index: index, directory: workDirectory)
            try? FileManager.default.removeItem(at: source)
            outputs.append((converted.url, (stem.isEmpty ? "file" : stem) + "." + converted.fileExtension))
        }

        try Task.checkCancellation()
        setState(index, .packaging)
        // From here on the zip is being modified, so the asset is completed even if a skip arrives.
        var names: [String] = []
        var lastPart = 0
        var totalSize: UInt64 = 0
        var partsChanged = false
        for output in outputs {
            let name = namer.uniqueName(for: output.entryName)
            let size = (try? FileManager.default.attributesOfItem(atPath: output.url.path)[.size] as? NSNumber)?.uint64Value ?? 0
            let entry: PackagedEntry
            do {
                entry = try await sink.add(fileAt: output.url, name: name, modified: asset.creationDate ?? job.assets[index].creationDate)
            } catch {
                throw PipelineFailure(reason: "Could not add to the zip: \(error.localizedDescription)")
            }
            try? FileManager.default.removeItem(at: output.url)
            if priorParts.count + entry.finalizedParts.count != job.parts.count {
                job.parts = priorParts + entry.finalizedParts
                partsChanged = true
            }
            names.append(name)
            lastPart = entry.partIndex
            totalSize += size
        }

        skipRequests.remove(id)
        job.assets[index].state = .done
        job.assets[index].actualSize = totalSize
        job.assets[index].entryName = names.first
        job.assets[index].pairedEntryName = names.count > 1 ? names[1] : nil
        job.assets[index].partIndex = lastPart
        didChange(discrete: true, force: partsChanged)
    }

    private func download(_ selected: SelectedResource, index: Int, directory: URL) async throws -> URL {
        let sourceExtension = (selected.resource.originalFilename as NSString).pathExtension
        let url = directory.appendingPathComponent("\(selected.role.rawValue)-source" + (sourceExtension.isEmpty ? "" : ".\(sourceExtension)"))
        let fetcher = self.fetcher
        let timeout = configuration.stallTimeout

        for attempt in 1...configuration.maxAttempts {
            try Task.checkCancellation()
            try await downloads.acquire()
            setState(index, .downloading(progress: 0), attempt: attempt)
            let outcome = await fetcher.fetch(selected.resource, to: url, stallTimeout: timeout) { fraction in
                Task { await self.noteProgress(index: index, fraction: fraction) }
            }
            await downloads.release()

            let reason: String
            switch outcome {
            case .success:
                return url
            case .cancelled:
                throw CancellationError()
            case .stalled:
                reason = "Download stalled (no progress for \(Int(timeout)) s)"
            case .failed(let message):
                reason = "Download failed: \(message)"
            }

            if attempt == configuration.maxAttempts {
                throw PipelineFailure(reason: "\(reason) after \(attempt) attempts")
            }
            // Back to waiting so the UI shows a retry is pending; retryCount stays at the failed attempt.
            setState(index, .waiting)
            let delays = configuration.retryDelays
            try await Task.sleep(for: .seconds(delays[min(attempt - 1, delays.count - 1)]))
        }
        throw PipelineFailure(reason: "Download failed")
    }

    private func convert(
        _ selected: SelectedResource, source: URL, index: Int, directory: URL
    ) async throws -> (url: URL, fileExtension: String) {
        let fileExtension = selector.targetExtension(for: selected, options: job.options)
        let destination = directory.appendingPathComponent("\(selected.role.rawValue)-output.\(fileExtension.lowercased())")
        let options = job.options
        let imageConverter = self.imageConverter
        let videoConverter = self.videoConverter
        let role = selected.role

        try await conversions.acquire()
        setState(index, .converting)
        do {
            switch role {
            case .primaryPhoto:
                try await Task.detached {
                    try imageConverter.convert(from: source, to: destination, options: ImageConversionOptions(options: options))
                }.value
            case .primaryVideo, .livePhotoPairedVideo:
                try await videoConverter.convert(
                    from: source, to: destination, options: VideoConversionOptions(options: options), progressHandler: nil
                )
            }
            await conversions.release()
        } catch is CancellationError {
            await conversions.release()
            throw CancellationError()
        } catch {
            await conversions.release()
            throw PipelineFailure(reason: "Conversion failed: \(error.localizedDescription)")
        }
        return (destination, fileExtension)
    }

    // MARK: State, persistence and publishing

    private func noteProgress(index: Int, fraction: Double) {
        guard case .downloading(let old) = job.assets[index].state, fraction > old else { return }
        job.assets[index].state = .downloading(progress: fraction)
        didChange(discrete: false)
    }

    private func setState(_ index: Int, _ state: AssetState, attempt: Int? = nil) {
        job.assets[index].state = state
        if let attempt { job.assets[index].retryCount = attempt }
        didChange(discrete: true)
    }

    /// Discrete changes mark the manifest dirty (saved at most once per second, immediately when `force`);
    /// snapshots are published at most every 0.2 s, with a trailing publish so the last change is never lost.
    private func didChange(discrete: Bool, force: Bool = false) {
        if discrete {
            manifestDirty = true
            job.updatedAt = Date()
        }
        let now = Date()
        if manifestDirty && (force || now.timeIntervalSince(lastSave) >= 1) { saveManifest() }
        if force || now.timeIntervalSince(lastPublish) >= 0.2 {
            publishNow()
        } else if !trailingScheduled {
            trailingScheduled = true
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                self.trailingTick()
            }
        }
    }

    private func trailingTick() {
        trailingScheduled = false
        if manifestDirty && Date().timeIntervalSince(lastSave) >= 1 { saveManifest() }
        publishNow()
        if manifestDirty {
            trailingScheduled = true
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                self.trailingTick()
            }
        }
    }

    private func saveManifest() {
        guard !cancelled else { manifestDirty = false; return }
        try? storage.save(job)
        manifestDirty = false
        lastSave = Date()
    }

    private func publishNow() {
        lastPublish = Date()
        continuation.yield(snapshot)
    }
}
