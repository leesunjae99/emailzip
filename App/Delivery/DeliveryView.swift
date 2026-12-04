import ExportCore
import MessageUI
import SwiftUI

/// Send to PC: the Wi-Fi download page with QR code and diagnostics (7.1 to 7.4), plus share sheet,
/// Save to Files, AirDrop and Mail for each zip part (7.5, 7.6).
struct DeliveryView: View {
    @State private var model: DeliveryModel
    @State private var mailPart: ExportPartFile?
    @State private var message: String?
    @State private var linkCopied = false
    @State private var offerDelete = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    init(storage: ExportStorage, exportID: UUID) {
        _model = State(initialValue: DeliveryModel(storage: storage, exportID: exportID))
    }

    var body: some View {
        List {
            Section("Send to a PC over Wi-Fi") { wifiContent }
            Section {
                if model.parts.isEmpty {
                    Text("There are no zip files for this export.").foregroundStyle(.secondary)
                }
                ForEach(model.parts) { part in partRow(part) }
            } header: {
                Text("Zip files")
            } footer: {
                Text("Share opens the iOS share sheet: Save to Files, AirDrop, and other apps. Email only works for files up to 20 MB.")
            }
        }
        .navigationTitle("Send to PC")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.reloadParts() }
        .onDisappear { model.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                model.stop(reason: "Sharing stopped because EmailZip left the screen. Start it again when you are ready.")
            }
        }
        .onChange(of: model.shouldOfferDelete) { _, offer in
            if offer { offerDelete = true }
        }
        .confirmationDialog("Delete this export from your iPhone?", isPresented: $offerDelete, titleVisibility: .visible) {
            Button("Delete Export", role: .destructive) {
                model.deleteExport()
                dismiss()
            }
            Button("Keep", role: .cancel) { model.keepExport() }
        } message: {
            Text("All files were sent to your PC. Check that they opened there first: once deleted, they cannot be sent again.")
        }
        .sheet(item: $mailPart) { part in
            MailComposer(part: part.url) { mailPart = nil }
        }
        .alert("Email", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: Wi-Fi section

    @ViewBuilder
    private var wifiContent: some View {
        switch model.phase {
        case .idle:
            Text("EmailZip shows a temporary web page on your Wi-Fi. Open it on your PC and download the files in a browser. Nothing to install on the PC.")
            Text("The first time, iOS asks to let EmailZip find devices on your local network. Allow it: it is used only to serve this page to your computer, and nothing is sent over the internet.")
                .font(.footnote).foregroundStyle(.secondary)
            Label("Keep this screen open and the phone unlocked while downloading.", systemImage: "iphone")
                .font(.footnote).foregroundStyle(.orange)
            unencryptedWarning
            Button("Start Wi-Fi Transfer") { model.start() }.buttonStyle(.borderedProminent)

        case .noNetwork:
            Label("Not connected to Wi-Fi", systemImage: "wifi.slash").font(.headline)
            Text("Connect the iPhone to the same Wi-Fi network as your PC, then check again. You can also use Share below to save the files to Files or send them another way.")
            hotspotTip
            Button("Check Again") { model.start() }.buttonStyle(.borderedProminent)

        case .starting:
            HStack(spacing: 12) {
                ProgressView()
                Text("Starting…")
            }

        case .serving:
            serving

        case .permissionDenied:
            Label("Local network access is off", systemImage: "network.slash").font(.headline)
            Text("Without it the PC cannot reach the download page. Turn on Local Network for EmailZip in Settings, or use Share below to save the files with Files or AirDrop instead.")
            Button("Open Settings", action: openSettings).buttonStyle(.borderedProminent)

        case .stopped(let reason):
            Text(reason)
            Button("Start Again") { model.start() }.buttonStyle(.borderedProminent)

        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Button("Try Again") { model.start() }.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private var serving: some View {
        Label("Keep this screen open and the phone unlocked while downloading.", systemImage: "iphone")
            .font(.footnote).foregroundStyle(.orange)
        unencryptedWarning
        Text("On your PC, scan this code or open the address in a browser on the same network. Use Copy Link or Share Link rather than typing it.")
            .font(.callout)
        if let image = QRCode.image(for: model.ipURL) {
            // Always black on white with a white margin, so it scans in dark mode too.
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(12)
                .background(Color.white)
                .frame(maxWidth: 244)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("QR code for the download address")
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("Address").font(.caption).foregroundStyle(.secondary)
            Text(model.ipURL).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
        }
        HStack(spacing: 24) {
            Button {
                UIPasteboard.general.string = model.ipURL
                linkCopied = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    linkCopied = false
                }
            } label: {
                Label(linkCopied ? "Copied" : "Copy Link", systemImage: linkCopied ? "checkmark" : "doc.on.doc")
            }
            ShareLink(item: model.ipURL) { Label("Share Link", systemImage: "square.and.arrow.up") }
        }
        .buttonStyle(.borderless)
        .font(.subheadline)
        Text("No camera on your PC? Share the link to yourself (Messages, Mail, AirDrop or Notes), then open it on the PC.")
            .font(.footnote).foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 4) {
            Text("Name address (may not work on every PC)").font(.caption).foregroundStyle(.secondary)
            Text(model.hostURL).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
        }
        if model.networkKind == .hotspot {
            Text("Using Personal Hotspot. Connect the PC to this iPhone's hotspot.")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            hotspotTip
        }
        Button("Stop Sharing", role: .destructive) { model.stop() }
    }

    /// The page is plain HTTP, so anyone on the same network could read it (design D7).
    private var unencryptedWarning: some View {
        Label {
            if model.networkKind == .hotspot {
                Text("The download page is not encrypted. Only devices you let join this hotspot can reach it.")
            } else {
                Text("The download page is not encrypted. Anyone on the same Wi-Fi could intercept the files. Use it only on a network you trust. On public or shared Wi-Fi, turn on Personal Hotspot or use Share instead.")
            }
        } icon: {
            Image(systemName: "lock.open.trianglebadge.exclamationmark")
        }
        .font(.footnote)
        .foregroundStyle(.red)
    }

    private var hotspotTip: some View {
        Text("If the PC cannot open the page, the network may block devices from reaching each other (common on guest, hotel and office Wi-Fi). Turn on Personal Hotspot on the iPhone and connect the PC to it.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    // MARK: Parts

    private func partRow(_ part: ExportPartFile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow {
                Text(part.name).lineLimit(1)
            } trailing: {
                Text(formatBytes(part.size)).font(.footnote).foregroundStyle(.secondary)
            }
            if model.fetched.contains(part.name) {
                Label("Downloaded on PC", systemImage: "checkmark.circle.fill")
                    .font(.footnote).foregroundStyle(.green)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) { shareButtons(part) }
                VStack(alignment: .leading, spacing: 12) { shareButtons(part) }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func shareButtons(_ part: ExportPartFile) -> some View {
        ShareLink(item: part.url) { Label("Share", systemImage: "square.and.arrow.up") }
        Button { email(part) } label: { Label("Email", systemImage: "envelope") }
    }

    private func email(_ part: ExportPartFile) {
        if !MailPolicy.canAttach(size: part.size) {
            message = "\(part.name) is \(formatBytes(part.size)), more than the 20 MB that email can reliably carry. Use Wi-Fi transfer or Share, then Save to Files."
        } else if !MFMailComposeViewController.canSendMail() {
            message = "Mail is not set up on this iPhone. Use Share to send the file another way."
        } else {
            mailPart = part
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}
