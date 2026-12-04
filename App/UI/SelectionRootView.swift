import ExportCore
import SwiftUI

/// Handles every authorization state (3.1) and shows the album list once access is granted.
struct SelectionRootView: View {
    @State private var model = SelectionModel()
    @State private var session = ExportSession()
    @State private var showHelp = false
    @AppStorage("hasSeenOnboarding") private var hasSeenOnboarding = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if hasSeenOnboarding {
            flow
        } else {
            OnboardingView(buttonTitle: "Get Started") { hasSeenOnboarding = true }
        }
    }

    /// Main flow (8.1): Select (albums, grid) -> Options -> Export progress (full-screen cover) -> Send to PC.
    private var flow: some View {
        NavigationStack {
            Group {
                if model.access.canBrowse {
                    AlbumListView(model: model)
                } else {
                    AuthorizationView(access: model.access) { await model.requestAccess() }
                }
            }
            .navigationTitle("Select")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showHelp = true } label: { Label("How It Works", systemImage: "questionmark.circle") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        ExportsView(session: session)
                    } label: {
                        Label("Exports", systemImage: "tray.full")
                    }
                }
            }
            .sheet(isPresented: $showHelp) {
                OnboardingView(buttonTitle: "Done") { showHelp = false }
            }
        }
        .environment(session)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshAccess() }
            session.scenePhaseChanged(phase)
        }
        .fullScreenCover(isPresented: Binding(get: { session.isPresenting }, set: { _ in })) {
            ExportProgressView(session: session)
        }
        .alert("Resume unfinished export?", isPresented: Binding(
            get: { session.resumable != nil && !session.isBusy },
            set: { _ in }
        )) {
            Button("Resume") { session.resumeUnfinished() }
            Button("Discard", role: .destructive) { session.discardUnfinished() }
        } message: {
            if let job = session.resumable {
                let done = job.assets.filter { $0.state == .done }.count
                Text("\(done.formatted()) of \(job.assets.count.formatted()) items are already packaged and will not be exported again.")
            }
        }
    }
}

struct AuthorizationView: View {
    let access: LibraryAccess
    let requestAccess: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Photo access needed", systemImage: "photo.on.rectangle.angled")
        } description: {
            Text(message)
        } actions: {
            switch access {
            case .notDetermined:
                Button("Allow Access") { Task { await requestAccess() } }
                    .buttonStyle(.borderedProminent)
            case .denied:
                Button("Open Settings", action: openSettings)
                    .buttonStyle(.borderedProminent)
            case .restricted, .full, .limited:
                EmptyView()
            }
        }
    }

    private var message: String {
        switch access {
        case .notDetermined, .full, .limited:
            "EmailZip reads your photos and videos only to export them to the destination you choose. It never uploads them anywhere. Originals stored in iCloud may be downloaded to this iPhone first."
        case .denied:
            "Photo access is turned off. EmailZip needs it to read the photos and videos you want to export. Turn it on in Settings."
        case .restricted:
            "Photo access is restricted on this device, for example by Screen Time or a device policy, so EmailZip cannot read your library."
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}
