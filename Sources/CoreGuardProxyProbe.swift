import Darwin
import Foundation

enum CoreGuardProxyProbe {
    private static let timeoutMilliseconds: Int32 = 750

    /// Returns nil when the proxy is not a supported loopback endpoint.
    static func socks5NoAuthenticationAvailable(for proxy: String?) -> Bool? {
        guard let proxy,
            let endpoint = URLComponents(string: "socks5://\(proxy)"),
            let host = endpoint.host,
            let port = endpoint.port,
            (1...65535).contains(port)
        else { return nil }

        let descriptor: Int32
        var addressLength: socklen_t
        var address = sockaddr_storage()

        if host == "127.0.0.1" {
            var ipv4 = sockaddr_in()
            ipv4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            ipv4.sin_family = sa_family_t(AF_INET)
            ipv4.sin_port = in_port_t(port).bigEndian
            guard inet_pton(AF_INET, host, &ipv4.sin_addr) == 1 else { return nil }
            _ = withUnsafePointer(to: &ipv4) { source in
                memcpy(&address, source, MemoryLayout<sockaddr_in>.size)
            }
            addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        } else if host == "::1" {
            var ipv6 = sockaddr_in6()
            ipv6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            ipv6.sin6_family = sa_family_t(AF_INET6)
            ipv6.sin6_port = in_port_t(port).bigEndian
            guard inet_pton(AF_INET6, host, &ipv6.sin6_addr) == 1 else { return nil }
            _ = withUnsafePointer(to: &ipv6) { source in
                memcpy(&address, source, MemoryLayout<sockaddr_in6>.size)
            }
            addressLength = socklen_t(MemoryLayout<sockaddr_in6>.size)
            descriptor = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
        } else {
            return nil
        }

        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }
        guard Darwin.fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else { return false }
        let deadline =
            DispatchTime.now().uptimeNanoseconds
            + UInt64(timeoutMilliseconds) * 1_000_000

        var noSignal: Int32 = 1
        _ = Darwin.setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSignal,
            socklen_t(MemoryLayout<Int32>.size)
        )

        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                Darwin.connect(descriptor, socketAddress, addressLength)
            }
        }
        if connected != 0 {
            guard errno == EINPROGRESS,
                waitForSocket(descriptor, events: Int16(POLLOUT), deadline: deadline)
            else { return false }
            var socketError: Int32 = 0
            var socketErrorLength = socklen_t(MemoryLayout<Int32>.size)
            guard
                Darwin.getsockopt(
                    descriptor,
                    SOL_SOCKET,
                    SO_ERROR,
                    &socketError,
                    &socketErrorLength
                ) == 0, socketError == 0
            else { return false }
        }

        guard sendAll([0x05, 0x01, 0x00], to: descriptor, deadline: deadline),
            let response = receiveExactly(2, from: descriptor, deadline: deadline)
        else { return false }
        return response == [0x05, 0x00]
    }

    private static func waitForSocket(
        _ descriptor: Int32,
        events: Int16,
        deadline: UInt64
    ) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadline > now else { return false }
        let remainingNanoseconds = deadline - now
        let remainingMilliseconds = Int32(
            min((remainingNanoseconds + 999_999) / 1_000_000, UInt64(Int32.max))
        )
        var pollDescriptor = pollfd(fd: descriptor, events: events, revents: 0)
        let result = Darwin.poll(&pollDescriptor, 1, remainingMilliseconds)
        if result < 0 && errno == EINTR {
            return waitForSocket(descriptor, events: events, deadline: deadline)
        }
        return result > 0 && pollDescriptor.revents & events != 0
    }

    private static func sendAll(_ bytes: [UInt8], to descriptor: Int32, deadline: UInt64) -> Bool {
        bytes.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return false }
            var sent = 0
            while sent < buffer.count {
                guard waitForSocket(descriptor, events: Int16(POLLOUT), deadline: deadline) else {
                    return false
                }
                let result = Darwin.send(
                    descriptor,
                    baseAddress.advanced(by: sent),
                    buffer.count - sent,
                    0
                )
                if result > 0 {
                    sent += result
                } else if errno != EINTR && errno != EAGAIN {
                    return false
                }
            }
            return true
        }
    }

    private static func receiveExactly(
        _ count: Int,
        from descriptor: Int32,
        deadline: UInt64
    ) -> [UInt8]? {
        var response = [UInt8](repeating: 0, count: count)
        let receivedAll = response.withUnsafeMutableBytes { buffer -> Bool in
            guard let baseAddress = buffer.baseAddress else { return false }
            var received = 0
            while received < buffer.count {
                guard waitForSocket(descriptor, events: Int16(POLLIN), deadline: deadline) else {
                    return false
                }
                let result = Darwin.recv(
                    descriptor,
                    baseAddress.advanced(by: received),
                    buffer.count - received,
                    0
                )
                if result > 0 {
                    received += result
                } else if errno != EINTR && errno != EAGAIN {
                    return false
                }
            }
            return true
        }
        return receivedAll ? response : nil
    }
}
