import CryptoKit
import Darwin
import Foundation

enum CoreGuardTorCookie {
    static func read(path: String) throws -> Data {
        let url = URL(fileURLWithPath: path)

        guard
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            let handle = try? FileHandle(forReadingFrom: url)
        else {
            throw TorControlError.cookieUnreadable
        }

        defer { try? handle.close() }

        var data = Data()

        while data.count < 33 {
            guard let chunk = try handle.read(upToCount: 33 - data.count),
                !chunk.isEmpty
            else { break }

            data.append(chunk)
        }

        return data
    }
}

struct CoreGuardTorControlSettings: Sendable, Equatable {
    let host: String
    let port: Int
    let cookieFilePath: String

    static func defaults(homeDirectory: String = NSHomeDirectory()) -> CoreGuardTorControlSettings {
        CoreGuardTorControlSettings(
            host: "127.0.0.1",
            port: 9051,
            cookieFilePath: (homeDirectory as NSString)
                .appendingPathComponent(".tor/control_auth_cookie")
        )
    }
}

struct CoreGuardTorStream: Sendable, Equatable {
    let id: String
    let status: String
    let circuitID: String
    let target: String
    let sourceAddress: String?

    init(
        id: String,
        status: String,
        circuitID: String,
        target: String,
        sourceAddress: String? = nil
    ) {
        self.id = id
        self.status = status
        self.circuitID = circuitID
        self.target = target
        self.sourceAddress = sourceAddress
    }

    var hasActiveCircuit: Bool {
        status == "SUCCEEDED" && circuitID != "0"
    }
}

enum CoreGuardTorControlStatus: Sendable, Equatable {
    case notConfigured
    case unsupportedProxy
    case controlPortUnavailable
    case cookieNotSelected
    case cookieUnreadable
    case invalidCookieFormat
    case authenticationFailed
    case socksListenerMismatch
    case listenerDataUnavailable
    case streamDataUnavailable
    case authenticated
    case available

    var localizationKey: String {
        switch self {
        case .notConfigured: "Not configured"
        case .unsupportedProxy: "Unsupported proxy"
        case .controlPortUnavailable: "ControlPort unavailable"
        case .cookieNotSelected: "Cookie not selected"
        case .cookieUnreadable: "Cookie unreadable"
        case .invalidCookieFormat: "Invalid cookie format"
        case .authenticationFailed: "Cookie authentication failed"
        case .socksListenerMismatch: "SOCKS listener mismatch"
        case .listenerDataUnavailable: "Unavailable"
        case .streamDataUnavailable: "Stream data unavailable"
        case .authenticated: "Connected"
        case .available: "Connected"
        }
    }
}

struct CoreGuardTorInspection: Sendable {
    let status: CoreGuardTorControlStatus
    let streams: [CoreGuardTorStream]?
    let bootstrapProgress: Int?
    let circuitEstablished: Bool?

    init(
        status: CoreGuardTorControlStatus,
        streams: [CoreGuardTorStream]?,
        bootstrapProgress: Int? = nil,
        circuitEstablished: Bool? = nil
    ) {
        self.status = status
        self.streams = streams
        self.bootstrapProgress = bootstrapProgress
        self.circuitEstablished = circuitEstablished
    }
}

struct CoreGuardTorPeerInspector: Sendable {
    let settings: CoreGuardTorControlSettings

    /// Reads active stream status through SAFECOOKIE and read-only GETINFO commands.
    func activeStreams(
        for socksProxy: String?, sourceAddressesByStreamID: [String: String] = [:]
    ) -> [CoreGuardTorStream]? {
        inspect(for: socksProxy, sourceAddressesByStreamID: sourceAddressesByStreamID).streams
    }

    func inspectControl() -> CoreGuardTorInspection {
        inspect(for: nil, allowMissingProxy: true)
    }

    func inspect(
        for socksProxy: String?,
        sourceAddressesByStreamID: [String: String] = [:],
        allowMissingProxy: Bool = false
    ) -> CoreGuardTorInspection {
        let expectedListener = Self.normalizedEndpoint(socksProxy)

        if !allowMissingProxy {
            guard let socksProxy, !socksProxy.isEmpty else {
                return CoreGuardTorInspection(status: .notConfigured, streams: nil)
            }

            guard expectedListener != nil else {
                return CoreGuardTorInspection(status: .unsupportedProxy, streams: nil)
            }
        }

        guard !settings.cookieFilePath.isEmpty else {
            return CoreGuardTorInspection(status: .cookieNotSelected, streams: nil)
        }

        guard
            let cookie = try? CoreGuardTorCookie.read(path: settings.cookieFilePath)
        else {
            return CoreGuardTorInspection(status: .cookieUnreadable, streams: nil)
        }

        guard cookie.count == 32 else {
            return CoreGuardTorInspection(status: .invalidCookieFormat, streams: nil)
        }

        guard let connection = try? TorControlConnection(host: settings.host, port: settings.port)
        else {
            return CoreGuardTorInspection(status: .controlPortUnavailable, streams: nil)
        }

        guard connection.authenticate(cookieFilePath: settings.cookieFilePath) else {
            return CoreGuardTorInspection(status: .authenticationFailed, streams: nil)
        }

        func inspection(
            status: CoreGuardTorControlStatus,
            streams: [CoreGuardTorStream]? = nil
        ) -> CoreGuardTorInspection {
            let reply = try? connection.getInfo(
                "status/bootstrap-phase status/circuit-established"
            )
            let lines = reply?.lines ?? []

            return CoreGuardTorInspection(
                status: status,
                streams: streams,
                bootstrapProgress: Self.parseBootstrapProgress(lines),
                circuitEstablished: Self.parseCircuitEstablished(lines)
            )
        }

        guard let expectedListener else {
            return inspection(status: .authenticated)
        }

        guard let listenerReply = try? connection.getInfo("net/listeners/socks") else {
            return CoreGuardTorInspection(status: .listenerDataUnavailable, streams: nil)
        }
        guard
            Self.quotedValues(for: "net/listeners/socks", in: listenerReply.lines)
                .contains(expectedListener)
        else {
            return inspection(status: .socksListenerMismatch)
        }
        guard let streamReply = try? connection.getInfo("stream-status") else {
            return CoreGuardTorInspection(status: .streamDataUnavailable, streams: nil)
        }

        return inspection(
            status: .available,
            streams: Self.parseStreams(
                streamReply.dataLines, sourceAddressesByStreamID: sourceAddressesByStreamID
            )
        )
    }

    static func parseBootstrapProgress(_ lines: [String]) -> Int? {
        let prefix = "250-status/bootstrap-phase="
        guard let line = lines.first(where: { $0.hasPrefix(prefix) }),
            let field = line.dropFirst(prefix.count)
                .split(separator: " ")
                .first(where: { $0.hasPrefix("PROGRESS=") }),
            let progress = Int(field.dropFirst("PROGRESS=".count)),
            (0...100).contains(progress)
        else { return nil }

        return progress
    }

    static func parseCircuitEstablished(_ lines: [String]) -> Bool? {
        let prefix = "250-status/circuit-established="
        guard let line = lines.first(where: { $0.hasPrefix(prefix) })
        else { return nil }

        switch line.dropFirst(prefix.count) {
        case "1": return true
        case "0": return false
        default: return nil
        }
    }

    static func parseStreams(
        _ lines: [String], sourceAddressesByStreamID: [String: String] = [:]
    ) -> [CoreGuardTorStream] {
        lines.compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 3).map(String.init)
            guard fields.count == 4,
                !fields[0].isEmpty,
                !fields[1].isEmpty,
                !fields[2].isEmpty,
                !fields[3].isEmpty
            else { return nil }
            return CoreGuardTorStream(
                id: fields[0],
                status: fields[1],
                circuitID: fields[2],
                target: fields[3],
                sourceAddress: sourceAddressesByStreamID[fields[0]]
            )
        }
    }

    static func normalizedEndpoint(_ value: String?) -> String? {
        guard let value,
            let components = URLComponents(string: "socks5://\(value)"),
            let host = components.host?.lowercased(),
            let port = components.port,
            (1...65535).contains(port),
            host == "127.0.0.1" || host == "::1"
        else { return nil }
        return host == "::1" ? "[::1]:\(port)" : "\(host):\(port)"
    }

    fileprivate static func quotedValues(for key: String, in lines: [String]) -> [String] {
        let prefix = "250-\(key)="
        guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { return [] }
        return TorControlString.quotedValues(String(line.dropFirst(prefix.count)))
    }
}

struct CoreGuardTorStreamEvent: Sendable, Equatable {
    let id: String
    let status: String
    let circuitID: String
    let target: String
    let sourceAddress: String?

    static func parse(_ line: String) -> CoreGuardTorStreamEvent? {
        let fields = line.split(separator: " ").map(String.init)
        guard fields.count >= 6,
            fields[0] == "650",
            fields[1] == "STREAM",
            !fields[2].isEmpty,
            !fields[3].isEmpty,
            !fields[4].isEmpty,
            !fields[5].isEmpty
        else { return nil }
        let sourceAddress = fields.dropFirst(6).first { $0.hasPrefix("SOURCE_ADDR=") }
            .map { String($0.dropFirst("SOURCE_ADDR=".count)) }
        return CoreGuardTorStreamEvent(
            id: fields[2],
            status: fields[3],
            circuitID: fields[4],
            target: fields[5],
            sourceAddress: sourceAddress
        )
    }
}

protocol CoreGuardTorStreamEventMonitoring: Sendable {
    func start(for socksProxy: String?)
    func sourcesSnapshot() -> [String: String]
    func stop()
}

final class CoreGuardTorStreamEventMonitor: CoreGuardTorStreamEventMonitoring, @unchecked Sendable {
    let settings: CoreGuardTorControlSettings

    private let lock = NSLock()
    private var expectedListener: String?
    private var generation: UInt64 = 0
    private var isSubscribed = false
    private var sourceAddressesByStreamID: [String: String] = [:]
    private static let maximumTrackedStreams = 4_096

    init(settings: CoreGuardTorControlSettings) {
        self.settings = settings
    }

    func start(for socksProxy: String?) {
        let listener = CoreGuardTorPeerInspector.normalizedEndpoint(socksProxy)

        lock.lock()
        guard expectedListener != listener else {
            lock.unlock()
            return
        }

        generation &+= 1
        let currentGeneration = generation
        expectedListener = listener
        isSubscribed = false
        sourceAddressesByStreamID.removeAll()
        lock.unlock()

        guard let listener else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.run(listener: listener, generation: currentGeneration)
        }
    }

    func stop() {
        start(for: nil)
    }

    func sourcesSnapshot() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return sourceAddressesByStreamID
    }

    func subscriptionActiveSnapshot() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isSubscribed
    }

    private func isCurrent(_ token: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == token && expectedListener != nil
    }

    private func run(listener: String, generation token: UInt64) {
        while isCurrent(token) {
            do {
                let connection = try TorControlConnection(
                    host: settings.host, port: settings.port
                )

                guard isCurrent(token),
                    connection.authenticate(
                        cookieFilePath: settings.cookieFilePath
                    )
                else { throw TorControlError.socketUnavailable }

                let reply = try connection.getInfo("net/listeners/socks")

                guard
                    CoreGuardTorPeerInspector.quotedValues(
                        for: "net/listeners/socks", in: reply.lines
                    ).contains(listener)
                else { throw TorControlError.commandFailed }

                guard isCurrent(token) else { return }

                try connection.subscribeToStreamEvents()
                setSubscribed(true, generation: token)

                while isCurrent(token) {
                    guard let line = try connection.readNextEventLine()
                    else { continue }

                    guard let event = CoreGuardTorStreamEvent.parse(line)
                    else { continue }

                    record(event, generation: token)
                }
            } catch {
                clearSources(generation: token)
                guard isCurrent(token) else { return }
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    private func record(
        _ event: CoreGuardTorStreamEvent,
        generation token: UInt64
    ) {
        lock.lock()
        defer { lock.unlock() }

        guard generation == token else { return }

        if event.status == "CLOSED" || event.status == "FAILED" {
            sourceAddressesByStreamID.removeValue(forKey: event.id)
        } else if let sourceAddress = event.sourceAddress {
            if sourceAddressesByStreamID[event.id] == nil,
                sourceAddressesByStreamID.count >= Self.maximumTrackedStreams
            {
                sourceAddressesByStreamID.removeAll(keepingCapacity: true)
            }
            sourceAddressesByStreamID[event.id] = sourceAddress
        }
    }

    private func clearSources(generation token: UInt64) {
        lock.lock()
        defer { lock.unlock() }

        guard generation == token else { return }

        isSubscribed = false
        sourceAddressesByStreamID.removeAll(keepingCapacity: true)
    }

    private func setSubscribed(
        _ subscribed: Bool,
        generation token: UInt64
    ) {
        lock.lock()
        defer { lock.unlock() }

        guard generation == token else { return }

        isSubscribed = subscribed
    }
}

struct TorControlReply {
    let code: Int
    let lines: [String]
    let dataLines: [String]
}

final class TorControlConnection {
    private static let maximumReplyBytes = 512 * 1_024
    private static let maximumLineBytes = 16_384
    private static let maximumPendingEvents = 1_024
    private static let maximumPendingEventBytes = 512 * 1_024
    private let descriptor: Int32
    private var pendingEvents: [String] = []
    private var pendingEventBytes = 0
    private var bufferedLineBytes: [UInt8] = []

    init(host: String, port: Int) throws {
        guard (1...65535).contains(port) else { throw TorControlError.invalidEndpoint }

        var address = sockaddr_storage()
        let addressLength: socklen_t
        let family: Int32
        if host == "127.0.0.1" {
            var ipv4 = sockaddr_in()
            ipv4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            ipv4.sin_family = sa_family_t(AF_INET)
            ipv4.sin_port = in_port_t(port).bigEndian
            guard inet_pton(AF_INET, host, &ipv4.sin_addr) == 1 else {
                throw TorControlError.invalidEndpoint
            }
            _ = withUnsafePointer(to: &ipv4) { source in
                memcpy(&address, source, MemoryLayout<sockaddr_in>.size)
            }
            addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            family = AF_INET
        } else if host == "::1" {
            var ipv6 = sockaddr_in6()
            ipv6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            ipv6.sin6_family = sa_family_t(AF_INET6)
            ipv6.sin6_port = in_port_t(port).bigEndian
            guard inet_pton(AF_INET6, host, &ipv6.sin6_addr) == 1 else {
                throw TorControlError.invalidEndpoint
            }
            _ = withUnsafePointer(to: &ipv6) { source in
                memcpy(&address, source, MemoryLayout<sockaddr_in6>.size)
            }
            addressLength = socklen_t(MemoryLayout<sockaddr_in6>.size)
            family = AF_INET6
        } else {
            throw TorControlError.invalidEndpoint
        }

        let socket = Darwin.socket(family, SOCK_STREAM, 0)
        guard socket >= 0 else { throw TorControlError.socketUnavailable }
        var noSignal: Int32 = 1
        _ = Darwin.setsockopt(
            socket, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)
        )
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = Darwin.setsockopt(
            socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)
        )
        _ = Darwin.setsockopt(
            socket, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)
        )

        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                Darwin.connect(socket, socketAddress, addressLength)
            }
        }
        guard connected == 0 else {
            Darwin.close(socket)
            throw TorControlError.socketUnavailable
        }
        descriptor = socket
    }

    deinit {
        Darwin.close(descriptor)
    }

    func authenticate(cookieFilePath: String) -> Bool {
        do {
            let protocolInfo = try sendCommand("PROTOCOLINFO 1")
            guard protocolInfo.code == 250,
                let authLine = protocolInfo.lines.first(where: { $0.hasPrefix("250-AUTH ") }),
                authLine.contains("SAFECOOKIE"),
                let reportedPath = TorControlString.quotedValue(after: "COOKIEFILE=", in: authLine),
                URL(fileURLWithPath: reportedPath).standardizedFileURL.path
                    == URL(fileURLWithPath: cookieFilePath).standardizedFileURL.path,
                let cookie = try? CoreGuardTorCookie.read(path: cookieFilePath),
                cookie.count == 32
            else { return false }

            let clientNonce = Self.randomBytes(count: 32)
            guard
                let challenge = try? sendCommand(
                    "AUTHCHALLENGE SAFECOOKIE \(Self.hex(clientNonce))"
                ), challenge.code == 250,
                let serverHashHex = Self.value(named: "SERVERHASH", in: challenge.lines),
                let serverNonceHex = Self.value(named: "SERVERNONCE", in: challenge.lines),
                let serverHash = Data(hexadecimal: serverHashHex),
                let serverNonce = Data(hexadecimal: serverNonceHex),
                serverNonce.count == 32
            else { return false }

            let message = cookie + clientNonce + serverNonce
            let serverKey = SymmetricKey(
                data: Data("Tor safe cookie authentication server-to-controller hash".utf8))
            guard
                HMAC<SHA256>.isValidAuthenticationCode(
                    serverHash, authenticating: message, using: serverKey
                )
            else { return false }

            let clientKey = SymmetricKey(
                data: Data("Tor safe cookie authentication controller-to-server hash".utf8))
            let clientHash = HMAC<SHA256>.authenticationCode(for: message, using: clientKey)
            let authenticated = try sendCommand("AUTHENTICATE \(Self.hex(Data(clientHash)))")
            return authenticated.code == 250
        } catch {
            return false
        }
    }

    func getInfo(_ key: String) throws -> TorControlReply {
        let reply = try sendCommand("GETINFO \(key)")
        guard reply.code == 250 else { throw TorControlError.commandFailed }
        return reply
    }

    func subscribeToStreamEvents() throws {
        let reply = try sendCommand("SETEVENTS STREAM")
        guard reply.code == 250 else { throw TorControlError.commandFailed }
    }

    func readNextEventLine() throws -> String? {
        if !pendingEvents.isEmpty {
            let event = pendingEvents.removeFirst()
            pendingEventBytes -= event.utf8.count
            return event
        }
        do {
            return try readLine()
        } catch TorControlError.readTimedOut {
            return nil
        }
    }

    private func sendCommand(_ command: String) throws -> TorControlReply {
        guard !command.contains("\r"), !command.contains("\n") else {
            throw TorControlError.invalidCommand
        }
        let deadline = DispatchTime.now().uptimeNanoseconds + 5_000_000_000
        var bytes = Array(command.utf8)
        bytes.append(contentsOf: [0x0D, 0x0A])
        try bytes.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { throw TorControlError.writeFailed }
            var sent = 0
            while sent < buffer.count {
                guard try waitForIO(Int16(POLLOUT), deadline: deadline) else {
                    throw TorControlError.writeFailed
                }
                let count = Darwin.send(
                    descriptor,
                    baseAddress.advanced(by: sent),
                    buffer.count - sent,
                    MSG_DONTWAIT
                )
                if count > 0 {
                    sent += count
                } else if count == 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK)
                {
                    throw TorControlError.writeFailed
                }
            }
        }
        return try readReply(deadline: deadline)
    }

    private func readReply(deadline: UInt64) throws -> TorControlReply {
        var lines: [String] = []
        var dataLines: [String] = []
        var totalBytes = 0
        while true {
            let line = try readLine(deadline: deadline)
            if line.hasPrefix("650 ") {
                let eventBytes = line.utf8.count

                guard pendingEvents.count < Self.maximumPendingEvents,
                    pendingEventBytes + eventBytes <= Self.maximumPendingEventBytes
                else {
                    throw TorControlError.replyTooLarge
                }

                pendingEvents.append(line)
                pendingEventBytes += eventBytes
                continue
            }
            totalBytes += line.utf8.count
            guard totalBytes <= Self.maximumReplyBytes,
                line.count >= 4,
                let code = Int(line.prefix(3))
            else { throw TorControlError.invalidReply }
            lines.append(line)

            let separator = line[line.index(line.startIndex, offsetBy: 3)]
            if separator == "+" {
                while true {
                    let dataLine = try readLine(deadline: deadline)
                    totalBytes += dataLine.utf8.count
                    guard totalBytes <= Self.maximumReplyBytes else {
                        throw TorControlError.replyTooLarge
                    }
                    if dataLine == "." { break }
                    dataLines.append(
                        dataLine.hasPrefix("..") ? String(dataLine.dropFirst()) : dataLine)
                }
            }
            if separator == " " {
                return TorControlReply(code: code, lines: lines, dataLines: dataLines)
            }
            guard separator == "-" || separator == "+" else {
                throw TorControlError.invalidReply
            }
        }
    }

    private func readLine(deadline: UInt64? = nil) throws -> String {
        var bytes = bufferedLineBytes
        while bytes.count < Self.maximumLineBytes {
            if let deadline, try !waitForIO(Int16(POLLIN), deadline: deadline) {
                throw TorControlError.readTimedOut
            }
            var byte: UInt8 = 0
            let flags = deadline == nil ? 0 : MSG_DONTWAIT
            let count = Darwin.recv(descriptor, &byte, 1, flags)
            if let deadline, DispatchTime.now().uptimeNanoseconds >= deadline {
                throw TorControlError.readTimedOut
            }
            if count == 1 {
                if byte == 0x0A {
                    if bytes.last == 0x0D { bytes.removeLast() }
                    bufferedLineBytes.removeAll(keepingCapacity: true)
                    return String(decoding: bytes, as: UTF8.self)
                }
                bytes.append(byte)
            } else if count < 0 && errno == EINTR {
                continue
            } else if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                if deadline != nil { continue }
                bufferedLineBytes = bytes
                throw TorControlError.readTimedOut
            } else {
                throw TorControlError.readFailed
            }
        }
        throw TorControlError.replyTooLarge
    }

    private func waitForIO(_ events: Int16, deadline: UInt64) throws -> Bool {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return false }
            let remaining = deadline - now
            let milliseconds = Int32((remaining + 999_999) / 1_000_000)
            var item = pollfd(fd: descriptor, events: events, revents: 0)
            let result = Darwin.poll(&item, 1, milliseconds)
            if result > 0 {
                return DispatchTime.now().uptimeNanoseconds < deadline
            }
            if result == 0 { return false }
            if errno != EINTR { throw TorControlError.socketUnavailable }
        }
    }

    private static func value(named key: String, in lines: [String]) -> String? {
        let prefix = "\(key)="
        for line in lines {
            guard let range = line.range(of: prefix) else { continue }
            let value = line[range.upperBound...].prefix { !$0.isWhitespace }
            if !value.isEmpty { return String(value) }
        }
        return nil
    }

    private static func randomBytes(count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

private enum TorControlError: Error {
    case cookieUnreadable
    case invalidEndpoint
    case socketUnavailable
    case invalidCommand
    case writeFailed
    case readFailed
    case readTimedOut
    case invalidReply
    case replyTooLarge
    case commandFailed
}

private enum TorControlString {
    static func quotedValue(after key: String, in input: String) -> String? {
        guard let range = input.range(of: key) else { return nil }
        let suffix = input[range.upperBound...].drop(while: \.isWhitespace)
        return decodeQuoted(suffix).value
    }

    static func quotedValues(_ input: String) -> [String] {
        var values: [String] = []
        var remaining = input[...]
        while let quote = remaining.firstIndex(of: "\"") {
            let decoded = decodeQuoted(remaining[quote...])
            guard let value = decoded.value else { return values }
            values.append(value)
            remaining = decoded.remaining
        }
        return values
    }

    private static func decodeQuoted(_ input: Substring) -> (value: String?, remaining: Substring) {
        guard input.first == "\"" else { return (nil, input) }
        var output = ""
        var index = input.index(after: input.startIndex)
        while index < input.endIndex {
            let character = input[index]
            index = input.index(after: index)
            if character == "\"" { return (output, input[index...]) }
            if character != "\\" {
                output.append(character)
                continue
            }
            guard index < input.endIndex else { return (nil, input[index...]) }
            let escaped = input[index]
            index = input.index(after: index)
            switch escaped {
            case "n": output.append("\n")
            case "r": output.append("\r")
            case "t": output.append("\t")
            case "x":
                guard input.distance(from: index, to: input.endIndex) >= 2 else {
                    return (nil, input[index...])
                }
                let end = input.index(index, offsetBy: 2)
                guard let byte = UInt8(input[index..<end], radix: 16) else {
                    return (nil, input[index...])
                }
                output.append(Character(UnicodeScalar(byte)))
                index = end
            default: output.append(escaped)
            }
        }
        return (nil, input[input.endIndex...])
    }
}

extension Data {
    fileprivate init?(hexadecimal string: String) {
        guard string.count.isMultiple(of: 2) else { return nil }
        var data = Data()
        var index = string.startIndex
        while index < string.endIndex {
            let end = string.index(index, offsetBy: 2)
            guard let byte = UInt8(string[index..<end], radix: 16) else { return nil }
            data.append(byte)
            index = end
        }
        self = data
    }
}
