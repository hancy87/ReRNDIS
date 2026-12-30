# USB tether connectivity and recovery

A USB link can be up while the phone has no working uplink. Check internet access through that device once DHCP and route setup finish. Keep network priority and other devices unchanged.

## Approaches

A system-wide check can succeed over Wi-Fi. Bind TCP to the tether interface instead. Try 1.1.1.1 and 8.8.8.8 on port 443 with a short timeout and accept either connection. This tests IPv4 TCP reachability and does not exercise DNS or HTTP.

The user chose one reconnect per attachment because repeated resets interrupt local-only devices. After failure, wait five seconds, then reset and reinitialize RNDIS and start DHCP again. Cancel on removal or disable. A second failure leaves the local link available and logs the outcome. Keep existing DHCP lease recovery.

## Failure feedback

Show the failed check in the device row and send one macOS notification with the device name through the app's existing notification preference. Avoid a success alert for a failed device. Keep older daemon payloads readable and preserve the meaning of USB link state.
