// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Testing
@testable import ReRNDISDaemon

@Suite struct ConnectivityTests {
    @Test func usesOnlyTheRequestedInterface() async throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(address.sin_len)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                try #require(bind(listener, socketAddress, length) == 0)
                try #require(getsockname(listener, socketAddress, &length) == 0)
            }
        }
        let port = UInt16(bigEndian: address.sin_port)
        #expect(try await !Connectivity.connect(interface: "lo0", host: "127.0.0.1", port: port))
        try #require(listen(listener, 1) == 0)
        #expect(try await Connectivity.connect(interface: "lo0", host: "127.0.0.1", port: port))
        #expect(try await !Connectivity.connect(interface: "missing0", host: "127.0.0.1", port: port))
    }

    @Test func onlyFirstFailureWaitsAndReconnects() async throws {
        var delays: [Duration] = []
        for retry in [false, true] {
            let success = try await Connectivity.result(reachable: true, isRetry: retry) { delays.append($0) }
            #expect(success == .connected)
            let failure = try await Connectivity.result(reachable: false, isRetry: retry) { delays.append($0) }
            #expect(failure == (retry ? .failed : .reconnect))
        }
        #expect(delays == [.seconds(5)])
    }

    @Test func removalCancelsReconnect() async {
        let task = Task {
            try await Connectivity.result(reachable: false, isRetry: false)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
