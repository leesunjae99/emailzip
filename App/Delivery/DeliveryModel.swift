import ExportCore
import Network
import Observation
import UIKit

/// Runs the Wi-Fi download server for one export and mirrors its state for `DeliveryView` (7.1 to 7.4).
/// The server only lives while the transfer screen is visible and the app is in the foreground.
@MainActor @Observable
final class DeliveryModel {
    enum Phase: Equatable {
        case idle
        case noNetwork
        case starting
        case serving
        case permissionDenied
        case stopped(String)
        case failed(String)
    }

    let exportID: UUID
    private(set) var phase: Phase = .idle
    private(set) var parts: [ExportPartFile] = []
    private(set) var fetched: Set<String> = []
    /// Set when the user chose Keep on the delete prompt; reset on every start.
    private(set) var deletePromptDismissed = false
    private(set) var ipURL = ""
    private(set) var hostURL = ""
    private(set) var networkKind: LocalAddress.Kind?

    @ObservationIgnored private let storage: ExportStorage
    @ObservationIgnored private var server: DeliveryServer?
    @ObservationIgnored private var address: LocalAddress?
    @ObservationIgnored private var generation = 0

    init(storage: ExportStorage, exportID: UUID) {
        self.storage = storage
        self.exportID = exportID
        reloadParts()
    }

    func reloadParts() {
        parts = storage.partFiles(for: exportID)
    }

    /// Every zip part of this export was sent to the PC.
    var allPartsSent: Bool {
        !parts.isEmpty && parts.allSatisfy { fetched.contains($0.name) }
    }

    /// Ask whether to delete the export: all parts were sent and the user has not said Keep yet.
    var shouldOfferDelete: Bool { allPartsSent && !deletePromptDismissed }

    func keepExport() {
        deletePromptDismissed = true
    }

    /// Stops the server and removes the whole export from this iPhone. Only called after a confirmation.
    func deleteExport() {
        stopServer()
        phase = .idle
        storage.removeJob(id: exportID)
        parts = []
        fetched = []
    }

    // MARK: Start and stop

    func start() {
        stopServer()
        reloadParts()
        guard !parts.isEmpty else {
            phase = .failed("This export has no zip files to send.")
            return
        }
        guard let address = LocalNetwork.currentAddress() else {
            networkKind = nil
            phase = .noNetwork
            return
        }
        self.address = address
        networkKind = address.kind
        fetched = []
        deletePromptDismissed = false
        phase = .starting
        UIApplication.shared.isIdleTimerDisabled = true

        let generation = self.generation
        let server = DeliveryServer(
            directory: storage.jobDirectory(for: exportID),
            partNames: parts.map(\.name),
            // Hotspot clients arrive on a bridge interface, which is not `.wifi`.
            interfaceType: address.kind == .wifi ? .wifi : nil,
            preferredPort: 8080,
            bonjourName: "EmailZip",
            events: DeliveryServerEvents(
                ready: { [weak self] port in
                    Task { @MainActor in self?.serverReady(port: port, generation: generation) }
                },
                waiting: { [weak self] error in
                    let denied = LocalNetwork.isPermissionDenied(error)
                    Task { @MainActor in self?.serverWaiting(permissionDenied: denied, generation: generation) }
                },
                down: { [weak self] reason in
                    Task { @MainActor in self?.serverDown(reason, generation: generation) }
                },
                fetched: { [weak self] name in
                    Task { @MainActor in self?.partFetched(name, generation: generation) }
                }
            )
        )
        self.server = server
        server.start()
    }

    /// Stops the server. A non-nil `reason` is shown to the user instead of the idle state.
    func stop(reason: String? = nil) {
        let wasRunning = server != nil
        stopServer()
        if let reason, wasRunning {
            phase = .stopped(reason)
        } else if wasRunning {
            phase = .idle
        }
    }

    private func stopServer() {
        generation += 1
        server?.stop()
        server = nil
        ipURL = ""
        hostURL = ""
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Server events

    private func serverReady(port: UInt16, generation: Int) {
        guard generation == self.generation, let server else { return }
        // Re-read the address: it can change when the phone switches networks.
        let current = LocalNetwork.currentAddress() ?? address
        guard let current else { return phase = .noNetwork }
        let host = LocalNetwork.bonjourHostName(ProcessInfo.processInfo.hostName)
        ipURL = "http://\(current.ip):\(port)/\(server.token)/"
        hostURL = "http://\(host):\(port)/\(server.token)/"
        networkKind = current.kind
        phase = .serving
    }

    private func serverWaiting(permissionDenied: Bool, generation: Int) {
        guard generation == self.generation else { return }
        if permissionDenied {
            ipURL = ""
            hostURL = ""
            phase = .permissionDenied
        }
    }

    private func serverDown(_ reason: String, generation: Int) {
        guard generation == self.generation else { return }
        stopServer()
        phase = .failed("The download page stopped working (\(reason)). Start it again, or use Share instead.")
    }

    private func partFetched(_ name: String, generation: Int) {
        guard generation == self.generation else { return }
        fetched.insert(name)
    }
}
