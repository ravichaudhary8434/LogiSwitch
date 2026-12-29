# LogiSwitch

**Use one Logitech mouse and keyboard with two Macs, and switch both with one key.**

Logitech multi-device mice usually have their channel button on the **bottom**, so switching means flipping the mouse over. LogiSwitch fixes that:

- Press your keyboard's own **Easy-Switch key** (for example F1 / F2) and the **mouse follows automatically**. Switch the mouse and the keyboard follows.
- Or press **⌥ + `** (Option + the key left of 1) to send both to the other Mac.

No Logitech software, no account, no internet. One small Swift file you can read in a few minutes.

> Not affiliated with or endorsed by Logitech. Logitech and Easy-Switch are trademarks of their owners.

---

## Contents

1. [Will it work with my devices?](#1-will-it-work-with-my-devices)
2. [Before you start](#2-before-you-start)
3. [Install on your first Mac](#3-install-on-your-first-mac)
4. [Install on your second Mac](#4-install-on-your-second-mac)
5. [Using it](#5-using-it)
6. [Troubleshooting](#6-troubleshooting)
7. [Security and privacy](#7-security-and-privacy)
8. [Settings](#8-settings)
9. [Uninstall](#9-uninstall)
10. [How it works](#10-how-it-works)

---

## 1. Will it work with my devices?

| Device | Status |
|---|---|
| Logitech Pebble Mouse 2 **M350s** | ✅ Tested |
| Logitech Pebble Keys 2 **K380s** | ✅ Tested |
| Other Logitech Bluetooth mice/keyboards with Easy-Switch | Likely. Check with the probe below |
| Devices connected through a Logitech USB receiver (Bolt / Unifying) | ❌ Not supported yet |

After installing (step 3) you can check any device without switching it:

```sh
~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch --probe
```

A supported device prints a line like `Pebble M350s: channel 2 -> 1`.

## 2. Before you start

You need:

- **Two Macs** running macOS 13 Ventura or later, on the **same Wi-Fi or network** (needed for the automatic follow).
- Your mouse and keyboard **paired to both Macs over Bluetooth**, using the **same channel numbers** on both devices:

  | | Mouse channel | Keyboard channel |
  |---|---|---|
  | Mac A | 1 | 1 |
  | Mac B | 2 | 2 |

  To pair a channel: select it on the device, hold the channel button about 3 seconds until the light blinks fast, then connect it from **System Settings → Bluetooth** on that Mac.
- **Apple's Command Line Tools** on each Mac (to build the app). If you're not sure, open Terminal and run:

  ```sh
  xcode-select --install
  ```

  If it says they are already installed, you are good.

## 3. Install on your first Mac

1. Open **Terminal** and run:

   ```sh
   git clone https://github.com/ravichaudhary8434/LogiSwitch.git
   cd LogiSwitch
   ./install.sh
   ```

2. At the end it prints a **pairing key**, a line like `New pairing key: 3f9c…`. **Copy it somewhere safe.** You need it for the second Mac. Treat it like a password.
3. macOS shows **"LogiSwitch needs Input Monitoring"**. Click **Open Settings** and switch **LogiSwitch** on.
4. Start it again:

   ```sh
   open ~/Applications/LogiSwitch.app
   ```

5. When macOS asks to let LogiSwitch **find devices on your local network**, click **Allow**. If the firewall asks about **incoming connections**, click **Allow** too.

You should now see **⇄** in the menu bar. LogiSwitch starts by itself when you log in.

## 4. Install on your second Mac

1. In Terminal:

   ```sh
   git clone https://github.com/ravichaudhary8434/LogiSwitch.git
   cd LogiSwitch
   ./install.sh --join
   ```

2. Paste the **pairing key** from the first Mac when asked. It isn't shown while you type, and it doesn't end up in your shell history.
3. Repeat steps 3 to 5 from above: allow **Input Monitoring**, reopen the app, allow **Local Network**.

> **Work laptop?** LogiSwitch needs Input Monitoring and local network access on it. Check your company's IT policy first.

## 5. Using it

| You want to… | Do this |
|---|---|
| Move keyboard **and** mouse to the other Mac | Press the keyboard's Easy-Switch key (e.g. **F1 / F2**). The mouse follows within a second or two. |
| Same, from the Mac you're on | Press **⌥ + `**, or click **⇄ → Switch to Other Mac** |
| Turn the automatic follow off or on | **⇄ → Keep Mouse + Keyboard Together** |
| See what happened | **⇄ → Show Log** |

Your devices' own buttons still work normally. LogiSwitch only adds to them.

## 6. Troubleshooting

| Problem | Fix |
|---|---|
| "LogiSwitch needs Input Monitoring" keeps appearing | System Settings → Privacy & Security → Input Monitoring: select LogiSwitch, remove it with **−**, then run `open ~/Applications/LogiSwitch.app` and allow it again. This is needed after every rebuild or update. |
| ⌥ + ` does nothing | Check that ⇄ is in the menu bar. If not, run `open ~/Applications/LogiSwitch.app`. Another app may already use ⌥ + `. |
| The mouse doesn't follow the keyboard | LogiSwitch must be running on **both** Macs, they must be on the **same network**, and both need **Local Network** allowed (System Settings → Privacy & Security → Local Network). Guest/office Wi-Fi and some VPNs block this. The shortcut still works. |
| Log says "wrong pairing key" | The Macs have different keys. Run `./install.sh --join` on the second Mac again with the first Mac's key. |
| Log says "no CHANGE_HOST support" | That device can't be switched by software. |
| A device went to the wrong Mac | Check both devices use the same channel numbers for the same Mac (see step 2). |

Log file: `~/Library/Logs/LogiSwitch.log`

## 7. Security and privacy

LogiSwitch was written to need as little access as possible. In plain terms:

- **Input Monitoring:** macOS requires this permission for *any* app that talks to a mouse or keyboard. LogiSwitch opens each device **only for the fraction of a second a switch takes**, then closes it. While it's open, everything except Logitech's control replies (HID++ report ID `0x11`) is **dropped unread**. Key presses and mouse movement are never stored, logged or sent anywhere.
- **What it sends to the devices:** only two kinds of command: "which channel are you on?" and "switch to channel N". N is always one of your two configured channels.
- **Network:** **local network only**. When a device connects, the Mac broadcasts one tiny message on the LAN: `which device` + `time` + a signature. No keystrokes, no personal data, nothing goes to the internet.
- **Signed messages:** every message is signed with your **pairing key** (128-bit random, HMAC-SHA256, checked in constant time). Unsigned or wrongly signed messages are ignored. Messages older than 30 seconds, or seen before, are rejected, so recorded messages can't be replayed.
- **Worst case if someone on your network had your key:** they could make your mouse and keyboard switch to your other Mac. That's annoying, but they **cannot** type, move the pointer or read anything.
- **Visible on your network:** other devices on the same Wi-Fi can see that a LogiSwitch message was sent and which device type connected (for example "product 0xB036"), but not its content.
- **Pairing key storage:** `~/Library/Preferences/local.logiswitch.plist`, readable only by your user. To make a new key, delete it (`defaults delete local.logiswitch pairKey`), then run `./install.sh` on one Mac and `./install.sh --join` on the other.
- **No third-party code:** only Apple's system frameworks. No dependencies, no downloads at runtime, no updates phoning home.
- **Gatekeeper is left on:** the installer builds the app on your Mac and does not bypass macOS's security checks.

Found a security problem? Please open an issue (or a private security advisory on GitHub) instead of posting details publicly.

## 8. Settings

```sh
# Which two channels to switch between (1-3, as shown on the device). Default 1 and 2.
defaults write local.logiswitch channelA -int 1
defaults write local.logiswitch channelB -int 2
```

Restart the app after changing settings: **⇄ → Quit LogiSwitch**, then `open ~/Applications/LogiSwitch.app`.

## 9. Uninstall

```sh
cd LogiSwitch
./uninstall.sh
defaults delete local.logiswitch   # removes settings and the pairing key
```

Then remove LogiSwitch from System Settings → Privacy & Security → **Input Monitoring** and **Local Network**.

## 10. How it works

- Logitech devices understand a control protocol called **HID++ 2.0**. One of its features, `CHANGE_HOST` (`0x1814`), does exactly what the channel button does. LogiSwitch sends that command over the existing Bluetooth connection.
- The keyboard's Easy-Switch keys are handled inside the keyboard's firmware and can't be intercepted by software. So for the automatic follow, LogiSwitch watches for a device **connecting**: when your keyboard arrives on Mac B, Mac B tells Mac A, and Mac A sends the mouse over.
- Disconnects are deliberately **not** used as a signal, because keyboards also disconnect when they go to sleep. That would make your mouse jump around.

Project layout:

```
Sources/main.swift   the whole app
build.sh             builds build/LogiSwitch.app
install.sh           installs to ~/Applications and starts it at login
uninstall.sh         removes it
```

**Known limitations:** USB receivers aren't supported. If a device wakes from sleep on one Mac while the other device is on the other Mac, the other device is brought over too (that's how the follow works).

## License

MIT
