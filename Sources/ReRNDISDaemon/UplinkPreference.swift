// SPDX-License-Identifier: GPL-2.0-or-later

import ReRNDISShared

/// Only devices with a usable lease participate. Keep the first ready device
/// until the user's preferred one is ready or the current device detaches.
struct UplinkPreference {
    let selected: NetworkReconciler.LeaseContext?
    let ranks: [String: String]

    init(configuration: DaemonConfiguration, leases: [NetworkReconciler.LeaseContext]) {
        let ready = leases.lazy.filter { $0.router != nil }
        selected = configuration.preferredDevice.flatMap { serial in
            ready.first { $0.serial == serial }
        } ?? ready.first

        switch configuration.networkPriority {
        case .automatic:
            ranks = [:]
        case .usbFirst:
            ranks = selected.map { [$0.serviceID: "First"] } ?? [:]
        case .usbBackup:
            ranks = Dictionary(uniqueKeysWithValues: ready.map { ($0.serviceID, "Last") })
        }
    }
}
