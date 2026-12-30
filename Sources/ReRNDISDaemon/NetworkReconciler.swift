// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import ReRNDISShared
import SystemConfiguration

/// One queue owns the service ranks and the fallback route across all tethers.
final class NetworkReconciler: @unchecked Sendable {
    static let shared = NetworkReconciler()

    struct LeaseContext: Sendable {
        let interfaceName: String
        let serviceID: String
        let router: String?
        let dnsServers: [String]
        let serial: String?
    }

    struct ActiveLease: Sendable {
        let context: LeaseContext
        let address: String
        let currentAddress: @Sendable () -> String?
        let invalidated: AsyncStream<Void>.Continuation
    }

    private let queue = DispatchQueue(label: "be.zvz.rerndis.net-reconcile")
    private var store: SCDynamicStore?
    private var configuration: DaemonConfiguration?
    private var leases: [ActiveLease] = []
    private var ranks: [String: String] = [:]
    private var fallback: LeaseContext?
    private var fallbackDNS: SCDynamicStore?
    private var failed = false
    private var currentInterface: String?

    var networkStatus: DaemonStatus.Network {
        queue.sync { DaemonStatus.Network(interfaceName: currentInterface, priorityFailed: failed) }
    }

    private init() {
        let callback: SCDynamicStoreCallBack = { _, _, _ in
            NetworkReconciler.shared.reconcile()
        }
        let patterns = ["State:/Network/Interface/feth[0-9]+/IPv4", "State:/Network/Service/[^/]+/IPv4"]
        guard let store = SCDynamicStoreCreate(nil, "rerndisd-reconciler" as CFString, callback, nil),
              SCDynamicStoreSetNotificationKeys(store, ["State:/Network/Global/IPv4"] as CFArray, patterns as CFArray),
              SCDynamicStoreSetDispatchQueue(store, queue) else {
            DaemonLog.error(.net, "could not monitor IPv4 changes")
            return
        }
        self.store = store
    }

    func configure(_ value: DaemonConfiguration) {
        queue.sync {
            guard failed || configuration?.networkPriority != value.networkPriority
                || configuration?.preferredDevice != value.preferredDevice else { return }
            configuration = value
            reconcile()
        }
    }

    func activate(_ lease: ActiveLease) {
        queue.sync {
            leases.removeAll { $0.context.interfaceName == lease.context.interfaceName }
            leases.append(lease)
            reconcile()
        }
    }

    func deactivate(interfaceName: String) {
        queue.sync {
            leases.removeAll { $0.context.interfaceName == interfaceName }
            reconcile()
        }
    }

    /// IPMonitor elects the primary service and manages its route and DNS.
    /// Temporary keys disappear on daemon exit and never replace existing keys.
    private func applyRanks(_ desired: [String: String]) {
        failed = false
        guard let store else {
            failed = !desired.isEmpty
            return
        }
        for (id, rank) in ranks {
            let key = "State:/Network/Service/\(id)" as CFString
            let value = SCDynamicStoreCopyValue(store, key) as? [String: String]
            guard value == ["PrimaryRank": rank] else {
                ranks[id] = nil
                continue
            }
            guard desired[id] != rank else { continue }
            if !SCDynamicStoreRemoveValue(store, key) {
                failed = true
                continue
            }
            ranks[id] = nil
        }
        for (id, rank) in desired where ranks[id] == nil {
            let key = "State:/Network/Service/\(id)" as CFString
            if SCDynamicStoreAddTemporaryValue(store, key, ["PrimaryRank": rank] as CFDictionary) {
                ranks[id] = rank
            } else {
                failed = true
                DaemonLog.error(.net, "could not set \(id) primary rank to \(rank): \(SCError())")
            }
        }
    }

    // configd can release feth DHCP when another USB interface disappears.
    // Remove the old gateway before selecting a fallback, even if USB is still up.
    static func invalidateLostLeases(_ leases: inout [ActiveLease]) {
        leases.removeAll { lease in
            guard lease.currentAddress() != lease.address else { return false }
            lease.invalidated.yield()
            return true
        }
    }

    private func reconcile() {
        guard let configuration else { return }
        Self.invalidateLostLeases(&leases)
        let preference = UplinkPreference(configuration: configuration, leases: leases.map(\.context))
        applyRanks(preference.ranks)

        // On some systems a DHCP-only service is never elected. Only fill an
        // empty default route, and yield as soon as macOS elects a service.
        let primary = NetConfig.globalIPv4PrimaryService()
        let target = primary == nil ? preference.selected : nil
        var route = NetConfig.defaultRoute()
        if let previous = fallback, previous.serviceID != target?.serviceID || route?.interfaceName != previous.interfaceName {
            fallbackDNS = nil
            if primary != previous.serviceID, let router = previous.router,
               route?.interfaceName == previous.interfaceName, route?.gateway == router {
                NetConfig.deleteDefaultRoute(router: router)
                route = NetConfig.defaultRoute()
            }
            fallback = nil
        }
        currentInterface = route?.interfaceName
        guard let target, let router = target.router, fallback == nil, route == nil,
              NetConfig.addDefaultRoute(router: router) else { return }
        currentInterface = NetConfig.defaultRoute()?.interfaceName
        guard currentInterface == target.interfaceName else { return }
        fallback = target
        fallbackDNS = NetConfig.temporaryDNS(servers: target.dnsServers)
        DaemonLog.info(.net, "no primary uplink: default via \(target.interfaceName)")
    }
}
