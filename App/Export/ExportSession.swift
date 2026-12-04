import ExportCore
import Observation
import SwiftUI
import UIKit

/// Owns the running export for the UI: starts and resumes jobs, mirrors coordinator snapshots, keeps the
/// screen awake, applies thermal throttling, and handles leaving the foreground (6.7, 6.8).
@MainActor @Observable
final class ExportSession {
    private(set) var snapshot: ExportSnapshot?
    var isPresenting = false
    private(set) var isPreparing = false
    /// An unfinished export found on disk at launch; the UI offers to resume or discard it.
    private(set) var resumable: ExportJob?
    /// Why the export is paused although the user did not pause it.
    private(set) var notice: String?

    var isBusy: Bool { isPresenting || isPreparing }

    @ObservationIgnored let storage: ExportStorage
    @ObservationIgnored private let library: PhotoLibraryProtocol
    @ObservationIgnored private var coordinator: ExportCoordinator?
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var thermalTask: Task<Void, Never>?
    @ObservationIgnored private let continued = ContinuedExportTask()
    @ObservationIgnored private var autoPaused = false
    @ObservationIgnored private var backgroundTaskID = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var flushingBackground = false

    init(library: PhotoLibraryProtocol = PHPhotoLibraryWrapper.shared) {
        self.library = library
        self.storage = (try? ExportStorage.applicationSupport())
            ?? ExportStorage(baseDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true))
        self.resumable = storage.loadResumable()
    }

    // MARK: Start, resume, discard

    func start(identifiers: [String], options: ExportOptions) {
        guard !isBusy, !identifiers.isEmpty else { return }
        isPreparing = true
        isPresenting = true
        snapshot = nil
        let library = library
        Task {
            let job = await ExportJobFactory.makeJob(identifiers: identifiers, options: options, library: library)
            isPreparing = false
            begin(job)
        }
    }

    func resumeUnfinished() {
        guard !isBusy, let job = resumable else { return }
        resumable = nil
        isPresenting = true
        snapshot = nil
        begin(job)
    }

    func discardUnfinished() {
        if let job = resumable { storage.removeJob(id: job.id) }
        resumable = nil
    }

    /// True when a large export is about to start on a low battery without power (6.8).
    func shouldWarnLowBattery(estimatedBytes: UInt64) -> Bool {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let charging = device.batteryState == .charging || device.batteryState == .full
        return LowBatteryCheck.shouldWarn(batteryLevel: device.batteryLevel, isCharging: charging, estimatedBytes: estimatedBytes)
    }

    private func begin(_ job: ExportJob) {
        let coordinator = ExportCoordinator(job: job, library: library, storage: storage)
        self.coordinator = coordinator
        autoPaused = false
        notice = nil

        listenTask = Task {
            for await update in coordinator.updates { apply(update) }
        }
        thermalTask = Task {
            for await _ in NotificationCenter.default.notifications(named: ProcessInfo.thermalStateDidChangeNotification) {
                await coordinator.setThrottle(ThermalPolicy.level(for: ProcessInfo.processInfo.thermalState))
            }
        }
        Task {
            await coordinator.setThrottle(ThermalPolicy.level(for: ProcessInfo.processInfo.thermalState))
            await coordinator.start()
        }
        beginContinuedTask()
    }

    // MARK: Controls

    func pause() {
        autoPaused = false
        notice = nil
        Task { await coordinator?.pause() }
    }

    func resume() {
        autoPaused = false
        notice = nil
        Task { await coordinator?.resume() }
    }

    func skip(assetID: String) {
        Task { await coordinator?.skip(assetID: assetID) }
    }

    func retryFailed() {
        Task {
            if let count = await coordinator?.retryFailed(), count > 0 { beginContinuedTask() }
        }
    }

    func cancel() {
        guard let coordinator else { close(); return }
        Task {
            await coordinator.cancel()
            continued.end(success: false)
            close()
        }
    }

    /// Dismisses the progress screen. Files and the manifest stay on disk (an unfinished job can be resumed).
    func close() {
        listenTask?.cancel()
        thermalTask?.cancel()
        listenTask = nil
        thermalTask = nil
        coordinator = nil
        snapshot = nil
        notice = nil
        autoPaused = false
        continued.end(success: true)
        endBackgroundTime()
        UIApplication.shared.isIdleTimerDisabled = false
        isPresenting = false
    }

    // MARK: Snapshots

    private func apply(_ update: ExportSnapshot) {
        snapshot = update
        UIApplication.shared.isIdleTimerDisabled = update.runState == .running
        continued.update(processed: update.job.processedCount, total: update.job.assets.count)

        switch update.runState {
        case .finished, .idle, .cancelled:
            continued.end(success: update.runState == .finished)
        case .running, .paused:
            break
        }

        // After going to the background without a continued task: once in-flight assets finish, save and release.
        if backgroundTaskID != .invalid, update.activeCount == 0, !flushingBackground {
            flushingBackground = true
            Task {
                await coordinator?.checkpoint()
                endBackgroundTime()
                flushingBackground = false
            }
        }
    }

    // MARK: Foreground / background (6.7)

    func scenePhaseChanged(_ phase: ScenePhase) {
        guard let snapshot, coordinator != nil else { return }
        switch phase {
        case .background:
            guard snapshot.runState == .running else { return }
            if continued.isActive {
                Task { await coordinator?.checkpoint() }
            } else {
                pauseForBackground(message: "Paused while EmailZip was in the background. It continues when you return.")
            }
        case .active:
            if autoPaused {
                autoPaused = false
                notice = nil
                Task { await coordinator?.resume() }
            }
            endBackgroundTime()
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    /// Stops starting new assets, lets the current ones finish within the granted background time, then saves.
    private func pauseForBackground(message: String) {
        autoPaused = true
        notice = message
        beginBackgroundTime()
        Task { await coordinator?.pause() }
    }

    private func beginContinuedTask() {
        let session = self
        continued.begin {
            Task { @MainActor in session.continuedTaskExpired() }
        }
    }

    private func continuedTaskExpired() {
        continued.end(success: false)
        guard snapshot?.runState == .running else { return }
        pauseForBackground(message: "The system ended background processing. Open EmailZip to continue.")
    }

    private func beginBackgroundTime() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(
            withName: "emailzip-checkpoint",
            expirationHandler: Self.makeExpirationHandler(for: self)
        )
    }

    nonisolated private static func makeExpirationHandler(for session: ExportSession) -> @Sendable () -> Void {
        { Task { @MainActor in await session.backgroundTimeExpired() } }
    }

    private func backgroundTimeExpired() async {
        await coordinator?.checkpoint()
        endBackgroundTime()
    }

    private func endBackgroundTime() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}
