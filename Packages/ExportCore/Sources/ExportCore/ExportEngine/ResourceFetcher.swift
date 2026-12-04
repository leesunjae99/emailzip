import Foundation
@preconcurrency import Photos

public enum ResourceFetchOutcome: Sendable, Equatable {
    case success(bytes: UInt64)
    /// No data and no progress for `stallTimeout` seconds; the request was cancelled.
    case stalled
    case cancelled
    case failed(String)
}

public protocol ResourceFetching: Sendable {
    /// Writes the resource's data to `url`, downloading from iCloud if needed. `progress` is 0...1 and
    /// may be called from any thread. A partial file is removed unless the outcome is `.success`.
    func fetch(
        _ resource: PhotoAssetResourceProtocol,
        to url: URL,
        stallTimeout: TimeInterval,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> ResourceFetchOutcome
}

/// Fetches one resource with `requestData` (not `writeData`: only `requestData` returns a request ID that
/// `cancelDataRequest` accepts, which the stall watchdog needs). Data is streamed to disk chunk by chunk,
/// so memory stays flat for large videos.
public struct ResourceFetcher: ResourceFetching {
    private let manager: PhotoAssetResourceManagerProtocol

    public init(manager: PhotoAssetResourceManagerProtocol = PHPhotoAssetResourceManager.shared) {
        self.manager = manager
    }

    public func fetch(
        _ resource: PhotoAssetResourceProtocol,
        to url: URL,
        stallTimeout: TimeInterval,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> ResourceFetchOutcome {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fileManager.removeItem(at: url)
        guard fileManager.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else {
            return .failed("Cannot create temporary file \(url.lastPathComponent)")
        }

        let manager = self.manager
        let context = FetchContext(handle: handle, expectedBytes: resource.estimatedFileSize, progress: progress)

        let interval = max(0.01, min(1.0, stallTimeout / 4))
        let watchdog = Task.detached {
            while !Task.isCancelled && !context.isFinished {
                try? await Task.sleep(for: .seconds(interval))
                if !context.isFinished, context.secondsSinceActivity() > stallTimeout {
                    context.cancelRequest(using: manager)
                    context.complete(.stalled)
                }
            }
        }

        let outcome: ResourceFetchOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ResourceFetchOutcome, Never>) in
                context.install(continuation)

                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                options.progressHandler = { context.noteNetworkProgress($0) }

                let id = manager.requestData(
                    for: resource,
                    options: options,
                    dataReceivedHandler: { context.append($0) },
                    completionHandler: { error in
                        if let error {
                            context.complete(.failed(error.localizedDescription))
                        } else {
                            context.complete(context.successOutcome())
                        }
                    }
                )
                if context.setRequestID(id) {
                    // Finished (e.g. cancelled) before the request existed.
                    manager.cancelDataRequest(id)
                }
            }
        } onCancel: {
            context.cancelRequest(using: manager)
            context.complete(.cancelled)
        }

        watchdog.cancel()
        context.closeHandle()
        if case .success = outcome {} else { try? fileManager.removeItem(at: url) }
        return outcome
    }
}

private final class FetchContext: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private let expectedBytes: UInt64
    private let progress: @Sendable (Double) -> Void

    private var continuation: CheckedContinuation<ResourceFetchOutcome, Never>?
    private var outcome: ResourceFetchOutcome?
    private var requestID: Int32?
    private var lastActivity = Date()
    private var bytes: UInt64 = 0
    private var networkProgress = 0.0
    private var lastReported = 0.0
    private var writeError: String?
    private var handleClosed = false

    init(handle: FileHandle, expectedBytes: UInt64, progress: @escaping @Sendable (Double) -> Void) {
        self.handle = handle
        self.expectedBytes = expectedBytes
        self.progress = progress
    }

    func install(_ continuation: CheckedContinuation<ResourceFetchOutcome, Never>) {
        lock.lock()
        if let outcome {
            lock.unlock()
            continuation.resume(returning: outcome)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    /// Returns true if the fetch already finished, so the caller must cancel the new request.
    func setRequestID(_ id: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        requestID = id
        return outcome != nil
    }

    func noteNetworkProgress(_ value: Double) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        networkProgress = max(networkProgress, value)
        lastActivity = Date()
        let report = nextReport()
        lock.unlock()
        if let report { progress(report) }
    }

    func append(_ data: Data) {
        lock.lock()
        guard outcome == nil, !handleClosed else { lock.unlock(); return }
        lastActivity = Date()
        do {
            try handle.write(contentsOf: data)
            bytes += UInt64(data.count)
        } catch {
            writeError = error.localizedDescription
        }
        let report = nextReport()
        lock.unlock()
        if let report { progress(report) }
    }

    /// Caller holds the lock. Returns a value only when progress moved by at least 1%.
    private func nextReport() -> Double? {
        var value = networkProgress
        if expectedBytes > 0 { value = max(value, Double(bytes) / Double(expectedBytes)) }
        value = min(value, 0.99)
        guard value - lastReported >= 0.01 else { return nil }
        lastReported = value
        return value
    }

    func successOutcome() -> ResourceFetchOutcome {
        lock.lock(); defer { lock.unlock() }
        if let writeError { return .failed("Write failed: \(writeError)") }
        return .success(bytes: bytes)
    }

    var isFinished: Bool {
        lock.lock(); defer { lock.unlock() }
        return outcome != nil
    }

    func secondsSinceActivity() -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(lastActivity)
    }

    func cancelRequest(using manager: PhotoAssetResourceManagerProtocol) {
        lock.lock()
        let id = requestID
        lock.unlock()
        if let id { manager.cancelDataRequest(id) }
    }

    /// First call wins; resumes the continuation exactly once.
    func complete(_ result: ResourceFetchOutcome) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = result
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: result)
    }

    func closeHandle() {
        lock.lock(); defer { lock.unlock() }
        guard !handleClosed else { return }
        handleClosed = true
        try? handle.close()
    }
}
