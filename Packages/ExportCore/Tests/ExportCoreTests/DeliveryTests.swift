import Foundation
import Network
import Testing
@testable import ExportCore

// MARK: - Helpers

private func makeTempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("delivery-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private struct Response {
    var status: Int
    var headers: [String: String]
    var body: Data
}

private func request(_ url: URL, method: String = "GET", range: String? = nil) async throws -> Response {
    var request = URLRequest(url: url)
    request.httpMethod = method
    if let range { request.setValue(range, forHTTPHeaderField: "Range") }
    request.cachePolicy = .reloadIgnoringLocalCacheData
    let (data, response) = try await URLSession.shared.data(for: request)
    let http = response as! HTTPURLResponse
    var headers: [String: String] = [:]
    for (key, value) in http.allHeaderFields { headers["\(key)".lowercased()] = "\(value)" }
    return Response(status: http.statusCode, headers: headers, body: data)
}

/// A started loopback server serving `parts`, with its base URL.
private func startServer(
    directory: URL, parts: [String], limits: ServerLimits = ServerLimits()
) async throws -> (DeliveryServer, URL, Box<[String]>) {
    let port = Box<UInt16?>(nil)
    let fetched = Box<[String]>([])
    let server = DeliveryServer(
        directory: directory,
        partNames: parts,
        interfaceType: nil,
        limits: limits,
        events: DeliveryServerEvents(
            ready: { port.value = $0 },
            fetched: { name in fetched.value.append(name) }
        )
    )
    server.start()
    let deadline = Date().addingTimeInterval(5)
    while port.value == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    let bound = try #require(port.value)
    let base = URL(string: "http://127.0.0.1:\(bound)/\(server.token)/")!
    return (server, base, fetched)
}

/// Starts a loopback server with `preferredPort` and returns the port it ended up on.
private func boundPort(preferredPort: UInt16?) async throws -> (DeliveryServer, UInt16) {
    let port = Box<UInt16?>(nil)
    let server = DeliveryServer(
        directory: makeTempDir(),
        partNames: [],
        interfaceType: nil,
        preferredPort: preferredPort,
        events: DeliveryServerEvents(ready: { port.value = $0 })
    )
    server.start()
    let deadline = Date().addingTimeInterval(5)
    while port.value == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    return (server, try #require(port.value))
}

private func writeFile(_ name: String, in directory: URL, size: Int) throws -> Data {
    var data = Data(count: size)
    for index in 0..<size { data[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }
    try data.write(to: directory.appendingPathComponent(name))
    return data
}

// MARK: - Range parsing

@Suite struct HTTPByteRangeTests {
    @Test func noHeaderServesFullFile() {
        #expect(HTTPByteRange.resolve(header: nil, size: 100) == .full)
    }

    @Test func startAndEnd() {
        #expect(HTTPByteRange.resolve(header: "bytes=0-9", size: 100) == .partial(0...9))
    }

    @Test func openEndedResumesToTheEnd() {
        #expect(HTTPByteRange.resolve(header: "bytes=40-", size: 100) == .partial(40...99))
    }

    @Test func endIsClampedToSize() {
        #expect(HTTPByteRange.resolve(header: "bytes=90-500", size: 100) == .partial(90...99))
    }

    @Test func suffixRange() {
        #expect(HTTPByteRange.resolve(header: "bytes=-10", size: 100) == .partial(90...99))
        #expect(HTTPByteRange.resolve(header: "bytes=-500", size: 100) == .partial(0...99))
    }

    @Test func startPastEndIsUnsatisfiable() {
        #expect(HTTPByteRange.resolve(header: "bytes=100-", size: 100) == .unsatisfiable)
        #expect(HTTPByteRange.resolve(header: "bytes=0-", size: 0) == .unsatisfiable)
    }

    @Test func malformedAndMultiRangeAreIgnored() {
        #expect(HTTPByteRange.resolve(header: "bytes=abc", size: 100) == .full)
        #expect(HTTPByteRange.resolve(header: "bytes=5-2", size: 100) == .full)
        #expect(HTTPByteRange.resolve(header: "bytes=0-1,5-6", size: 100) == .full)
        #expect(HTTPByteRange.resolve(header: "items=0-1", size: 100) == .full)
    }

    @Test func rangesBeyondFourGigabytes() {
        let size: Int64 = 6 * 1024 * 1024 * 1024
        #expect(HTTPByteRange.resolve(header: "bytes=5000000000-", size: size) == .partial(5_000_000_000...(size - 1)))
    }
}

// MARK: - Routing and parsing

@Suite struct DeliveryRouteTests {
    private let parts: Set<String> = ["EmailZip-001.zip"]

    @Test func tokenIsRequired() {
        #expect(DeliveryRoute.resolve(path: "/", token: "abc", parts: parts) == .forbidden)
        #expect(DeliveryRoute.resolve(path: "/wrong/", token: "abc", parts: parts) == .forbidden)
        #expect(DeliveryRoute.resolve(path: "/wrong/files/EmailZip-001.zip", token: "abc", parts: parts) == .forbidden)
    }

    @Test func indexAndFile() {
        #expect(DeliveryRoute.resolve(path: "/abc/", token: "abc", parts: parts) == .index)
        #expect(DeliveryRoute.resolve(path: "/abc", token: "abc", parts: parts) == .index)
        #expect(DeliveryRoute.resolve(path: "/abc/files/EmailZip-001.zip", token: "abc", parts: parts) == .file("EmailZip-001.zip"))
    }

    @Test func onlyListedPartsAreServed() {
        #expect(DeliveryRoute.resolve(path: "/abc/files/manifest.json", token: "abc", parts: parts) == .notFound)
        #expect(DeliveryRoute.resolve(path: "/abc/files/..%2Fsecret", token: "abc", parts: parts) == .notFound)
        #expect(DeliveryRoute.resolve(path: "/abc/other", token: "abc", parts: parts) == .notFound)
    }

    @Test func requestParsing() throws {
        let request = try #require(HTTPRequest.parse(head: "GET /t/files/a.zip?x=1 HTTP/1.1\r\nHost: h\r\nRange: bytes=5-\r\n"))
        #expect(request.method == "GET")
        #expect(request.path == "/t/files/a.zip")
        #expect(request.headers["range"] == "bytes=5-")
        #expect(HTTPRequest.parse(head: "") == nil)
    }

    @Test func tokensAreLongReadableAndUnique() {
        let first = DeliveryServer.makeToken()
        #expect(first.count == 16)
        #expect(first.allSatisfy { DeliveryServer.tokenAlphabet.contains($0) })
        #expect(first != DeliveryServer.makeToken())
        // 31 symbols over 16 positions is about 79 bits.
        #expect(DeliveryServer.tokenAlphabet.count == 31)
        #expect(Double(DeliveryServer.tokenLength) * log2(Double(DeliveryServer.tokenAlphabet.count)) >= 78)
    }
}

// MARK: - Local peers only

@Suite struct PeerAddressTests {
    @Test(arguments: [
        [127, 0, 0, 1], [10, 0, 0, 5], [10, 255, 255, 255], [192, 168, 1, 50], [172, 16, 0, 1],
        [172, 20, 10, 2], [172, 31, 255, 254], [169, 254, 3, 4],
    ])
    func privateIPv4IsLocal(address: [Int]) {
        #expect(PeerAddress.isLocal(address.map { UInt8($0) }))
    }

    @Test(arguments: [
        [203, 0, 113, 7], [8, 8, 8, 8], [172, 15, 255, 255], [172, 32, 0, 1], [192, 169, 1, 1],
        [100, 64, 0, 1], [100, 127, 255, 254], [11, 0, 0, 1], [0, 0, 0, 0], [169, 255, 0, 1],
    ])
    func publicOrSharedIPv4IsNotLocal(address: [Int]) {
        #expect(!PeerAddress.isLocal(address.map { UInt8($0) }))
    }

    private func v6(_ prefix: [UInt8], tail: [UInt8] = []) -> [UInt8] {
        prefix + [UInt8](repeating: 0, count: 16 - prefix.count - tail.count) + tail
    }

    @Test func ipv6Ranges() {
        #expect(PeerAddress.isLocal(v6([], tail: [1])))  // ::1
        #expect(PeerAddress.isLocal(v6([0xfe, 0x80], tail: [0, 1])))  // fe80::1
        #expect(PeerAddress.isLocal(v6([0xfe, 0xbf, 0xff])))  // top of fe80::/10
        #expect(!PeerAddress.isLocal(v6([0xfe, 0xc0])))  // fec0:: is outside fe80::/10
        #expect(PeerAddress.isLocal(v6([0xfc, 0x00])))  // fc00::/7
        #expect(PeerAddress.isLocal(v6([0xfd, 0x12, 0x34])))
        #expect(!PeerAddress.isLocal(v6([0xfe, 0x00])))  // fe00::
        #expect(!PeerAddress.isLocal(v6([0x20, 0x01, 0x0d, 0xb8], tail: [1])))  // 2001:db8::1
        #expect(!PeerAddress.isLocal(v6([], tail: [])))  // ::
    }

    @Test func ipv4MappedIPv6IsJudgedAsIPv4() {
        func mapped(_ v4: [UInt8]) -> [UInt8] { [UInt8](repeating: 0, count: 10) + [0xff, 0xff] + v4 }
        #expect(PeerAddress.isLocal(mapped([192, 168, 1, 50])))
        #expect(PeerAddress.isLocal(mapped([127, 0, 0, 1])))
        #expect(!PeerAddress.isLocal(mapped([203, 0, 113, 7])))
        #expect(!PeerAddress.isLocal(mapped([100, 64, 0, 1])))
    }

    @Test func malformedLengthsAreNotLocal() {
        #expect(!PeerAddress.isLocal([]))
        #expect(!PeerAddress.isLocal([127, 0, 0]))
        #expect(!PeerAddress.isLocal([UInt8](repeating: 0, count: 5)))
    }

    @Test func nonIPEndpointsAreNotLocal() {
        #expect(!PeerAddress.isLocal(NWEndpoint.hostPort(host: "example.com", port: 80)))
        #expect(PeerAddress.isLocal(NWEndpoint.hostPort(host: "192.168.1.5", port: 80)))
        #expect(!PeerAddress.isLocal(NWEndpoint.hostPort(host: "203.0.113.7", port: 80)))
    }
}

@Suite struct ResponseHardeningUnitTests {
    @Test func filenameKeepsOnlySafeCharacters() {
        #expect(DeliveryServer.sanitizedFilename("EmailZip-001.zip") == "EmailZip-001.zip")
        #expect(DeliveryServer.sanitizedFilename("a\"b\r\nX: y é.zip") == "a_b__X__y__.zip")
        #expect(DeliveryServer.sanitizedFilename("../../etc/passwd") == ".._.._etc_passwd")
        #expect(DeliveryServer.sanitizedFilename("日本.zip") == "__.zip")
        #expect(DeliveryServer.sanitizedFilename("") == "")
    }
}

// MARK: - Server over loopback

@Suite struct DeliveryServerTests {
    @Test func listsPartsAndServesFullFile() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try writeFile("EmailZip-001.zip", in: dir, size: 1_300_000)
        let (server, base, fetched) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"])
        defer { server.stop() }

        let index = try await request(base)
        #expect(index.status == 200)
        let html = String(decoding: index.body, as: UTF8.self)
        #expect(html.contains("EmailZip-001.zip"))
        #expect(!html.contains("Downloaded"))

        let file = try await request(base.appendingPathComponent("files/EmailZip-001.zip"))
        #expect(file.status == 200)
        #expect(file.headers["accept-ranges"] == "bytes")
        #expect(file.body == data)

        let deadline = Date().addingTimeInterval(5)
        while fetched.value.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fetched.value == ["EmailZip-001.zip"])
        let after = try await request(base)
        #expect(String(decoding: after.body, as: UTF8.self).contains("Downloaded"))
    }

    @Test func rangeRequestReturns206WithRemainingBytes() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try writeFile("EmailZip-001.zip", in: dir, size: 1000)
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"])
        defer { server.stop() }
        let url = base.appendingPathComponent("files/EmailZip-001.zip")

        let rest = try await request(url, range: "bytes=400-")
        #expect(rest.status == 206)
        #expect(rest.headers["content-range"] == "bytes 400-999/1000")
        #expect(rest.body == data.suffix(from: 400))

        let middle = try await request(url, range: "bytes=10-19")
        #expect(middle.status == 206)
        #expect(middle.body == data[10...19])

        let beyond = try await request(url, range: "bytes=1000-")
        #expect(beyond.status == 416)
        #expect(beyond.headers["content-range"] == "bytes */1000")
    }

    @Test func headReturnsLengthWithoutBody() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try writeFile("EmailZip-001.zip", in: dir, size: 5000)
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"])
        defer { server.stop() }

        let head = try await request(base.appendingPathComponent("files/EmailZip-001.zip"), method: "HEAD")
        #expect(head.status == 200)
        #expect(head.headers["content-length"] == "5000")
        #expect(head.body.isEmpty)
    }

    @Test func missingOrWrongTokenIs403AndServesNothing() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try writeFile("EmailZip-001.zip", in: dir, size: 100)
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"])
        defer { server.stop() }
        let root = URL(string: "http://\(base.host!):\(base.port!)/")!

        let none = try await request(root)
        #expect(none.status == 403)
        let wrong = try await request(root.appendingPathComponent("nottoken/files/EmailZip-001.zip"))
        #expect(wrong.status == 403)
        #expect(wrong.body == Data("Forbidden".utf8))
    }

    @Test func unlistedFilesAreNotServed() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try writeFile("EmailZip-001.zip", in: dir, size: 100)
        _ = try writeFile("manifest.json", in: dir, size: 100)
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"])
        defer { server.stop() }

        let response = try await request(base.appendingPathComponent("files/manifest.json"))
        #expect(response.status == 404)
    }

    @Test func stopMakesTheURLStopResponding() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try writeFile("EmailZip-001.zip", in: dir, size: 100)
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"])

        #expect(try await request(base).status == 200)
        server.stop()
        try await Task.sleep(for: .milliseconds(300))
        await #expect(throws: (any Error).self) { _ = try await request(base) }
    }
}

// MARK: - Hardening over loopback

private let requiredHeaders = [
    "cache-control": "no-store",
    "x-content-type-options": "nosniff",
    "referrer-policy": "no-referrer",
]

/// A raw TCP client for tests that need a connection without a request.
private func rawConnect(to base: URL) async throws -> NWConnection {
    let basePort = try #require(base.port)
    let port = try #require(NWEndpoint.Port(rawValue: UInt16(basePort)))
    let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
    connection.start(queue: DispatchQueue(label: "raw-client"))
    let deadline = Date().addingTimeInterval(5)
    while connection.state != .ready, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(connection.state == .ready)
    return connection
}

/// True when the server closes the connection within `seconds`.
private func closedByServer(_ connection: NWConnection, within seconds: TimeInterval) async throws -> Bool {
    let closed = Box<Bool>(false)
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in
        if isComplete || error != nil { closed.value = true }
    }
    let deadline = Date().addingTimeInterval(seconds)
    while !closed.value, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    return closed.value
}

@Suite struct DeliveryHardeningTests {
    @Test func securityHeadersOnEveryResponse() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try writeFile("EmailZip-001.zip", in: dir, size: 1000)
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"])
        defer { server.stop() }
        let root = URL(string: "http://\(base.host!):\(base.port!)/")!
        let file = base.appendingPathComponent("files/EmailZip-001.zip")

        let responses = [
            (200, try await request(base)),
            (200, try await request(file)),
            (206, try await request(file, range: "bytes=10-19")),
            (403, try await request(root)),
            (404, try await request(base.appendingPathComponent("files/nope.zip"))),
            (416, try await request(file, range: "bytes=1000-")),
        ]
        for (status, response) in responses {
            #expect(response.status == status)
            for (name, value) in requiredHeaders { #expect(response.headers[name] == value, "\(status) \(name)") }
        }
        #expect(responses[0].1.headers["content-security-policy"]?.contains("default-src 'none'") == true)
    }

    @Test func unsafeFileNameIsSanitizedInContentDisposition() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let name = "a\"b é.zip"
        _ = try writeFile(name, in: dir, size: 50)
        let (server, base, _) = try await startServer(directory: dir, parts: [name])
        defer { server.stop() }
        let encoded = try #require(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed))

        let response = try await request(URL(string: base.absoluteString + "files/" + encoded)!)
        #expect(response.status == 200)
        #expect(response.headers["content-disposition"] == "attachment; filename=\"a_b__.zip\"")
        #expect(response.headers["x-injected"] == nil)
    }

    @Test func wrongTokenGuessesAreThrottledThenRecover() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try writeFile("EmailZip-001.zip", in: dir, size: 100)
        var limits = ServerLimits()
        limits.throttleFailures = 3
        limits.throttleLock = 1
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"], limits: limits)
        defer { server.stop() }
        let root = URL(string: "http://\(base.host!):\(base.port!)/")!

        for _ in 0..<3 { #expect(try await request(root.appendingPathComponent("wrong/")).status == 403) }
        // Locked: even the right URL is refused, and nothing else is looked up.
        let locked = try await request(base)
        #expect(locked.status == 429)
        #expect(locked.headers["retry-after"] == "1")
        #expect(locked.headers["cache-control"] == "no-store")

        try await Task.sleep(for: .milliseconds(1_300))
        #expect(try await request(base).status == 200)
    }

    @Test func correctRequestsNeverTriggerTheThrottle() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try writeFile("EmailZip-001.zip", in: dir, size: 100)
        var limits = ServerLimits()
        limits.throttleFailures = 3
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"], limits: limits)
        defer { server.stop() }

        for _ in 0..<10 { #expect(try await request(base).status == 200) }
        // 404 for an unlisted file under the right token is not a guessing attempt either.
        for _ in 0..<5 { #expect(try await request(base.appendingPathComponent("files/x.zip")).status == 404) }
        #expect(try await request(base).status == 200)
    }

    @Test func connectionsBeyondTheCapAreClosedAndSilentOnesTimeOut() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try writeFile("EmailZip-001.zip", in: dir, size: 100)
        var limits = ServerLimits()
        limits.maxConnections = 2
        limits.requestTimeout = 1.5
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"], limits: limits)
        defer { server.stop() }

        let first = try await rawConnect(to: base)
        let second = try await rawConnect(to: base)
        try await Task.sleep(for: .milliseconds(200))
        let third = try await rawConnect(to: base)
        defer { [first, second, third].forEach { $0.cancel() } }

        // The third is refused straight away, long before any timeout.
        #expect(try await closedByServer(third, within: 1.0))
        // While the two idle ones hold the slots, a real request cannot get through.
        // Once their request timeout passes, the server answers again.
        #expect(try await closedByServer(first, within: 3.0))
        #expect(try await closedByServer(second, within: 3.0))
        #expect(try await request(base).status == 200)
    }

    @Test func silentClientIsClosedAfterTheRequestTimeout() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try writeFile("EmailZip-001.zip", in: dir, size: 100)
        var limits = ServerLimits()
        limits.requestTimeout = 0.5
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"], limits: limits)
        defer { server.stop() }

        let silent = try await rawConnect(to: base)
        defer { silent.cancel() }
        #expect(try await closedByServer(silent, within: 3.0))
    }

    @Test func slowDownloadIsNotCutOffWhileChunksKeepFlowing() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try writeFile("EmailZip-001.zip", in: dir, size: 3_000_000)
        var limits = ServerLimits()
        limits.requestTimeout = 0.5
        limits.sendStallTimeout = 0.5
        let (server, base, _) = try await startServer(directory: dir, parts: ["EmailZip-001.zip"], limits: limits)
        defer { server.stop() }

        // The 0.5 s request timeout must not apply once the response has started.
        let file = try await request(base.appendingPathComponent("files/EmailZip-001.zip"))
        #expect(file.status == 200)
        #expect(file.body == data)
    }
}

// MARK: - Network address choice, mail policy, storage

@Suite struct DeliverySupportTests {
    @Test func prefersWifiOverHotspot() {
        let address = LocalNetwork.pickAddress(from: [("lo0", "127.0.0.1"), ("bridge100", "172.20.10.1"), ("en0", "192.168.1.20")])
        #expect(address == LocalAddress(ip: "192.168.1.20", kind: .wifi))
    }

    @Test func fallsBackToHotspotBridge() {
        let address = LocalNetwork.pickAddress(from: [("lo0", "127.0.0.1"), ("bridge100", "172.20.10.1")])
        #expect(address == LocalAddress(ip: "172.20.10.1", kind: .hotspot))
    }

    @Test func noWifiMeansNoAddress() {
        #expect(LocalNetwork.pickAddress(from: [("lo0", "127.0.0.1"), ("pdp_ip0", "10.1.2.3")]) == nil)
        #expect(LocalNetwork.pickAddress(from: [("en0", "169.254.3.4")]) == nil)
        #expect(LocalNetwork.pickAddress(from: []) == nil)
    }

    @Test func bonjourHostNameGetsLocalSuffix() {
        #expect(LocalNetwork.bonjourHostName("iPhone") == "iPhone.local")
        #expect(LocalNetwork.bonjourHostName("iPhone.local") == "iPhone.local")
    }

    @Test func mailLimitIs20MB() {
        #expect(MailPolicy.canAttach(size: 20_000_000))
        #expect(!MailPolicy.canAttach(size: 20_000_001))
    }

    @Test func storedExportsReportPartsAndUsage() throws {
        let base = makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = ExportStorage(baseDirectory: base)
        let job = ExportJob(options: ExportOptions(), assets: [], partBaseName: "T")
        try storage.prepareJobDirectory(for: job.id)
        try storage.save(job)
        let dir = storage.jobDirectory(for: job.id)
        try Data(count: 1000).write(to: dir.appendingPathComponent("T-002.zip"))
        try Data(count: 3000).write(to: dir.appendingPathComponent("T-001.zip"))
        try Data(count: 500).write(to: storage.tempDirectory(for: job.id).appendingPathComponent("scratch"))

        let exports = storage.storedExports()
        #expect(exports.count == 1)
        let export = try #require(exports.first)
        #expect(export.parts.map(\.name) == ["T-001.zip", "T-002.zip"])
        #expect(export.partBytes == 4000)
        #expect(export.bytesOnDisk >= 4500)
        #expect(storage.totalBytesOnDisk() == export.bytesOnDisk)

        storage.removeJob(id: job.id)
        #expect(storage.storedExports().isEmpty)
        #expect(storage.totalBytesOnDisk() == 0)
    }
}

// MARK: - Retention

@Suite struct ExportRetentionTests {
    @Test func preparingAJobDirectoryAppliesBackupExclusionAndProtection() throws {
        let base = makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = ExportStorage(baseDirectory: base)
        let id = UUID()

        try storage.prepareJobDirectory(for: id)

        let directory = storage.jobDirectory(for: id)
        #expect(FileManager.default.fileExists(atPath: storage.tempDirectory(for: id).path))
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // macOS has no data protection classes, so the attribute may be absent on the test host; when the
        // system reports one it must be the class we set.
        let reported = try FileManager.default.attributesOfItem(atPath: directory.path)[.protectionKey] as? FileProtectionType
        if let reported { #expect(reported == .completeUntilFirstUserAuthentication) }
    }

    @Test func deletingAnExportRemovesItsFilesAndKeepingLeavesThem() throws {
        let base = makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = ExportStorage(baseDirectory: base)
        let job = ExportJob(options: ExportOptions(), assets: [], partBaseName: "T")
        try storage.prepareJobDirectory(for: job.id)
        try storage.save(job)
        try Data(count: 100).write(to: storage.jobDirectory(for: job.id).appendingPathComponent("T-001.zip"))

        // Keep: nothing is touched.
        #expect(storage.partFiles(for: job.id).count == 1)

        // Delete: the whole job directory is gone.
        storage.removeJob(id: job.id)
        #expect(storage.partFiles(for: job.id).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storage.jobDirectory(for: job.id).path))
    }
}

// MARK: - Preferred port

@Suite struct PreferredPortTests {
    @Test func usesThePreferredPortWhenFree() async throws {
        let (probe, free) = try await boundPort(preferredPort: nil)
        probe.stop()
        try await Task.sleep(for: .milliseconds(200))
        let (server, port) = try await boundPort(preferredPort: free)
        defer { server.stop() }
        #expect(port == free)
    }

    @Test func fallsBackWhenThePreferredPortIsTaken() async throws {
        let (first, taken) = try await boundPort(preferredPort: nil)
        defer { first.stop() }
        let (second, port) = try await boundPort(preferredPort: taken)
        defer { second.stop() }
        #expect(port != taken)
    }
}
