import CoreImage.CIFilterBuiltins
import MessageUI
import SwiftUI
import UIKit

enum QRCode {
    /// A crisp QR image for `text`, or nil if it cannot be encoded.
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// Mail compose sheet with one zip part attached (7.6). Only used for parts within `MailPolicy`.
struct MailComposer: UIViewControllerRepresentable {
    let part: URL
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.setSubject(part.lastPathComponent)
        if let data = try? Data(contentsOf: part, options: .mappedIfSafe) {
            controller.addAttachmentData(data, mimeType: "application/zip", fileName: part.lastPathComponent)
        }
        controller.mailComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            onFinish()
        }
    }
}
