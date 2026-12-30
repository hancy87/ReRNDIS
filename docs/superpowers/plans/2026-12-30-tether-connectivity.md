# USB connectivity implementation plan

> **For agentic workers** Use superpowers:executing-plans or superpowers:subagent-driven-development. Track steps with checkboxes.

**Goal** Check each tether and recover once before notifying the user.

**Architecture** Keep recovery in the cancellable per-device setup task. Report final failure in the status snapshot consumed by the menu app.

**Tech stack** Swift 6, Darwin sockets, Swift Testing, UserNotifications on macOS 15+.

**Spec** [Connectivity design](../specs/2026-12-30-tether-connectivity-design.md)

## Global constraints

Use the existing USB claim and network priority policy. Preserve local access after a failed recheck and keep existing XPC payloads readable.

## Review focus

Check interface binding, cancellation during the five seconds, retry exhaustion, duplicate alerts and legacy status decoding.

### Task 1: Check and recover

- [x] Add `Tests/ReRNDISDaemonTests/ConnectivityTests.swift`. Verify invalid interface rejection, successful TCP over loopback, and recovery decisions including cancellation.
- [x] Run `swift test --filter ConnectivityTests` and verify missing behavior.
- [x] Add `Sources/ReRNDISDaemon/Connectivity.swift` with a bounded TCP probe and a per-session retry decision. Expect `delay == .seconds(5)` once, then no reconnect.
- [x] Wire `FethBackend.swift`, `NICBackend.swift` and `DeviceSession.swift` in that directory to check after lease activation and restart the failed device only. Repeat the filtered tests.

### Task 2: Report final failure

- [x] Extend `Tests/ReRNDISAppTests/DeviceTrafficTests.swift` to expect one failure event across repeated samples and no failure on legacy data. Verify a failing run with `swift test --filter DeviceTrafficTests`.
- [x] Pass optional failure status through `Sources/ReRNDISDaemon/XPCServer.swift` and `Sources/ReRNDISShared/ReRNDISXPC.swift`.
- [x] Update `Sources/ReRNDISApp/{StatusModel,MenuView,Localization}.swift` and all four `Resources/*.lproj/Localizable.strings` files. Use the existing notification setting and show a warning in the menu.
- [x] Document behavior in `README.md`. Run `swift test` with Xcode and `git diff --check`. Expect no failures.
