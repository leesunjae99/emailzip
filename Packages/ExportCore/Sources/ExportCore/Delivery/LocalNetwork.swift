import Foundation
import Network

public struct LocalAddress: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The phone is a client on a Wi-Fi network (`en0`).
        case wifi
        /// The phone shares Personal Hotspot and the PC joined it (`bridge*`).
        case hotspot
    }

    public let ip: String
    public let kind: Kind

    public init(ip: String, kind: Kind) {
        self.ip = ip
        self.kind = kind
    }
}

public enum LocalNetwork {
    /// Chooses the address to show the user: Wi-Fi first, then Personal Hotspot. Link-local
    /// (169.254.x.x, self-assigned) and unspecified addresses are not reachable by a PC and are ignored.
    public static func pickAddress(from candidates: [(interface: String, ip: String)]) -> LocalAddress? {
        let usable = candidates.filter { !$0.ip.hasPrefix("169.254.") && $0.ip != "0.0.0.0" && !$0.ip.isEmpty }
        if let wifi = usable.first(where: { $0.interface == "en0" }) {
            return LocalAddress(ip: wifi.ip, kind: .wifi)
        }
        if let hotspot = usable.first(where: { $0.interface.hasPrefix("bridge") }) {
            return LocalAddress(ip: hotspot.ip, kind: .hotspot)
        }
        return nil
    }

    /// The current Wi-Fi or hotspot IPv4 address, or nil when the phone is not on such a network.
    public static func currentAddress() -> LocalAddress? {
        pickAddress(from: ipv4Interfaces())
    }

    /// True when a listener is waiting because the user denied the Local Network permission
    /// (`kDNSServiceErr_PolicyDenied`, -65570). Other waiting errors are transient or network related.
    public static func isPermissionDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == -65570 }
        return false
    }

    /// `ProcessInfo.hostName` with a `.local` suffix (the mDNS name Bonjour makes resolvable).
    public static func bonjourHostName(_ hostName: String) -> String {
        hostName.hasSuffix(".local") ? hostName : hostName + ".local"
    }

    private static func ipv4Interfaces() -> [(interface: String, ip: String)] {
        var result: [(interface: String, ip: String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  (Int32(bitPattern: interface.ifa_flags) & IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            result.append((String(cString: interface.ifa_name), ip))
        }
        return result
    }
}
