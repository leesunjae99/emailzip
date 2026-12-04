import Foundation
@preconcurrency import Photos

/// Photo library authorization collapsed into the states the UI has to handle.
public enum LibraryAccess: Equatable, Sendable {
    case notDetermined
    case full
    case limited
    case denied
    case restricted

    public init(_ status: PHAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .authorized: self = .full
        case .limited: self = .limited
        case .restricted: self = .restricted
        case .denied: self = .denied
        @unknown default: self = .denied
        }
    }

    /// True when assets can be listed (all of them, or the user-permitted subset).
    public var canBrowse: Bool { self == .full || self == .limited }
}
