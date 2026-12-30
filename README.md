# ReRNDIS

Userspace RNDIS (USB tethering) driver for modern macOS on Apple Silicon.

Replaces the old HoRNDIS kext.
(no SIP changes required)

## Compatibility

- Android phones (USB tethering)
- Embedded Linux boards (Raspberry Pi, BeagleBone, f_rndis)
- macOS 15+ (Apple Silicon or Intel)
- Xcode Command Line Tools installed

## Download

You can check out the [latest release](https://github.com/JellyBrick/ReRNDIS/releases/latest) to quickly find the
latest version.

If you install the app manually and get an error "is damaged and can’t be opened." when launching the app, run the following in the Terminal:

```bash
/usr/bin/xattr -cr /Applications/ReRNDIS.app
```

## Quick Start (build)

Build and install the daemon:

```sh
make build
sudo make install
```

Optionally build the menu bar app:

```sh
make app
```

Once installed:
1. Connect your device via USB and enable **USB Tethering**.
2. The network interface will configure automatically within a few seconds. Note: It will not appear in **System Settings > Network**, but `ifconfig` and internet routing will work normally.

Check connection status:

```sh
rerndisctl status
```

## Internet check and recovery

After DHCP setup, the daemon tries TCP port 443 on 1.1.1.1 and then 8.8.8.8 through the USB interface.
Either connection is enough. Each attempt times out after two seconds. The check sends no HTTP requests.
If both fail, the daemon waits five seconds, resets that device's RNDIS connection and starts DHCP again.
Disconnecting the device or disabling tethering cancels the pending retry.

The daemon retries once per device session. If the second check fails, it logs the failure and keeps the
local link available. Networks blocking both addresses can trigger this warning even if other sites work.
The device row shows the result. Enable **Notify on connection success or failure** in the menu and
allow macOS notifications to receive alerts.

## Network priority

With USB tethering enabled, open the ReRNDIS menu and choose **Network priority**.
If the menu offers a driver update, install it first. Updating briefly interrupts tethering.

- **Automatic** keeps the macOS service order and uses USB when there is no other IPv4 default route.
- **Prefer USB** gives the preferred USB device first priority once it has a DHCP router. Click a device in the list to select it.
- **USB as backup** gives USB devices last priority, so another available connection takes precedence.

**Current IPv4 route** shows the default interface, even when it differs from the requested priority.
The route display is independent of the per-device internet check. The daemon saves your choice and removes temporary priorities on disconnect.

## Uninstall

```sh
sudo make uninstall
```

## Troubleshooting

If you encounter issues, run the daemon manually in debug mode to check logs:

```sh
RERNDIS_DEBUG=1 .build/debug/ReRNDISDaemon run
```

## License

GPL-2.0-or-later
