// SPDX-License-Identifier: GPL-2.0-or-later
// Installing the daemon needs root. The app never sees the password: it hands
// the script to osascript's `with administrator privileges`, and macOS itself
// runs the authentication panel.

import Foundation

@MainActor
final class InstallerService: ObservableObject {
    enum State: Equatable {
        case missing
        case installed
        case working
    }

    @Published private(set) var state: State = .missing
    @Published var failure: String?

    private static let label = "be.zvz.rerndis.daemon"
    private static let plistPath = "/Library/LaunchDaemons/\(label).plist"
    private let queue = DispatchQueue(label: "be.zvz.rerndis.installer")

    /// Payload the bundle carries: daemon, CLI, plist, and the shell scripts.
    private let payload = Bundle.main.resourceURL?.appendingPathComponent("Payload", isDirectory: true)

    private(set) lazy var canInstall: Bool = {
        guard let payload else { return false }
        return FileManager.default.fileExists(atPath: payload.appendingPathComponent("install.sh").path)
    }()

    func refresh() {
        guard state != .working else { return }
        let current: State = FileManager.default.fileExists(atPath: Self.plistPath) ? .installed : .missing
        if current != state { state = current }
    }

    func install() {
        guard let payload else { return }
        run(script: "'\(payload.appendingPathComponent("install.sh").path)'")
    }

    func uninstall() {
        guard let payload else { return }
        run(script: "'\(payload.appendingPathComponent("uninstall.sh").path)'")
    }

    private func run(script: String) {
        state = .working
        failure = nil
        queue.async { [weak self] in
            let source = "do shell script \"\(script)\" with administrator privileges"
            var errorInfo: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&errorInfo)
            // -128 is the user dismissing the authentication panel.
            let cancelled = (errorInfo?["NSAppleScriptErrorNumber"] as? Int) == -128
            let message = cancelled ? nil : errorInfo?["NSAppleScriptErrorMessage"] as? String
            Task { @MainActor in
                guard let self else { return }
                self.state = .missing
                self.refresh()
                self.failure = message
            }
        }
    }
}
