import Foundation
import Network

/// Parsed request line and headers (header names lower-cased).
struct HTTPRequest: Equatable {
    var method: String
    var path: String
    var headers: [String: String]

    static func parse(head: String) -> HTTPRequest? {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let path = String(parts[1].split(separator: "?", omittingEmptySubsequences: false).first ?? "")
        return HTTPRequest(method: String(parts[0]), path: path, headers: headers)
    }
}

enum DeliveryRoute: Equatable {
    case forbidden
    case index
    case file(String)
    case notFound

    /// `/<token>/` is the part list, `/<token>/files/<name>` a download. Anything without the token is
    /// forbidden, and only names in `parts` can be served (no path traversal, no other files).
    static func resolve(path: String, token: String, parts: Set<String>) -> DeliveryRoute {
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard components.first == token else { return .forbidden }
        if components.count == 1 { return .index }
        if components.count == 3, components[1] == "files" {
            let name = components[2].removingPercentEncoding ?? components[2]
            return parts.contains(name) ? .file(name) : .notFound
        }
        return .notFound
    }
}

/// Where a request comes from, for the local-network-only rule. Pure functions so they can be tested.
enum PeerAddress {
    /// `bytes` is a raw IPv4 (4 bytes) or IPv6 (16 bytes) address. Local means loopback, link-local or a
    /// private range; IPv4-mapped IPv6 is judged as the IPv4 address it wraps. Anything else, including
    /// shared (100.64/10), global and malformed addresses, is not local.
    static func isLocal(_ bytes: [UInt8]) -> Bool {
        switch bytes.count {
        case 4:
            switch (bytes[0], bytes[1]) {
            case (127, _), (10, _), (192, 168), (169, 254): return true
            case (172, 16...31): return true
            default: return false
            }
        case 16:
            if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
                return isLocal(Array(bytes[12...]))
            }
            if bytes[0..<15].allSatisfy({ $0 == 0 }), bytes[15] == 1 { return true }  // ::1
            if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 { return true }  // fe80::/10
            if bytes[0] & 0xfe == 0xfc { return true }  // fc00::/7
            return false
        default:
            return false
        }
    }

    static func bytes(of host: NWEndpoint.Host) -> [UInt8]? {
        switch host {
        case .ipv4(let address): return Array(address.rawValue)
        case .ipv6(let address): return Array(address.rawValue)
        default: return nil
        }
    }

    /// A stable key for the remote host of a connection, nil when it is not an IP address.
    static func key(of endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint, let bytes = bytes(of: host) else { return nil }
        return bytes.map(String.init).joined(separator: ".")
    }

    static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint, let bytes = bytes(of: host) else { return false }
        return isLocal(bytes)
    }
}

/// Abuse limits of the download server (design D5). The defaults are for real use; tests shrink them.
public struct ServerLimits: Sendable, Equatable {
    /// Open connections; more are closed immediately.
    public var maxConnections = 16
    /// Seconds a new connection has to deliver a complete request head.
    public var requestTimeout: TimeInterval = 10
    /// Seconds one outgoing response or file chunk may stay unaccepted by the client.
    public var sendStallTimeout: TimeInterval = 30
    /// Forbidden responses to one host within `throttleWindow` that lock it out.
    public var throttleFailures = 10
    public var throttleWindow: TimeInterval = 60
    /// How long a locked host gets 429, and the value of `Retry-After`.
    public var throttleLock: TimeInterval = 60
    /// Hosts remembered; the least recently seen is dropped beyond this.
    public var throttleTableSize = 256

    public init() {}
}

public struct DeliveryServerEvents: Sendable {
    /// Called every time the listener is (re)bound; the port can change after a restart.
    public var ready: @Sendable (UInt16) -> Void
    /// The listener is waiting, typically for the Local Network permission or for a network.
    public var waiting: @Sendable (NWError) -> Void
    /// The server is no longer serving and will not recover on its own.
    public var down: @Sendable (String) -> Void
    /// A part was sent completely (or its last range was).
    public var fetched: @Sendable (String) -> Void

    public init(
        ready: @escaping @Sendable (UInt16) -> Void = { _ in },
        waiting: @escaping @Sendable (NWError) -> Void = { _ in },
        down: @escaping @Sendable (String) -> Void = { _ in },
        fetched: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.ready = ready
        self.waiting = waiting
        self.down = down
        self.fetched = fetched
    }
}

/// HTTP/1.1 file server for finished zip parts (design D2). Serves only the listed parts of one export,
/// only under a random token, with `Range` support so downloads can resume. Every connection is closed
/// after one response. All mutable state lives on `queue`.
public final class DeliveryServer: @unchecked Sendable {
    public let token: String

    private let directory: URL
    private let partNames: [String]
    private let interfaceType: NWInterface.InterfaceType?
    private let preferredPort: NWEndpoint.Port?
    private let bonjourName: String?
    private let limits: ServerLimits
    private let events: DeliveryServerEvents
    private let queue = DispatchQueue(label: "DeliveryServer")
    private let maxRestarts = 5
    private let chunkSize = 512 * 1024

    private struct ThrottleEntry {
        var failures: [Date] = []
        var lockedUntil: Date?
        var lastSeen = Date()
    }

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var timers: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var throttle: [String: ThrottleEntry] = [:]
    private var fetched: Set<String> = []
    private var stopped = true
    private var restarts = 0
    private var usingPreferredPort = false

    /// - Parameters:
    ///   - interfaceType: restricts the listener to this interface type (`.wifi`); nil for no restriction
    ///     (Personal Hotspot, tests).
    ///   - preferredPort: tried first so the address is the same every time; if it is taken, the server
    ///     falls back to a system-chosen port. nil always uses a system-chosen port (tests).
    ///   - bonjourName: advertises `_http._tcp` under this name when set. Never put the token in it.
    public init(
        directory: URL,
        partNames: [String],
        token: String = DeliveryServer.makeToken(),
        interfaceType: NWInterface.InterfaceType? = .wifi,
        preferredPort: UInt16? = nil,
        bonjourName: String? = nil,
        limits: ServerLimits = ServerLimits(),
        events: DeliveryServerEvents = DeliveryServerEvents()
    ) {
        self.directory = directory
        self.partNames = partNames
        self.token = token
        self.interfaceType = interfaceType
        self.preferredPort = preferredPort.flatMap { NWEndpoint.Port(rawValue: $0) }
        self.bonjourName = bonjourName
        self.limits = limits
        self.events = events
    }

    /// Characters that are easy to read and type: lower-case letters and digits without 0, o, 1, l, i.
    static let tokenAlphabet = Array("23456789abcdefghjkmnpqrstuvwxyz")
    static let tokenLength = 16

    /// 16 random characters from a 31-character alphabet (about 80 bits). The link is normally scanned or
    /// pasted, not typed, and wrong guesses are also throttled per host.
    public static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<tokenLength).map { _ in tokenAlphabet.randomElement(using: &generator)! })
    }

    public func start() {
        queue.async {
            self.stopped = false
            self.restarts = 0
            self.usingPreferredPort = self.preferredPort != nil
            self.startListener()
        }
    }

    /// Stops listening and drops every open connection; the URL no longer responds.
    public func stop() {
        queue.async {
            self.stopped = true
            self.listener?.cancel()
            self.listener = nil
            for connection in self.connections.values { connection.cancel() }
            self.connections.removeAll()
            for timer in self.timers.values { timer.cancel() }
            self.timers.removeAll()
            self.throttle.removeAll()
        }
    }

    // MARK: Listener

    private func startListener() {
        let parameters = NWParameters.tcp
        if let interfaceType { parameters.requiredInterfaceType = interfaceType }
        parameters.prohibitedInterfaceTypes = [.cellular]
        let listener: NWListener
        do {
            if usingPreferredPort, let preferredPort {
                listener = try NWListener(using: parameters, on: preferredPort)
            } else {
                listener = try NWListener(using: parameters)
            }
        } catch {
            events.down("could not start the server: \(error)")
            return
        }
        if let bonjourName { listener.service = NWListener.Service(name: bonjourName, type: "_http._tcp") }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener else { return }
            switch state {
            case .ready:
                if let port = listener.port?.rawValue { self.events.ready(port) }
            case .waiting(let error):
                if self.usingPreferredPort, case .posix(.EADDRINUSE) = error {
                    self.fallBackFromPreferredPort(listener)
                } else {
                    self.events.waiting(error)
                }
            case .failed(let error):
                listener.cancel()
                self.listener = nil
                guard !self.stopped else { return }
                if self.usingPreferredPort {
                    self.usingPreferredPort = false
                    self.startListener()
                    return
                }
                guard self.restarts < self.maxRestarts else {
                    self.events.down("the server failed \(self.restarts + 1) times, last error: \(error)")
                    return
                }
                self.restarts += 1
                self.startListener()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        self.listener = listener
        listener.start(queue: queue)
    }

    /// The preferred port is taken: rebind on a system-chosen port.
    private func fallBackFromPreferredPort(_ listener: NWListener) {
        listener.cancel()
        self.listener = nil
        usingPreferredPort = false
        guard !stopped else { return }
        startListener()
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        // Refuse before reading anything: stopped, too many open connections, or a peer that is not on a
        // local network (VPN or public address in hotspot mode).
        guard !stopped, connections.count < limits.maxConnections, PeerAddress.isLocal(connection.endpoint) else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed: connection.cancel()
            case .cancelled:
                self?.connections[id] = nil
                self?.timers.removeValue(forKey: id)?.cancel()
            default: break
            }
        }
        connection.start(queue: queue)
        armTimer(connection, after: limits.requestTimeout)
        receiveRequest(connection, buffer: Data())
    }

    /// One deadline per connection: closes it if nothing replaces or disarms it in time. The request
    /// deadline is replaced by a send deadline when a response starts, and that one is re-armed per chunk.
    private func armTimer(_ connection: NWConnection, after seconds: TimeInterval) {
        let id = ObjectIdentifier(connection)
        timers[id]?.cancel()
        let item = DispatchWorkItem { [weak self, weak connection] in
            self?.timers[id] = nil
            connection?.cancel()
        }
        timers[id] = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    // MARK: Throttling wrong tokens

    private func isThrottled(_ host: String) -> Bool {
        guard var entry = throttle[host], let until = entry.lockedUntil else { return false }
        if until > Date() {
            entry.lastSeen = Date()
            throttle[host] = entry
            return true
        }
        throttle[host] = nil
        return false
    }

    private func noteForbidden(from host: String) {
        let now = Date()
        var entry = throttle[host] ?? ThrottleEntry()
        entry.failures = entry.failures.filter { now.timeIntervalSince($0) < limits.throttleWindow } + [now]
        entry.lastSeen = now
        if entry.failures.count >= limits.throttleFailures {
            entry.lockedUntil = now.addingTimeInterval(limits.throttleLock)
            entry.failures = []
        }
        throttle[host] = entry
        while throttle.count > limits.throttleTableSize,
              let oldest = throttle.filter({ $0.key != host }).min(by: { $0.value.lastSeen < $1.value.lastSeen })?.key {
            throttle[oldest] = nil
        }
    }

    private func receiveRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                self.handle(head: head, on: connection)
            } else if error != nil || isComplete || buffer.count > 64 * 1024 {
                connection.cancel()
            } else {
                self.receiveRequest(connection, buffer: buffer)
            }
        }
    }

    private func handle(head: String, on connection: NWConnection) {
        guard !stopped else { return connection.cancel() }
        let host = PeerAddress.key(of: connection.endpoint)
        if let host, isThrottled(host) {
            return respond(connection, status: "429 Too Many Requests", body: "Too many requests",
                           extraHeaders: ["Retry-After: \(Int(limits.throttleLock.rounded(.up)))"])
        }
        guard let request = HTTPRequest.parse(head: head), request.method == "GET" || request.method == "HEAD" else {
            return respond(connection, status: "405 Method Not Allowed", body: "Method not allowed")
        }
        switch DeliveryRoute.resolve(path: request.path, token: token, parts: Set(partNames)) {
        case .forbidden:
            if let host { noteForbidden(from: host) }
            respond(connection, status: "403 Forbidden", body: "Forbidden")
        case .notFound:
            respond(connection, status: "404 Not Found", body: "Not found")
        case .index:
            respond(connection, status: "200 OK", body: indexHTML(), contentType: "text/html; charset=utf-8",
                    extraHeaders: ["Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'"],
                    headOnly: request.method == "HEAD")
        case .file(let name):
            serveFile(named: name, rangeHeader: request.headers["range"], headOnly: request.method == "HEAD", on: connection)
        }
    }

    // MARK: Responses

    private func fileSize(of name: String) -> Int64? {
        let url = directory.appendingPathComponent(name)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return (attributes[.size] as? NSNumber)?.int64Value
    }

    private func indexHTML() -> String {
        var rows = ""
        for name in partNames {
            guard let size = fileSize(of: name) else { continue }
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
            let state = fetched.contains(name) ? " <strong>Downloaded</strong>" : ""
            rows += "<li><a href=\"/\(token)/files/\(encoded)\">\(Self.escape(name))</a> "
                + "(\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))\(state)</li>\n"
        }
        if rows.isEmpty { rows = "<li>No files.</li>" }
        return """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta name="viewport" content="width=device-width, initial-scale=1">\
        <meta http-equiv="refresh" content="5"><title>EmailZip</title>\
        <style>body{font-family:system-ui,sans-serif;max-width:40em;margin:2em auto;padding:0 1em}li{margin:.6em 0}</style>\
        </head><body><h1>EmailZip files</h1>\
        <p>Click each file to download it. Keep EmailZip open on the phone until all downloads finish.</p>\
        <ul>\(rows)</ul></body></html>
        """
    }

    /// Headers on every response: no caching of the token URL or the files, no sniffing, no referrer leak.
    private static let securityHeaders = [
        "Cache-Control: no-store",
        "X-Content-Type-Options: nosniff",
        "Referrer-Policy: no-referrer",
    ]

    /// Letters, digits, `.`, `_` and `-` only; everything else (quotes, line breaks, non-ASCII) becomes `_`.
    static func sanitizedFilename(_ name: String) -> String {
        String(name.unicodeScalars.map { scalar -> Character in
            let ascii = scalar.isASCII
            let allowed = ascii && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "." || scalar == "_" || scalar == "-")
            return allowed ? Character(scalar) : "_"
        })
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func respond(_ connection: NWConnection, status: String, body: String,
                         contentType: String = "text/plain; charset=utf-8", extraHeaders: [String] = [],
                         headOnly: Bool = false) {
        let bodyData = Data(body.utf8)
        let headers = ["Content-Type: \(contentType)", "Content-Length: \(bodyData.count)", "Connection: close"]
            + Self.securityHeaders + extraHeaders
        let head = "HTTP/1.1 \(status)\r\n" + headers.joined(separator: "\r\n") + "\r\n\r\n"
        armTimer(connection, after: limits.sendStallTimeout)
        connection.send(content: Data(head.utf8) + (headOnly ? Data() : bodyData),
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    private func serveFile(named name: String, rangeHeader: String?, headOnly: Bool, on connection: NWConnection) {
        guard let size = fileSize(of: name) else {
            return respond(connection, status: "404 Not Found", body: "Not found")
        }
        var start: Int64 = 0
        var end = size - 1
        var status = "200 OK"
        var headers = [
            "Content-Type: application/zip",
            "Accept-Ranges: bytes",
            "Content-Disposition: attachment; filename=\"\(Self.sanitizedFilename(name))\"",
            "Connection: close",
        ] + Self.securityHeaders
        switch HTTPByteRange.resolve(header: rangeHeader, size: size) {
        case .full:
            break
        case .unsatisfiable:
            return respond(connection, status: "416 Range Not Satisfiable", body: "",
                           extraHeaders: ["Content-Range: bytes */\(size)"])
        case .partial(let range):
            start = range.lowerBound
            end = range.upperBound
            status = "206 Partial Content"
            headers.append("Content-Range: bytes \(start)-\(end)/\(size)")
        }
        let length = size == 0 ? 0 : end - start + 1
        headers.append("Content-Length: \(length)")
        let head = "HTTP/1.1 \(status)\r\n" + headers.joined(separator: "\r\n") + "\r\n\r\n"

        let url = directory.appendingPathComponent(name)
        let reachesEnd = end >= size - 1
        let offset = UInt64(start)
        armTimer(connection, after: limits.sendStallTimeout)
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, !headOnly, length > 0 else { connection.cancel(); return }
            guard let handle = try? FileHandle(forReadingFrom: url) else { return connection.cancel() }
            do { try handle.seek(toOffset: offset) } catch { try? handle.close(); return connection.cancel() }
            self.stream(handle: handle, remaining: length, on: connection) { [weak self] in
                guard reachesEnd, let self else { return }
                self.fetched.insert(name)
                self.events.fetched(name)
            }
        })
    }

    private func stream(handle: FileHandle, remaining: Int64, on connection: NWConnection, completed: @escaping @Sendable () -> Void) {
        guard remaining > 0 else {
            try? handle.close()
            armTimer(connection, after: limits.sendStallTimeout)
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in
                                completed()
                                connection.cancel()
                            })
            return
        }
        guard let chunk = try? handle.read(upToCount: Int(min(Int64(chunkSize), remaining))), !chunk.isEmpty else {
            try? handle.close()
            return connection.cancel()
        }
        armTimer(connection, after: limits.sendStallTimeout)
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil { try? handle.close(); return connection.cancel() }
            self?.stream(handle: handle, remaining: remaining - Int64(chunk.count), on: connection, completed: completed)
        })
    }
}
