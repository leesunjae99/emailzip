import Foundation

/// Conservative attachment limit for sharing a part through Mail (spec: Email delivery limits).
public enum MailPolicy {
    public static let maxAttachmentBytes: UInt64 = 20_000_000

    public static func canAttach(size: UInt64) -> Bool {
        size <= maxAttachmentBytes
    }
}
