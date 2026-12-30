// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin

enum Connectivity {
    case connected, reconnect, failed

    static func result(
        reachable: Bool,
        isRetry: Bool,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> Self {
        if reachable { return .connected }
        if isRetry { return .failed }
        try await sleep(.seconds(5))
        return .reconnect
    }

    static func reachable(interface: String) async throws -> Bool {
        for host in ["1.1.1.1", "8.8.8.8"] {
            if try await connect(interface: interface, host: host, port: 443) { return true }
        }
        return false
    }

    static func connect(interface: String, host: String, port: UInt16) async throws -> Bool {
        try Task.checkCancellation()
        var index = if_nametoindex(interface)
        guard index != 0 else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        // Never let Wi-Fi or a different tether satisfy this device's check.
        guard setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout.size(ofValue: index))) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return false }
        let status = withUnsafePointer(to: address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(address.sin_len))
            }
        }
        if status == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        let deadline = ContinuousClock.now + .seconds(2)
        var pending = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        while ContinuousClock.now < deadline {
            let ready = poll(&pending, 1, 0)
            if ready < 0 && errno != EINTR { return false }
            if ready > 0 {
                var error: Int32 = 0
                var length = socklen_t(MemoryLayout.size(ofValue: error))
                return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}
