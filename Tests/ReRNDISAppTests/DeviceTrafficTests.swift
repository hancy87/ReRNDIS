// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import ReRNDISShared
import Testing
@testable import ReRNDISApp

@Suite struct DeviceTrafficTests {
    private func device(_ id: String, rx: UInt64 = 0, tx: UInt64 = 0) -> DaemonStatus.Device {
        DaemonStatus.Device(id: id, name: id, phase: "up", macAddress: "", linkUp: true,
                            interfaceName: nil, rxBytes: rx, txBytes: tx)
    }

    @Test func countsByDeviceAndClearsIdleRates() {
        var traffic = DeviceTraffic()
        let start = Date()
        let initial = device("A", rx: 100, tx: 80)
        let next = device("A", rx: 200, tx: 10)
        let other = device("B")
        var connected: [String] = []
        func notify(_ device: DaemonStatus.Device) { connected.append(device.id) }

        let first = traffic.sample([initial], at: start, onConnect: notify)
        #expect(first == nil)
        let rates = traffic.sample([other, next], at: start.addingTimeInterval(2), onConnect: notify)
        #expect(rates == ["A": DeviceTraffic.Rate(rx: 50, tx: 0)])
        let idle = traffic.sample([next], at: start.addingTimeInterval(4), onConnect: notify)
        #expect(idle == ["A": DeviceTraffic.Rate(rx: 0, tx: 0)])
        let quick = traffic.sample([next, other], at: start.addingTimeInterval(4.1), onConnect: notify)
        #expect(quick == nil)
        #expect(connected == ["B", "B"])
    }
}
