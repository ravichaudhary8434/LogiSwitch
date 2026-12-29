# LogiSwitch

**Use one Logitech mouse and keyboard with two Macs, and switch both with one key.**

Logitech multi-device mice usually have their channel button on the **bottom**, so switching means flipping the mouse over. LogiSwitch fixes that:

- Press your keyboard's own **Easy-Switch key** (for example F1 / F2) and the **mouse follows automatically**. Switch the mouse and the keyboard follows.
- Or press **⌥ + `** (Option + the key left of 1) to send both to the other Mac.
- Optional: share **monitors** cabled to both Macs. **⌥ + 1** / **⌥ + 2** hand a monitor to the other Mac, and the Mac giving it up stops sending your pointer and windows there. See [Sharing monitors](#sharing-monitors-optional).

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

   The first time, it creates a **code-signing certificate** for LogiSwitch on your Mac and asks you to **choose a password** for it: typed twice this one time (once, then again to confirm). Any password works; 12+ characters is recommended. Pick something you'll remember, ideally saved in your password manager. You'll type it again on each update (and that's the only password LogiSwitch ever asks for). This is what lets macOS remember LogiSwitch's permission across updates. See [Security and privacy](#7-security-and-privacy).

2. At the end it prints a **pairing key**, a line like `New pairing key: 3f9c…`. You need it for the second Mac. Treat it like a password. It's also saved in `~/Library/Application Support/LogiSwitch/pairing-key`.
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

2. Choose a password for this Mac's signing certificate when asked (as on the first Mac), then paste the **pairing key** from the first Mac. It isn't shown while you type, and it doesn't end up in your shell history.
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

### Sharing monitors (optional)

If a monitor is cabled to **both** Macs, the Mac it isn't showing still thinks it's connected, so your pointer and windows disappear onto it. LogiSwitch can hand a monitor over properly: **⌥ + 1** for the first monitor, **⌥ + 2** for the second, and so on (or **⇄ → Give to Other Mac / Take Back**).

- **Give** (this Mac has it): the monitor switches to the other Mac, this Mac stops using it (as if it were unplugged), and the other Mac starts using it again with its windows where they were.
- **Take back** (this Mac gave it away): the reverse.
- A Mac's **last working screen is never turned off**, so a Mac with its lid closed can't end up with no screen. Its input still switches. LogiSwitch can only know about screens it handed over itself: if you switched a monitor to the other Mac with the monitor's own buttons, it still counts as working. Use the shortcuts, not the buttons.
- **Quitting** LogiSwitch turns every screen it turned off back on. That includes stopping it with `pkill`, updating with `install.sh`, uninstalling and logging out. If it crashes, it remembers them when it starts again, and the shortcut takes them back. To turn them back on from Terminal: `~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch --screens-on`. Over SSH, it has to run in your login session: `launchctl asuser $(id -u) ~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch --screens-on`.

How the monitor's **input** gets switched depends on the monitor:

| Monitor | How | Setup |
|---|---|---|
| Most monitors (DDC/CI) | Over the video cable | Input codes in `screens.json` |
| Samsung Smart Monitors (Tizen) | Remote-control key presses over your local network | Pair once, key presses in `screens.json` |
| Anything else | You press the monitor's input button; LogiSwitch still turns the screen off and on | Nothing |

**Set it up on each Mac** (the full step-by-step guide, with checks and tests, is in [docs/SCREENS-SETUP.md](docs/SCREENS-SETUP.md)):

1. See your monitors and what LogiSwitch can do with them:

   ```sh
   ~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch --list-screens
   ```

2. Create `~/Library/Application Support/LogiSwitch/screens.json`. List the monitors in the **same order on both Macs** (that order sets ⌥1, ⌥2…):

   ```json
   {
     "screens": [
       { "name": "Left", "vendor": 12462, "model": 26560,
         "ddc": { "thisMac": "0x31", "otherMac": "0x11" } },
       { "name": "Right", "vendor": 19501, "model": 57501,
         "samsungTV": { "host": "192.168.1.20",
                        "toOtherMac": ["KEY_SOURCE", "KEY_DOWN", "KEY_ENTER"],
                        "toThisMac":  ["KEY_SOURCE", "KEY_UP", "KEY_ENTER"] } }
     ]
   }
   ```

   - `vendor` / `model`: from `--list-screens`. Some monitors report a **different model number on each input** (for example one over HDMI and another over USB-C). Run `--list-screens` on both Macs. If the numbers differ, list both, in the same way on both Macs: `"model": [57501, 57504]`. Otherwise the Macs won't recognize each other's messages about that monitor.
   - `ddc`: the monitor's input codes for this Mac and the other Mac. `--list-screens` shows the current one. Common codes are `0x0f` DisplayPort, `0x11` HDMI 1, `0x12` HDMI 2, `0x1b` USB-C, but makers vary (some Lenovo monitors use `0x31` for USB-C). On the other Mac the two codes are swapped.
   - `samsungTV`: the monitor's IP address and the remote keys that switch it. Press **Source** on its remote to see its input panel. The current input starts highlighted, so the keys are relative to it: on the other Mac, `toOtherMac` and `toThisMac` are swapped. If the monitor's address changes later, LogiSwitch finds it again by itself (see below). A fixed address in your router still makes it faster.
   - Leave both out for a monitor whose input you'll switch by hand.

3. Samsung only: pair once on each Mac, then select **Allow** on the monitor within 30 seconds:

   ```sh
   ~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch --pair-samsung 192.168.1.20
   ```

4. Restart LogiSwitch (**⇄ → Quit LogiSwitch**, then `open ~/Applications/LogiSwitch.app`).

**Getting the Macs in step:** at first both Macs think they have every monitor. On the Mac that is *not* showing a monitor, use **⇄ → *monitor* → Turn Off Here Only** once. It turns the screen off without touching the monitor's input. After that, ⌥1 / ⌥2 keep both Macs in step.

> Samsung key presses are sent blind: LogiSwitch can't see the monitor's menus. If a menu or app is open on the monitor, or it was switched with its own buttons, the keys can land on the wrong tile. Close it with the remote and press the key again. For the same reason, use the monitor's buttons *or* LogiSwitch for a Samsung, not a mix.

**Updating:** in the LogiSwitch folder, run `git pull && ./install.sh` on each Mac. It always rebuilds from source and asks for your signing password once. Permissions are kept, and the installer tells you so.

## 6. Troubleshooting

| Problem | Fix |
|---|---|
| "LogiSwitch needs Input Monitoring" keeps appearing | System Settings → Privacy & Security → Input Monitoring: select LogiSwitch, remove it with **−**, then run `open ~/Applications/LogiSwitch.app` and allow it again. |
| Forgot (or mistyped) the signing password | Delete only the signing keychain, then reinstall: `security delete-keychain ~/Library/Keychains/logiswitch-signing.keychain-db && ./install.sh`. You'll choose a new password and allow Input Monitoring once more. Your pairing key is kept, so the other Mac keeps working. (Don't use `uninstall.sh` for this: it also deletes the pairing key.) |
| "The signing keychain has no usable certificate" | An earlier setup was interrupted. Run the `security delete-keychain …` command it prints, then `./install.sh` again. |
| No password prompt wanted | `LOGISWITCH_ADHOC=1 ./install.sh` skips the certificate, but then you must allow Input Monitoring again after every update. |
| ⌥ + ` does nothing | Check that ⇄ is in the menu bar. If not, run `open ~/Applications/LogiSwitch.app`. Another app may already use ⌥ + `. |
| The mouse doesn't follow the keyboard | LogiSwitch must be running on **both** Macs, they must be on the **same network**, and both need **Local Network** allowed (System Settings → Privacy & Security → Local Network). Guest/office Wi-Fi and some VPNs block this. The shortcut still works. |
| Log says "wrong pairing key" | The Macs have different keys. Run `./install.sh --join` on the second Mac again with the first Mac's key. |
| Log says "the Macs' clocks differ" | Turn on **Set time and date automatically** in System Settings → General → Date & Time on both Macs. |
| macOS asks if LogiSwitch may use "LogiSwitch pairing key" | Happens at most once, when updating from an older version: the key is moved out of the Keychain into a file. Enter your Mac password and click **Allow**. |
| Log says "no CHANGE_HOST support" | That device can't be switched by software. |
| A device went to the wrong Mac | Check both devices use the same channel numbers for the same Mac (see step 2). |
| ⌥1 / ⌥2 do nothing | Check `screens.json` (the log says if it's not valid) and restart LogiSwitch. Another app may already use the shortcut. |
| A screen stays off | **⇄ → Turn All Screens Back On Here**, or from Terminal: `~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch --screens-on`. |
| The monitor didn't change input | DDC: check the codes with `--list-screens`. Samsung: the log says if it couldn't connect or isn't paired; check its IP address and pair again. |
| Samsung opened the wrong thing | A menu was open, or it had been switched with its own buttons. Close it with the remote, pick the right input once, and use ⌥1 / ⌥2 from then on. |
| Log says the monitor's certificate changed | The monitor was reset or replaced, or something else is answering at that address. If it's your monitor, pair again with `--pair-samsung`. |

Log file: `~/Library/Logs/LogiSwitch.log`

## 7. Security and privacy

LogiSwitch was written to need as little access as possible. Here is exactly what it does, including the limits.

**Your input**
- **Input Monitoring** is required by macOS for *any* app that talks to a mouse or keyboard, and the permission itself would allow much more than LogiSwitch does. You're trusting the code here, not macOS, which is why it's one short file you can read.
- LogiSwitch opens a device **only while a switch runs** (normally well under a second, up to about 2 seconds if a device doesn't answer), then closes it. While it's open, macOS hands every report from the device to the app. Everything except Logitech's control replies (HID++ report ID `0x11`) is **dropped unread**, so key presses and mouse movement are never stored, logged or sent anywhere.
- **Commands sent to the devices:** three kinds only. "Do you support channel switching?", "which channel are you on?" and "switch to channel N". N is always one of your two configured channels, and only if the device has that channel.

**The network**
- **No internet.** Messages go out as broadcasts on the networks your Mac is connected to, and are accepted **only from senders on those same local networks**. Anything else is dropped before it is even checked.
- **What's sent:** when a device connects, the Mac broadcasts one short message (three copies, in case one is lost): `LGSW2`, a random one-time ID, the device's product number (for example `45110` for the M350s mouse), the time, and a signature. No keystrokes, names or personal data.
- **What others on the same Wi-Fi can see:** that a LogiSwitch message was sent, which Logitech model connected, and when (roughly when you're at your desk). The one-time ID changes with every message, so it can't be used to follow your laptop from one network to another. Messages are sent on whatever network you're on, including public Wi-Fi. Turn off **Keep Mouse + Keyboard Together** if you'd rather not broadcast there. Monitor messages are sent only when you press a monitor shortcut, whatever that setting is.
- **Signed messages:** each message is signed with your **pairing key** (128-bit random, HMAC-SHA256, checked in constant time). Messages without a valid signature are ignored.
- **No replays:** a message is accepted only if it's within 30 seconds of this Mac's clock, hasn't been seen before, and is **newer than the newest message ever accepted**. That last value is saved to disk, so a recorded message can't be replayed even after a restart.
- **Flood protection:** at most 50 packets a second are looked at, and warnings are logged at most once a minute. The log is capped at 512 KB, so junk traffic can't fill your disk.
- **Worst case if someone on your network had your key:** they could make your mouse and keyboard switch to your other Mac. If you share monitors, they could also turn a shared screen off or on, and switch a DDC monitor's input (never a Mac's last working screen). That's annoying, but they **cannot** type, move the pointer or read anything.

**Monitors (only if you set up `screens.json`)**
- **Turning a screen off** uses a private macOS function (`CGSConfigureDisplayEnabled`), the same one display utilities like BetterDisplay use. It lasts until LogiSwitch turns the screen back on, until you quit LogiSwitch, or until you log out. Apple could change it in a future macOS. LogiSwitch looks it up when it runs, so if it's missing only this feature stops working.
- **DDC** commands go over the video cable to the monitor only. LogiSwitch reads and sets the input source (`0x60`) and nothing else.
- **Samsung Smart Monitors:** LogiSwitch connects to the monitor at the address in `screens.json`, or where it last found it (see below), over TLS on your local network and never through a proxy. It sends only the `KEY_…` presses listed there. The monitor uses a self-signed certificate, so LogiSwitch saves its fingerprint when you pair (the pairing command prints it) and refuses to connect if it ever changes. **This trusts the first certificate it sees, so pair on a network you trust.** The monitor's token and that fingerprint are kept in `~/Library/Application Support/LogiSwitch/samsung-<address>.json`, readable only by you. The token is sent only after the certificate check passes. Anyone who had the token and was on your network could control that monitor as if they had its remote: inputs, apps, settings and power.
- **If the monitor's address changes**, LogiSwitch looks for it with a standard local discovery request (SSDP, multicast to `239.255.255.250:1900`). It only considers answers from your directly connected networks. It reads each answering device's public info page (`http://<address>:8001/api/v2/`, plain HTTP, no redirects, at most 64 KB and a few seconds), and tries those reporting the device ID saved at pairing (it's also read from that page, at pairing and after a successful switch). The ID is only a hint, since anyone can copy it. The pinned certificate is what decides, and the token goes only to the device that has it. The new address is saved in the same private file.
- **Saved state:** which screens are off (display numbers only) is kept in LogiSwitch's settings (`defaults read local.logiswitch screensOff`). Uninstalling deletes it.
- **Screen messages** between the Macs use the same signed, replay-protected broadcast as device messages: `LGSS2`, a random one-time ID, the monitor's vendor and model number, given or taken, the time and a signature. Someone on the same Wi-Fi can see that a monitor changed hands and which model it is.

**The pairing key**
- Stored in `~/Library/Application Support/LogiSwitch/pairing-key`, readable only by your user (folder `700`, file `600`). `install.sh --join` passes it to the app through a pipe, so it never appears on a command line or in shell history.
- Why a file and not the Keychain: Keychain items are tied to the exact app build, so every update brought back a login-password dialog. The trade-off is that other software running as you could read the key. The worst it could do with it is make your devices switch Macs: it can't type, move the pointer or read anything.

**The signing certificate**
- macOS ties permissions such as Input Monitoring to an app's code signature. Without a developer certificate, every rebuild looks like a new app and loses the permission. So `build.sh` creates a **self-signed certificate on your Mac** and signs every build with it, and macOS keeps the permission across updates. The certificate is made on your Mac and never uploaded anywhere. Like any keychain, its encrypted file is included in your backups (e.g. Time Machine).
- The app is signed with Apple's **hardened runtime**, so other software can't load its own code into LogiSwitch to borrow its permission or its pairing key.
- The certificate lives in **its own keychain** (`~/Library/Keychains/logiswitch-signing.keychain-db`), protected by your password (any length; 12+ characters recommended, since someone who copies the keychain file could try to guess a short one). The private key can't be exported, and it is never written to disk unencrypted, not even temporarily.
- The keychain is unlocked only for the signing step (well under a second) and locked again on every exit path, including Ctrl-C. It also locks on sleep and after 5 minutes. If setup is interrupted, it's undone automatically.
- `install.sh` compares the new build's signature with the installed one. If they differ (first install, new certificate, or switching to/from `LOGISWITCH_ADHOC=1`), it clears the old Input Monitoring entry so macOS asks once, cleanly.
- The certificate is valid for 10 years. After that, follow "Forgot the signing password" under Troubleshooting to make a new one.
- `./uninstall.sh` deletes it.

**What this does *not* protect against**
- Malware **already running under your user account** is out of scope, as for most apps you build yourself. Such software could edit the source or scripts before you build, show a fake password prompt, or use the certificate during the moment it's unlocked for signing. This design protects the certificate while it's stored on your Mac, and stops other software borrowing LogiSwitch's permission while it runs. It can't make a compromised account safe.
- The scripts run without your shell startup files and call macOS's tools by their full system paths, so a modified shell setup or a fake `security` tool earlier in your `PATH` can't take over the build.

**The code**
- **No third-party code:** only Apple's system frameworks. No dependencies, no downloads at runtime, no update checks.
- **You build it yourself:** `install.sh` always builds from the source you cloned and doesn't disable any macOS protections. A locally built app isn't checked by Gatekeeper, and the certificate is your own, not Apple-issued. The trust comes from the source being short and readable.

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
```

This removes the app, the login item, the pairing key, the signing certificate, settings, logs and the Input Monitoring entry. If LogiSwitch is listed under System Settings → Privacy & Security → **Local Network**, you can switch it off there too.

## 10. How it works

- Logitech devices understand a control protocol called **HID++ 2.0**. One of its features, `CHANGE_HOST` (`0x1814`), does exactly what the channel button does. LogiSwitch sends that command over the existing Bluetooth connection.
- The keyboard's Easy-Switch keys are handled inside the keyboard's firmware and can't be intercepted by software. So for the automatic follow, LogiSwitch watches for a device **connecting**: when your keyboard arrives on Mac B, Mac B tells Mac A, and Mac A sends the mouse over.
- Disconnects are deliberately **not** used as a signal, because keyboards also disconnect when they go to sleep. That would make your mouse jump around.
- Only one switch runs at a time. A second press, or a message arriving in the middle of a switch, is ignored, so devices can't bounce back or end up split.

Project layout:

```
Sources/main.swift   the whole app
build.sh             builds and signs build/LogiSwitch.app (creates the signing certificate once)
install.sh           builds, installs to ~/Applications, stores the pairing key, starts at login
docs/SCREENS-SETUP.md  step-by-step monitor sharing setup
uninstall.sh         removes the app, login item, pairing key, signing certificate, settings, logs and permission
```

- **Monitors:** a monitor switched to another input keeps the cable link alive, so macOS never sees it unplugged. LogiSwitch turns it off in software instead, matching each monitor by the vendor and model in its EDID. That means two identical monitors can't be told apart yet.

**Known limitations:** USB receivers aren't supported. DDC input switching needs Apple silicon. Two identical monitors (same vendor and model) can't both be shared. Monitor shortcuts are ⌥1…⌥9: on some keyboard layouts (German, French…) ⌥5 and up type brackets, so with 5+ monitors those keys are taken. If a device wakes from sleep on one Mac while the other device is on the other Mac, the other device is brought over too (that's how the follow works).

## License

MIT
