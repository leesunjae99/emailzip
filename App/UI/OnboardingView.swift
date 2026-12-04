import SwiftUI

/// First-launch explanation of permissions, keeping the screen open, and the Wi-Fi transfer (8.2).
/// Also reachable later from the Select screen ("How It Works").
struct OnboardingView: View {
    let buttonTitle: String
    let onContinue: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("How EmailZip works")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Export photos and videos from this iPhone as zip files that open on a Windows PC, with nothing to install on the PC.")
                        .foregroundStyle(.secondary)
                }

                OnboardingPoint(
                    icon: "photo.on.rectangle.angled",
                    title: "Photo access",
                    text: "EmailZip asks to read your photos and videos. It reads only what you select, and it never uploads them anywhere: they go only to a computer or app you choose. You can allow access to selected photos only."
                )
                OnboardingPoint(
                    icon: "iphone",
                    title: "Keep the screen open",
                    text: "Photos stored only in iCloud are downloaded first, which can take a while. Keep EmailZip open and the iPhone unlocked while it exports. If you leave the app, the export may pause and it continues when you come back."
                )
                OnboardingPoint(
                    icon: "wifi",
                    title: "Wi-Fi transfer to a PC",
                    text: "Put the iPhone and the PC on the same Wi-Fi. EmailZip shows a temporary web address; open it on the PC and download the zip files. iOS asks to allow Local Network access the first time. It is used only for this page, and nothing is sent over the internet. Keep the screen open and the phone unlocked while downloading."
                )
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: onContinue) {
                Text(buttonTitle).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding()
            .background(.bar)
        }
    }
}

private struct OnboardingPoint: View {
    let icon: String
    let title: String
    let text: String
    @ScaledMetric private var iconWidth = 36.0

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.body)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview { OnboardingView(buttonTitle: "Get Started") {} }
