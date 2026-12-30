// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import ReRNDISShared
import Testing
@testable import ReRNDISApp

@Suite struct DeviceTrafficTests {
    @Test func notifiesOncePerOutcomeAfterChecking() throws {
        func sampleDevice(_ status: String?, phase: String = "up") throws -> DaemonStatus.Device {
            let field = status.map { #","internetStatus":"\#($0)""# } ?? ""
            let json = """
            {"id":"A","name":"Phone","phase":"\(phase)","macAddress":"","linkUp":true,"rxBytes":0,"txBytes":0\(field)}
            """
            return try JSONDecoder().decode(DaemonStatus.Device.self, from: Data(json.utf8))
        }
        var traffic = DeviceTraffic()
        var events: [Bool?] = []
        func sample(_ devices: [DaemonStatus.Device]) {
            _ = traffic.sample(devices) { events.append($0.connectionSucceeded) }
        }
        sample([])
        sample([try sampleDevice("checking")])
        sample([try sampleDevice("checking", phase: "initializing")])
        #expect(events.isEmpty)
        sample([try sampleDevice("failed")])
        sample([try sampleDevice("failed")])
        #expect(events == [false])
        sample([])
        sample([try sampleDevice("checking")])
        sample([try sampleDevice("reachable")])
        sample([try sampleDevice("reachable")])
        sample([])
        sample([try sampleDevice(nil)])
        sample([try sampleDevice(nil, phase: "failed")])
        #expect(events == [false, true, true, false])
    }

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

        let first = traffic.sample([initial], at: start, onResult: notify)
        #expect(first == nil)
        let rates = traffic.sample([other, next], at: start.addingTimeInterval(2), onResult: notify)
        #expect(rates == ["A": DeviceTraffic.Rate(rx: 50, tx: 0)])
        let idle = traffic.sample([next], at: start.addingTimeInterval(4), onResult: notify)
        #expect(idle == ["A": DeviceTraffic.Rate(rx: 0, tx: 0)])
        let quick = traffic.sample([next, other], at: start.addingTimeInterval(4.1), onResult: notify)
        #expect(quick == nil)
        #expect(connected == ["B", "B"])
    }
}
