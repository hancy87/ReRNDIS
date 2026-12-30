// SPDX-License-Identifier: GPL-2.0-or-later
import Combine
import Foundation
import ReRNDISShared
import ServiceManagement
import UserNotifications

@MainActor
final class StatusModel: ObservableObject {
    @Published private(set) var status: DaemonStatus?
    @Published private(set) var reachable = false
    @Published private(set) var rates: [String: DeviceTraffic.Rate] = [:]
    @Published private(set) var configuration: DaemonConfiguration?
    @Published private(set) var benchmark: BenchmarkResult?
    @Published private(set) var benchmarkRunning = false
    @Published private(set) var benchmarkTarget: String?
    @Published var controlError: String?

    private var connection: NSXPCConnection?
    private var timer: Timer?
    private var traffic = DeviceTraffic()

    private static let activeInterval: TimeInterval = 2
    private static let idleInterval: TimeInterval = 30
    private static let idleNotifyInterval: TimeInterval = 10
    private static let notifyDefaultsKey = "notifyOnConnect"

    var notifiesOnConnect: Bool {
        get { UserDefaults.standard.bool(forKey: Self.notifyDefaultsKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.notifyDefaultsKey)
            if newValue {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }
            objectWillChange.send()
            restartTimer(interval: currentIdleInterval)
        }
    }

    private var currentIdleInterval: TimeInterval {
        notifiesOnConnect ? Self.idleNotifyInterval : Self.idleInterval
    }

    init() {
        setEnabled(true)
        fetchConfiguration()
        restartTimer(interval: currentIdleInterval)
    }

    func menuAppeared() {
        refresh()
        fetchConfiguration()
        restartTimer(interval: Self.activeInterval)
    }

    func menuDisappeared() {
        restartTimer(interval: currentIdleInterval)
    }

    private func restartTimer(interval: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func proxy() -> ReRNDISDaemonXPC? {
        if connection == nil {
            connection = ReRNDISXPCClient.makeConnection()
        }
        // The error block runs on an XPC queue: it must not inherit this
        // class's MainActor isolation or the runtime executor check traps.
        let proxyObject = connection?.remoteObjectProxyWithErrorHandler { @Sendable [weak self] _ in
            Task { @MainActor in
                self?.reachable = false
                self?.connection?.invalidate()
                self?.connection = nil
            }
        }
        return proxyObject as? ReRNDISDaemonXPC
    }

    func refresh() {
        proxy()?.fetchStatus { [weak self] data in
            Task { @MainActor in
                guard let self else { return }
                guard let data, let status = try? JSONDecoder().decode(DaemonStatus.self, from: data) else {
                    self.reachable = false
                    return
                }
                if !self.reachable { self.reachable = true }
                if let rates = self.traffic.sample(status.devices, onResult: self.notifyConnectionResult), rates != self.rates {
                    self.rates = rates
                }
                if self.status != status { self.status = status }
            }
        }
    }

    func setEnabled(_ enabled: Bool) {
        proxy()?.setEnabled(enabled) { [weak self] ok, error in
            Task { @MainActor in
                guard let self else { return }
                self.controlError = ok ? nil : (error ?? "")
                self.refresh()
            }
        }
    }

    func fetchConfiguration() {
        proxy()?.fetchConfiguration { [weak self] data in
            Task { @MainActor in
                guard let self, let data else { return }
                let config = try? JSONDecoder().decode(DaemonConfiguration.self, from: data)
                if self.configuration != config { self.configuration = config }
            }
        }
    }

    func applyConfiguration(_ transform: (inout DaemonConfiguration) -> Void) {
        guard var config = configuration else { return }
        transform(&config)
        config = config.clamped()
        configuration = config
        guard let payload = try? JSONEncoder().encode(config) else { return }
        proxy()?.applyConfiguration(payload) { [weak self] ok, error in
            Task { @MainActor in
                guard let self else { return }
                self.controlError = ok ? nil : (error ?? "")
                self.fetchConfiguration()
                self.refresh()
            }
        }
    }

    func setPreferred(_ serial: String?) {
        applyConfiguration { $0.preferredDevice = serial }
    }

    func runBenchmark(deviceID: String?, deviceName: String?) {
        guard !benchmarkRunning else { return }
        benchmarkRunning = true
        benchmark = nil
        benchmarkTarget = deviceName
        proxy()?.runBenchmark(deviceID: deviceID) { [weak self] data in
            Task { @MainActor in
                guard let self else { return }
                self.benchmarkRunning = false
                let decoded = data.flatMap { try? JSONDecoder().decode(BenchmarkResult.self, from: $0) }
                self.benchmark = decoded ?? .failure("")
            }
        }
    }

    func setAutoStart(_ enabled: Bool) {
        applyConfiguration { $0.autoStartsOnBoot = enabled }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            controlError = error.localizedDescription
        }
    }

    private func notifyConnectionResult(_ device: DaemonStatus.Device) {
        guard notifiesOnConnect, let succeeded = device.connectionSucceeded else { return }
        let content = UNMutableNotificationContent()
        content.title = L(succeeded ? .notifyConnectedTitle : .notifyFailedTitle)
        content.body = device.name
        let request = UNNotificationRequest(
            identifier: "connect-\(device.id)-\(Date().timeIntervalSince1970)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}

extension DaemonStatus.Device {
    var connectionSucceeded: Bool? {
        if phase == "failed" { return false }
        guard phase == "up", internetStatus != .checking else { return nil }
        return internetStatus != .failed
    }
}

struct DeviceTraffic {
    struct Rate: Equatable {
        let rx: Double
        let tx: Double
    }

    private typealias Sample = (rx: UInt64, tx: UInt64, succeeded: Bool?)
    private var last: (time: Date, counters: [String: Sample])?

    mutating func sample(
        _ devices: [DaemonStatus.Device],
        at now: Date = Date(),
        onResult: (DaemonStatus.Device) -> Void
    ) -> [String: Rate]? {
        let elapsed = last.map { now.timeIntervalSince($0.time) } ?? 0
        let measureRates = elapsed > 0.2
        var counters: [String: Sample] = [:]
        var rates: [String: Rate] = [:]
        for device in devices {
            let previous = last?.counters[device.id]
            let result = device.connectionSucceeded
            counters[device.id] = (device.rxBytes, device.txBytes, result ?? previous?.succeeded)
            if let result, result != previous?.succeeded, last != nil || !result {
                onResult(device)
            }
            guard let previous, measureRates else { continue }
            let rx = device.rxBytes >= previous.rx ? device.rxBytes - previous.rx : 0
            let tx = device.txBytes >= previous.tx ? device.txBytes - previous.tx : 0
            rates[device.id] = Rate(rx: Double(rx) / elapsed, tx: Double(tx) / elapsed)
        }
        last = (now, counters)
        return measureRates ? rates : nil
    }
}
