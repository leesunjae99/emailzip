@preconcurrency import BackgroundTasks
import Foundation

/// Wraps `BGContinuedProcessingTask` (iOS 26+) so an export keeps running after the app leaves the foreground,
/// with system-visible progress. Register the launch handler before submitting,
/// use an identifier matching the wildcard in `BGTaskSchedulerPermittedIdentifiers`, and build the handlers as
/// nonisolated `@Sendable` closures, because the system calls them off the main thread and main-actor-isolated
/// closures trap under Swift 6.
@MainActor
final class ContinuedExportTask {
    private static let prefix = "com.sunjaelee.emailzip.continued.export"

    /// True once the system has started the task (the launch handler ran) and it has not ended.
    private(set) var isActive = false

    private var attached: AnyObject?   // BGContinuedProcessingTask on iOS 26+
    private var generation = 0
    private var wanted = false
    private var lastProcessed = -1
    private var lastTotal = 1

    /// Submits a request. Does nothing before iOS 26. `onExpire` is called (on any thread) if the system ends the task.
    func begin(onExpire: @escaping @Sendable () -> Void) {
        guard #available(iOS 26.0, *) else { return }
        end(success: true)
        generation += 1
        wanted = true
        lastProcessed = -1

        let identifier = "\(Self.prefix).\(UUID().uuidString.prefix(6))"
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil,
            launchHandler: Self.makeLaunchHandler(owner: self, generation: generation, onExpire: onExpire)
        )
        guard registered else { wanted = false; return }

        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "EmailZip export", subtitle: "Starting")
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            wanted = false
        }
    }

    func update(processed: Int, total: Int) {
        guard #available(iOS 26.0, *), let task = attached as? BGContinuedProcessingTask else {
            lastTotal = max(total, 1)
            return
        }
        guard processed != lastProcessed || total != lastTotal else { return }
        lastProcessed = processed
        lastTotal = max(total, 1)
        task.progress.totalUnitCount = Int64(lastTotal)
        task.progress.completedUnitCount = Int64(processed)
        if processed % 5 == 0 || processed == total {
            task.updateTitle("EmailZip export", subtitle: "\(processed) of \(total) items")
        }
    }

    func end(success: Bool) {
        wanted = false
        isActive = false
        if #available(iOS 26.0, *), let task = attached as? BGContinuedProcessingTask {
            task.setTaskCompleted(success: success)
        }
        attached = nil
    }

    nonisolated private static func makeLaunchHandler(
        owner: ContinuedExportTask,
        generation: Int,
        onExpire: @escaping @Sendable () -> Void
    ) -> @Sendable (BGTask) -> Void {
        { bgTask in
            guard #available(iOS 26.0, *), let continued = bgTask as? BGContinuedProcessingTask else { return }
            installExpirationHandler(on: continued, onExpire: onExpire)
            nonisolated(unsafe) let box = continued
            Task { @MainActor in owner.attach(box, generation: generation) }
        }
    }

    @available(iOS 26.0, *)
    nonisolated private static func installExpirationHandler(
        on task: BGContinuedProcessingTask,
        onExpire: @escaping @Sendable () -> Void
    ) {
        task.expirationHandler = { @Sendable in onExpire() }
    }

    @available(iOS 26.0, *)
    private func attach(_ task: BGContinuedProcessingTask, generation: Int) {
        // The export may have ended (or been replaced) before the system started the task.
        guard wanted, generation == self.generation else {
            task.setTaskCompleted(success: true)
            return
        }
        attached = task
        isActive = true
        task.progress.totalUnitCount = Int64(lastTotal)
        task.progress.completedUnitCount = Int64(max(lastProcessed, 0))
    }
}
