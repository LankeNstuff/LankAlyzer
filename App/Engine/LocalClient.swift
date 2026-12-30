import Foundation
import Network
import Security
import LankCore

enum LocalTrouble: LocalizedError {
    case noAnswer, refused, notAllowed, gone
    var errorDescription: String? {
        switch self {
        case .noAnswer: return "It didn't answer."
        case .refused: return "It didn't accept that."
        case .notAllowed: return "It asks for a password or permission first."
        case .gone: return "The connection ended."
        }
    }
}

/// Talks to one device on the joined Wi-Fi network. Never leaves over mobile data or a VPN.
struct LocalClient: Sendable {
    let host: String

    func request(_ method: String = "GET", _ path: String, port: Int = 80, tls: Bool = false, headers: [String: String] = [:],
                 body: Data = Data(), timeout: TimeInterval = 3) async throws -> HTTPReply {
        let ask = HTTPReply.request(method, path, host: port == 80 ? host : "\(host):\(port)", headers: headers, body: body)
        return try await exchange(ask, port: port, tls: tls, timeout: timeout) { HTTPReply.parse($0, isClosed: $1) }
    }

    /// The JSON answer to a request that has to succeed.
    func json(_ method: String = "GET", _ path: String, port: Int = 80, send: [String: Any]? = nil) async throws -> Any {
        let body = send.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let reply = try await request(method, path, port: port, headers: send == nil ? [:] : ["Content-Type": "application/json"], body: body)
        if reply.status == 401 || reply.status == 403 { throw LocalTrouble.notAllowed }
        guard reply.isOK, let json = reply.json else { throw LocalTrouble.refused }
        return json
    }

    /// Sends once and collects until `parse` is satisfied. Its second value says that nothing more will come.
    func exchange<T: Sendable>(_ data: Data, port: Int, tls: Bool = false, timeout: TimeInterval = 3,
                               parse: @escaping @Sendable (Data, Bool) -> T?) async throws -> T {
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { throw LocalTrouble.noAnswer }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: Self.parameters(tls: tls))
        let e = Exchange(c, data, parse)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { e.start($0, timeout: timeout) }
        } onCancel: { e.cancel() }
    }

    static func parameters(tls: Bool) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 4
        tcp.noDelay = true
        var secure: NWProtocolTLS.Options?
        if tls {
            let o = NWProtocolTLS.Options()
            // Home devices make their own certificates, so there is nobody to vouch for them. Nothing the person types goes over this.
            sec_protocol_options_set_verify_block(o.securityProtocolOptions, { _, _, done in done(true) }, .global())
            secure = o
        }
        let p = NWParameters(tls: secure, tcp: tcp)
        p.requiredInterfaceType = .wifi
        return p
    }
}

/// Everything here runs on its own queue.
private final class Exchange<T: Sendable>: @unchecked Sendable {
    private let queue = DispatchQueue(label: "lankalyzer.exchange")
    private let connection: NWConnection, data: Data, parse: @Sendable (Data, Bool) -> T?
    private var buffer = Data(), waiting: CheckedContinuation<T, Error>?, isOver = false

    init(_ c: NWConnection, _ data: Data, _ parse: @escaping @Sendable (Data, Bool) -> T?) { connection = c; self.data = data; self.parse = parse }

    func start(_ w: CheckedContinuation<T, Error>, timeout: TimeInterval) {
        queue.async { [self] in
            guard !isOver else { w.resume(throwing: CancellationError()); return }
            waiting = w
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    connection.send(content: data, completion: .contentProcessed { [self] error in if error != nil { finish(.failure(LocalTrouble.gone)) } })
                    receive()
                case .failed, .waiting: finish(.failure(LocalTrouble.noAnswer))
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [self] in finish(.failure(LocalTrouble.noAnswer)) }
        }
    }

    func cancel() { queue.async { [self] in finish(.failure(CancellationError())) } }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] part, _, isDone, error in
            guard !isOver else { return }
            if let part { buffer.append(part) }
            let isLast = isDone || error != nil
            if let answer = parse(buffer, isLast) { finish(.success(answer)) }
            else if isLast || buffer.count > 4 << 20 { finish(.failure(LocalTrouble.noAnswer)) }
            else { receive() }
        }
    }

    private func finish(_ result: Result<T, Error>) {
        guard !isOver else { return }
        isOver = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        waiting?.resume(with: result)
        waiting = nil
    }
}

/// A connection that stays open, plain or as a web socket.
@MainActor
final class LocalSocket {
    var onData: ((Data) -> Void)?
    private(set) var isOpen = false
    private var isOver = false
    private let connection: NWConnection
    private let isWeb: Bool

    init(host: String, port: Int, tls: Bool) {
        isWeb = false
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? .https, using: LocalClient.parameters(tls: tls))
    }

    init(web url: URL) {
        isWeb = true
        let p = LocalClient.parameters(tls: url.scheme == "wss"), o = NWProtocolWebSocket.Options()
        o.autoReplyPing = true
        p.defaultProtocolStack.applicationProtocols.insert(o, at: 0)
        connection = NWConnection(to: .url(url), using: p)
    }

    func open() async throws {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready: self.isOpen = true; self.receive()
                case .failed, .waiting, .cancelled: self.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        for _ in 0 ..< 100 where !isOpen && !isOver { try await Task.sleep(for: .milliseconds(50)) }
        if !isOpen { close(); throw LocalTrouble.noAnswer }
    }

    func send(_ data: Data) throws {
        guard isOpen else { throw LocalTrouble.gone }
        if isWeb {
            let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
        } else {
            connection.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    func send(_ json: [String: Any]) throws { try send(JSONSerialization.data(withJSONObject: json)) }

    func close() {
        guard !isOver else { return }
        isOver = true
        isOpen = false
        onData = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func receive() {
        let next: @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void = { [weak self] data, _, isDone, error in
            MainActor.assumeIsolated {
                guard let self, !self.isOver else { return }
                if let data, !data.isEmpty { self.onData?(data) }
                // In a web socket each message is complete, which doesn't end the connection.
                if error != nil || (isDone && !self.isWeb) || (self.isWeb && data == nil) { self.close() } else { self.receive() }
            }
        }
        if isWeb { connection.receiveMessage(completion: next) } else { connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536, completion: next) }
    }
}

/// Keys that TVs and light hubs hand out after the person allows it on the device. Kept in the iPhone's keychain.
enum PairingKeys {
    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "LankAlyzer.pairing", kSecAttrAccount as String: name]
    }
    static func get(_ name: String) -> String? {
        var q = query(name), out: CFTypeRef?
        q[kSecReturnData as String] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ name: String, _ value: String) {
        SecItemDelete(query(name) as CFDictionary)
        var q = query(name)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
