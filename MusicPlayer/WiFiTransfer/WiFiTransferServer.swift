#if os(iOS)
import Foundation
import Network

/// A small HTTP/1.1 server for Wi-Fi Transfer: serves the upload page and receives files.
///
/// - Listens on Wi-Fi or Personal Hotspot (never cellular), on a random port, and drops connections from outside the local network.
/// - Every API call carries the session's PIN (`X-Cassette-PIN`); five wrong PINs stop the server.
///   A custom header also means pages on other sites can't call the API (CORS preflight is never answered).
/// - Uploads are `POST /api/upload?name=<file name>` with the raw file as the body, streamed to disk.
///
/// All state lives on `queue`; the callbacks are called on the main queue.
final class WiFiTransferServer {
    enum Event {
        case activity
        case began(id: UUID, name: String, size: Int64)
        case progress(id: UUID, received: Int64)
        /// The file is saved at `url`: in the Inbox for songs, in the staging folder for ZIPs.
        case finished(id: UUID, url: URL)
        case failed(id: UUID, reason: String)
        case tooManyWrongPINs
    }

    static let maxWrongPINs = 5
    static let acceptedExtensions: Set<String> = AudioFile.extensions.union(["zip"])

    let pin: String
    var onReady: ((UInt16) -> Void)?
    var onStopped: ((String) -> Void)?
    var onEvent: ((Event) -> Void)?

    private let queue = DispatchQueue(label: "com.mujassir.Cassette.wifi-transfer")
    private let inbox: URL
    private let staging: URL
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var wrongPINs = 0
    private var received: [(name: String, size: Int64)] = []
    private var attempts = 0
    private var stopped = false

    init(inbox: URL, staging: URL) {
        self.inbox = inbox
        self.staging = staging
        pin = String(format: "%06d", Int.random(in: 0...999_999))
    }

    func start() {
        queue.async { self.listen() }
    }

    func stop() {
        queue.async {
            self.stopped = true
            self.listener?.cancel()
            self.listener = nil
            for connection in self.connections.values {
                connection.cancel()
            }
            self.connections.removeAll()
        }
    }

    // MARK: - Listener

    private func listen() {
        guard !stopped else { return }
        attempts += 1
        // A random port each session; retry a few times if it's taken.
        guard let port = NWEndpoint.Port(rawValue: UInt16.random(in: 8000...8999)) else { return }
        let parameters = NWParameters.tcp
        // Never on the cellular network. Not limited to Wi-Fi either: a computer joined to this
        // iPhone's Personal Hotspot arrives on the hotspot's bridge interface, not on Wi-Fi.
        parameters.prohibitedInterfaceTypes = [.cellular]
        // LAN only is enforced in `accept`, which drops any peer outside private and link-local ranges.
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: port)
        } catch {
            retryOrFail("Couldn\u{2019}t start Wi-Fi Transfer.")
            return
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, listener === self.listener else { return }
            switch state {
            case .ready:
                let value = port.rawValue
                DispatchQueue.main.async { self.onReady?(value) }
            case .failed(let error):
                listener.cancel()
                self.listener = nil
                if case .posix(.EADDRINUSE) = error {
                    self.retryOrFail("Couldn\u{2019}t find a free port.")
                } else {
                    self.finish("Wi-Fi Transfer stopped: \(error.localizedDescription)")
                }
            default:
                break
            }
        }
        listener.start(queue: queue)
    }

    private func retryOrFail(_ message: String) {
        if attempts < 5 {
            listen()
        } else {
            finish(message)
        }
    }

    private func finish(_ reason: String) {
        guard !stopped else { return }
        stopped = true
        listener?.cancel()
        listener = nil
        for connection in connections.values {
            connection.cancel()
        }
        connections.removeAll()
        DispatchQueue.main.async { self.onStopped?(reason) }
    }

    private func accept(_ nwConnection: NWConnection) {
        guard !stopped, Self.isLocal(nwConnection.endpoint) else {
            nwConnection.cancel()
            return
        }
        let connection = Connection(nwConnection, server: self)
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: queue)
    }

    fileprivate func closed(_ connection: Connection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
    }

    fileprivate func emit(_ event: Event) {
        DispatchQueue.main.async { self.onEvent?(event) }
    }

    /// Private IPv4 ranges, link-local and loopback, and their IPv6 counterparts.
    static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address):
            return isLocal(ipv4: [UInt8](address.rawValue))
        case .ipv6(let address):
            if address.isLinkLocal || address.isLoopback { return true }
            if let v4 = address.asIPv4 { return isLocal(ipv4: [UInt8](v4.rawValue)) }
            let bytes = [UInt8](address.rawValue)
            return bytes.first.map { $0 & 0xFE == 0xFC } ?? false
        default:
            return false
        }
    }

    private static func isLocal(ipv4 b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        return b[0] == 10
            || (b[0] == 172 && (16...31).contains(b[1]))
            || (b[0] == 192 && b[1] == 168)
            || (b[0] == 169 && b[1] == 254)
            || b[0] == 127
    }

    // MARK: - Requests

    fileprivate struct Request {
        var method: String
        var path: String
        var query: [String: String]
        var headers: [String: String]
    }

    fileprivate func handle(_ request: Request, body leftover: Data, on connection: Connection) {
        emit(.activity)
        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            connection.respond(200, contentType: "text/html; charset=utf-8", body: Data(WiFiTransferPage.html.utf8))
        case ("GET", "/favicon.ico"):
            connection.respond(204)
        case ("GET", "/api/files"):
            guard checkPIN(request, connection) else { return }
            let files = received.map { ["name": $0.name, "size": $0.size] as [String: Any] }
            let json = (try? JSONSerialization.data(withJSONObject: ["files": files])) ?? Data("{}".utf8)
            connection.respond(200, contentType: "application/json", body: json)
        case ("POST", "/api/upload"):
            guard checkPIN(request, connection) else { return }
            receiveUpload(request, leftover: leftover, on: connection)
        default:
            connection.respond(404, message: "Not found")
        }
    }

    private func checkPIN(_ request: Request, _ connection: Connection) -> Bool {
        if wrongPINs >= Self.maxWrongPINs {
            connection.respond(403, message: "Too many wrong PINs")
            return false
        }
        if request.headers["x-cassette-pin"] == pin {
            return true
        }
        wrongPINs += 1
        connection.respond(401, message: "Wrong PIN")
        if wrongPINs >= Self.maxWrongPINs {
            emit(.tooManyWrongPINs)
        }
        return false
    }

    private func receiveUpload(_ request: Request, leftover: Data, on connection: Connection) {
        let name = Self.safeFilename(request.query["name"] ?? "")
        let ext = (name as NSString).pathExtension.lowercased()
        guard !name.isEmpty, Self.acceptedExtensions.contains(ext) else {
            connection.respond(415, message: "Cassette can\u{2019}t play this kind of file")
            return
        }
        guard let lengthText = request.headers["content-length"], let length = Int64(lengthText), length > 0 else {
            connection.respond(411, message: "Missing Content-Length")
            return
        }
        let margin: Int64 = 50 * 1024 * 1024
        if let free = try? staging.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, length + margin > free {
            connection.respond(507, message: "Not enough free space on this device")
            return
        }
        let temporary = staging.appendingPathComponent(UUID().uuidString + ".part")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: temporary) else {
            connection.respond(500, message: "Couldn\u{2019}t save the file")
            return
        }
        if request.headers["expect"]?.lowercased() == "100-continue" {
            connection.send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }
        let id = UUID()
        emit(.began(id: id, name: name, size: length))
        connection.receiveBody(length: length, leftover: leftover, into: handle, progress: { [weak self] received in
            self?.emit(.progress(id: id, received: received))
        }, completion: { [weak self] ok in
            try? handle.close()
            guard let self else { return }
            guard ok else {
                try? FileManager.default.removeItem(at: temporary)
                self.emit(.failed(id: id, reason: "The upload was interrupted."))
                return
            }
            do {
                // ZIPs wait in staging for the library to unpack them (it deletes them afterwards).
                let target = ext == "zip"
                    ? self.zipDestination(for: name)
                    : LibraryStore.uniqueURL(for: name, in: self.inbox)
                try FileManager.default.moveItem(at: temporary, to: target)
                self.received.append((name: target.lastPathComponent, size: length))
                self.emit(.finished(id: id, url: target))
                let json = (try? JSONSerialization.data(withJSONObject: ["name": target.lastPathComponent])) ?? Data()
                connection.respond(201, contentType: "application/json", body: json)
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                self.emit(.failed(id: id, reason: "Couldn\u{2019}t save the file."))
                connection.respond(500, message: "Couldn\u{2019}t save the file")
            }
        })
    }

    /// ZIPs keep their name (the album folder is named after it) in a folder of their own.
    private func zipDestination(for name: String) -> URL {
        let folder = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }

    /// The last path component, without control characters, separators or a leading dot.
    static func safeFilename(_ raw: String) -> String {
        var name = (raw as NSString).lastPathComponent
        name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        name = name.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "\\", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        if name.count > 200 {
            let ext = (name as NSString).pathExtension
            name = String((name as NSString).deletingPathExtension.prefix(190)) + "." + ext
        }
        return name
    }
}

// MARK: - Connection

private final class Connection {
    private let connection: NWConnection
    private unowned let server: WiFiTransferServer
    private var head = Data()
    private var closed = false

    private static let headerEnd = Data("\r\n\r\n".utf8)
    private static let maxHeaderSize = 32 * 1024
    private static let chunkSize = 1024 * 1024

    init(_ connection: NWConnection, server: WiFiTransferServer) {
        self.connection = connection
        self.server = server
    }

    func start(queue: DispatchQueue) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.finishClose()
            default:
                break
            }
        }
        connection.start(queue: queue)
        readHead()
    }

    func cancel() {
        connection.cancel()
    }

    private func finishClose() {
        guard !closed else { return }
        closed = true
        server.closed(self)
    }

    private func readHead() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.head.append(data) }
            if let range = self.head.range(of: Self.headerEnd) {
                let headText = String(decoding: self.head[..<range.lowerBound], as: UTF8.self)
                let leftover = Data(self.head[range.upperBound...])
                self.head = Data()
                guard let request = Self.parse(headText) else {
                    self.respond(400, message: "Bad request")
                    return
                }
                self.server.handle(request, body: leftover, on: self)
            } else if self.head.count > Self.maxHeaderSize {
                self.respond(431, message: "Request header too large")
            } else if isComplete || error != nil {
                self.connection.cancel()
            } else {
                self.readHead()
            }
        }
    }

    private static func parse(_ text: String) -> WiFiTransferServer.Request? {
        let lines = text.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let components = URLComponents(string: String(parts[1])) else { return nil }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        return .init(method: String(parts[0]), path: components.path, query: query, headers: headers)
    }

    /// Streams `length` bytes of body into `handle`, one chunk at a time so a file never sits in memory.
    func receiveBody(
        length: Int64,
        leftover: Data,
        into handle: FileHandle,
        progress: @escaping (Int64) -> Void,
        completion: @escaping (Bool) -> Void
    ) {
        var received: Int64 = 0
        var lastReport = Date.distantPast

        func write(_ data: Data) -> Bool {
            let slice = data.prefix(Int(min(Int64(data.count), length - received)))
            do {
                try handle.write(contentsOf: slice)
            } catch {
                return false
            }
            received += Int64(slice.count)
            let now = Date()
            if now.timeIntervalSince(lastReport) > 0.25 || received == length {
                lastReport = now
                progress(received)
            }
            return true
        }

        func next() {
            guard received < length else {
                completion(true)
                return
            }
            let wanted = Int(min(Int64(Self.chunkSize), length - received))
            connection.receive(minimumIncompleteLength: 1, maximumLength: wanted) { data, _, isComplete, error in
                if let data, !data.isEmpty, !write(data) {
                    completion(false)
                    self.connection.cancel()
                    return
                }
                if received >= length {
                    completion(true)
                } else if isComplete || error != nil {
                    completion(false)
                    self.connection.cancel()
                } else {
                    next()
                }
            }
        }

        if !leftover.isEmpty, !write(leftover) {
            completion(false)
            connection.cancel()
            return
        }
        next()
    }

    func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func respond(_ status: Int, message: String) {
        let json = (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data()
        respond(status, contentType: "application/json", body: json)
    }

    func respond(_ status: Int, contentType: String? = nil, body: Data = Data()) {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        head += "X-Frame-Options: DENY\r\n"
        head += "Referrer-Policy: no-referrer\r\n"
        head += "Connection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        connection.send(content: data, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.connection.cancel()
        })
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 411: return "Length Required"
        case 415: return "Unsupported Media Type"
        case 431: return "Request Header Fields Too Large"
        case 507: return "Insufficient Storage"
        default: return "Internal Server Error"
        }
    }
}
#endif
