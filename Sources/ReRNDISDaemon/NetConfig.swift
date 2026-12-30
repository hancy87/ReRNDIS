// SPDX-License-Identifier: GPL-2.0-or-later
// IPv4 bring-up on the feth system side. `ipconfig set DHCP` routes through
// IPConfiguration's normal registration path: the lease, the scoped route, and
// the service state keys come from the system. Only fill missing routes and DNS.

import Foundation
import SystemConfiguration

enum NetConfig {
    @discardableResult
    private static func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (127, "\(error)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func startDHCP(interface: String) {
        let result = run("/usr/sbin/ipconfig", ["set", interface, "DHCP"])
        if result.status != 0 {
            DaemonLog.error(.net, "ipconfig set \(interface) DHCP exited \(result.status): \(result.output)")
        }
    }

    static func stopDHCP(interface: String) {
        _ = run("/usr/sbin/ipconfig", ["set", interface, "NONE"])
    }

    /// IPConfiguration assigns the address before it publishes the service.
    static func waitForLease(pair: FethPair, timeoutSeconds: Double) async -> ServiceInfo? {
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if let service = serviceInfo(pair: pair) { return service }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    struct ServiceInfo {
        let address: String
        let serviceID: String
        let router: String?
    }

    /// Read all IPv4 services in one snapshot so a lease change cannot race a key-by-key scan.
    static func serviceInfo(pair: FethPair) -> ServiceInfo? {
        guard let address = pair.systemSideIPv4() else { return nil }
        let prefix = "State:/Network/Service/"
        let suffix = "/IPv4"
        let patterns = [prefix + "[^/]+" + suffix] as CFArray
        guard let services = SCDynamicStoreCopyMultiple(nil, nil, patterns) as? [String: Any] else { return nil }
        for (key, entry) in services {
            guard let value = entry as? [String: Any],
                  value["InterfaceName"] as? String == pair.systemSide,
                  let addresses = value["Addresses"] as? [String], addresses.contains(address) else { continue }
            let serviceID = key.dropFirst(prefix.count).dropLast(suffix.count)
            return ServiceInfo(address: address, serviceID: String(serviceID), router: value["Router"] as? String)
        }
        return nil
    }

    /// Find the non-interface-scoped IPv4 default route. Scoped
    /// defaults (the I flag) do not serve unbound sockets, so they must not
    /// count as connectivity here.
    static func defaultRoute() -> (interfaceName: String, gateway: String)? {
        parseDefaultRoute(run("/usr/sbin/netstat", ["-rn", "-f", "inet"]).output)
    }

    static func parseDefaultRoute(_ output: String) -> (interfaceName: String, gateway: String)? {
        for line in output.split(separator: "\n") where line.hasPrefix("default") {
            let columns = line.split(whereSeparator: \.isWhitespace)
            if columns.count >= 4, columns[0] == "default", !columns[2].contains("I") {
                return (String(columns[3]), String(columns[1]))
            }
        }
        return nil
    }

    static func addDefaultRoute(router: String) -> Bool {
        let result = run("/sbin/route", ["-n", "add", "default", router])
        if result.status != 0 {
            DaemonLog.error(.net, "route add default \(router) exited \(result.status)")
        }
        return result.status == 0
    }

    static func deleteDefaultRoute(router: String) {
        _ = run("/sbin/route", ["-n", "delete", "default", router])
    }

    /// Primary IPv4 service elected by IPMonitor, nil when no uplink is primary
    /// (for example Wi-Fi just turned off and only the tether remains).
    static func globalIPv4PrimaryService() -> String? {
        let value = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        return value?["PrimaryService"] as? String
    }

    /// A temporary key is released with its lease. configd can replace it at
    /// any time, and dropping our session then leaves the replacement alone.
    static func temporaryDNS(servers: [String], serviceID: String? = nil) -> SCDynamicStore? {
        guard !servers.isEmpty else { return nil }
        let scope = serviceID.map { "Service/\($0)" } ?? "Global"
        let key = "State:/Network/\(scope)/DNS" as CFString
        guard let store = SCDynamicStoreCreate(nil, "rerndisd-dns" as CFString, nil, nil),
              SCDynamicStoreAddTemporaryValue(store, key, ["ServerAddresses": servers] as CFDictionary)
        else {
            let error = SCError()
            if error != kSCStatusKeyExists {
                DaemonLog.error(.net, "could not publish DNS for \(scope): \(error)")
            }
            return nil
        }
        return store
    }

    /// DNS servers offered in the current lease, from ipconfig's packet dump.
    /// Format in the dump: `domain_name_server (ip_mult): {10.221.71.129}`.
    static func leaseDNSServers(interface: String) -> [String] {
        let output = run("/usr/sbin/ipconfig", ["getpacket", interface]).output
        guard let line = output.split(separator: "\n").first(where: { $0.contains("domain_name_server") }),
              let open = line.firstIndex(of: "{"), let close = line.firstIndex(of: "}")
        else { return [] }
        return line[line.index(after: open)..<close]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
