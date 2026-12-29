# LogiSwitch

Switch a Logitech multi-device mouse and keyboard between two Macs with **one shortcut**, and keep them **in sync**: press the keyboard's Easy-Switch key and the mouse follows (and vice versa). No more turning the mouse upside down to reach its channel button.

- Talks to the devices directly over Bluetooth using Logitech's HID++ 2.0 protocol (`CHANGE_HOST`, feature `0x1814`).
- No Logitech software, no account, no internet. Sync uses a signed UDP broadcast on your **local network** only.
- One small Swift file, a menu-bar app (⇄), easy to audit.

> Not affiliated with or endorsed by Logitech. "Logitech" and "Easy-Switch" are trademarks of their owners.

## Tested with

| Device | Product ID | Works |
|---|---|---|
| Pebble Mouse 2 M350s | `0xB036` | ✅ |
| Pebble Keys 2 K380s | `0xB377` | ✅ |

Other Logitech Bluetooth devices that support `CHANGE_HOST` should work too. Logitech USB receivers (Bolt/Unifying) are not supported yet.

## How it works

- **Shortcut ⌃⌥⌘S** (or ⇄ → *Switch to Other Mac*): for every connected Logitech device, read its current channel and send it to the other one of the pair (default **1 ↔ 2**).
- **Sync**: the keyboard's Easy-Switch keys are handled in its firmware and can't be intercepted by software. So when a Logitech device *connects* to a Mac, that Mac broadcasts a short message on the LAN; the Mac still holding the other device sends it over too. Disconnects are deliberately *not* used as the signal, because the keyboard also disconnects when it goes to sleep.
- Messages are authenticated with HMAC-SHA256 using a pairing key shared by your two Macs, and rejected if older than 30 seconds.

## Requirements

- Two Macs on macOS 13 or later, on the same Wi-Fi/LAN (for sync).
- Your mouse and keyboard paired to both Macs on the same channels on each device, e.g. channel 1 = Mac A, channel 2 = Mac B.
- To build: Xcode Command Line Tools (`xcode-select --install`). Only needed on the Mac you build on.

## Install

On the **first Mac**:

```sh
git clone https://github.com/ravichaudhary8434/LogiSwitch.git
cd LogiSwitch
./install.sh            # builds, installs to ~/Applications, starts at login, prints a pairing key
```

Copy the folder (including `build/`) to the **second Mac**, then run it there with the same key:

```sh
./install.sh <pairing-key>
```

On each Mac, allow:

1. **Input Monitoring** (System Settings → Privacy & Security). macOS requires it to open a mouse or keyboard device. LogiSwitch only sends the channel-switch command and listens for replies on Logitech's vendor channel; it does not read your keystrokes.
2. **Local Network** when asked (for sync). Allow incoming connections if the macOS firewall asks.

Then reopen it: `open ~/Applications/LogiSwitch.app`.

## Settings

```sh
# Channels to toggle between (1-3, as shown on the device)
defaults write local.logiswitch channelA -int 1
defaults write local.logiswitch channelB -int 2
```

Sync can be turned off from the ⇄ menu (*Keep Mouse + Keyboard Together*).

Log: `~/Library/Logs/LogiSwitch.log` (⇄ → *Show Log*).

## Uninstall

```sh
./uninstall.sh
```

Then remove LogiSwitch from Privacy & Security → Input Monitoring.

## Limitations

- Sync needs LogiSwitch running on both Macs and the Macs able to reach each other on the LAN. Guest/office Wi-Fi with client isolation, or some VPNs, block it.
- If a device wakes from sleep on a Mac while the other device is on the other Mac, the other device is brought over (that's the point of sync, but worth knowing).
- The app is ad-hoc signed. After rebuilding you may need to re-grant Input Monitoring.

## License

MIT
