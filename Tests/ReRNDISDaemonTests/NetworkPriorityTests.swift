// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import ReRNDISShared
import Synchronization
import Testing
@testable import ReRNDISDaemon

@Suite struct NetworkPriorityTests {
    private let first = NetworkReconciler.LeaseContext(
        interfaceName: "feth0", serviceID: "first", router: "192.0.2.1", dnsServers: [], serial: "A"
    )
    private let second = NetworkReconciler.LeaseContext(
        interfaceName: "feth2", serviceID: "second", router: "192.0.2.2", dnsServers: [], serial: "B"
    )

    @Test func legacySettingsAndStatus() throws {
        let settings = Data(#"{"txMode":"balanced","rxReaders":2,"preferredDevice":"B"}"#.utf8)
        let config = try JSONDecoder().decode(DaemonConfiguration.self, from: settings)
        #expect(config.networkPriority == .automatic)
        #expect(config.preferredDevice == "B")
        let legacy = Data(#"{"version":"old","enabled":true,"devices":[]}"#.utf8)
        #expect(try JSONDecoder().decode(DaemonStatus.self, from: legacy).network == nil)
    }

    @Test(arguments: DaemonConfiguration.NetworkPriority.allCases)
    func settingsRoundTrip(_ priority: DaemonConfiguration.NetworkPriority) throws {
        var config = DaemonConfiguration.default
        config.networkPriority = priority
        #expect(config.sharesDataPlane(with: .default))
        config.rxReaders = 99
        let encoded = try JSONEncoder().encode(config.clamped())
        let saved = try JSONDecoder().decode(DaemonConfiguration.self, from: encoded)
        #expect(saved.networkPriority == priority)
        #expect(saved.rxReaders == 8)
    }

    @Test func ranksFollowModeAndReadyDevices() {
        var config = DaemonConfiguration.default
        config.preferredDevice = "B"
        let leases = [first, second]
        #expect(UplinkPreference(configuration: config, leases: leases).ranks.isEmpty)
        config.networkPriority = .usbFirst
        #expect(UplinkPreference(configuration: config, leases: leases).ranks == ["second": "First"])
        #expect(UplinkPreference(configuration: config, leases: [first]).ranks == ["first": "First"])
        config.networkPriority = .usbBackup
        #expect(UplinkPreference(configuration: config, leases: leases).ranks == ["first": "Last", "second": "Last"])
        #expect(UplinkPreference(configuration: config, leases: []).ranks.isEmpty)
    }

    @Test func preferredDeviceWithoutRouterDoesNotBlockFallback() {
        var config = DaemonConfiguration.default
        config.preferredDevice = "B"
        config.networkPriority = .usbFirst
        let pending = NetworkReconciler.LeaseContext(
            interfaceName: "feth2", serviceID: "second", router: nil, dnsServers: [], serial: "B"
        )
        let preference = UplinkPreference(configuration: config, leases: [pending, first])
        #expect(preference.selected?.serviceID == "first")
        #expect(preference.ranks == ["first": "First"])
    }

    @Test func lostAddressRequestsOneRenewalAndWithdrawsOnlyItsGateway() async {
        let address = Mutex<String?>("192.0.2.13")
        let lost = AsyncStream<Void>.makeStream()
        let healthy = AsyncStream<Void>.makeStream()
        var leases = [
            NetworkReconciler.ActiveLease(
                context: first, address: "192.0.2.13", currentAddress: { address.withLock { $0 } },
                invalidated: lost.continuation
            ),
            NetworkReconciler.ActiveLease(
                context: second, address: "192.0.2.14", currentAddress: { "192.0.2.14" },
                invalidated: healthy.continuation
            )
        ]
        NetworkReconciler.invalidateLostLeases(&leases)
        #expect(leases.count == 2)

        // Removing iPhone USB can release feth0's address without a USB detach.
        address.withLock { $0 = nil }
        NetworkReconciler.invalidateLostLeases(&leases)
        NetworkReconciler.invalidateLostLeases(&leases)
        let preference = UplinkPreference(configuration: .default, leases: leases.map(\.context))
        #expect(preference.selected?.router == "192.0.2.2")

        lost.continuation.finish()
        healthy.continuation.finish()
        let renewals = await lost.stream.reduce(0) { count, _ in count + 1 }
        let otherRenewals = await healthy.stream.reduce(0) { count, _ in count + 1 }
        #expect(renewals == 1)
        #expect(otherRenewals == 0)
    }

    @Test func defaultRouteSkipsScopedRoutes() {
        let scoped = "default 192.0.2.1 UGScIg en0"
        #expect(NetConfig.parseDefaultRoute(scoped) == nil)
        let route = NetConfig.parseDefaultRoute(scoped + "\ndefault    192.0.2.2   UGScg     feth0\n")
        #expect(route?.interfaceName == "feth0")
        #expect(route?.gateway == "192.0.2.2")
    }
}
