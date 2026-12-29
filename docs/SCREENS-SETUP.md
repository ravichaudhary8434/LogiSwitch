# Setting up monitor sharing: step by step

This is the exact procedure for setting up [monitor sharing](../README.md#sharing-monitors-optional) on a Mac. Follow it in order, on **each** Mac. It's written so that a person or an AI coding assistant can follow it without guessing.

> **For AI assistants following this guide:** run the commands yourself where you can, and ask the user only for what you can't see: what a monitor is showing, a press on the monitor's remote, or a value from the other Mac. Don't make up input codes or key presses. Every value comes from a step below. Stop and report if a check fails.

Words used below:
- **this Mac**: the Mac you're setting up now.
- **the other Mac**: the Mac that already works (or that you'll set up next).
- **`LS`**: short for `~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch`.

---

## 0. Before you start

- [ ] LogiSwitch is installed on this Mac and running (⇄ in the menu bar). If not, follow the [README](../README.md#3-install-on-your-first-mac) first (`./install.sh`, or `./install.sh --join` on the second Mac).
- [ ] It's the latest version: in the LogiSwitch folder, `git pull && ./install.sh`. This asks for this Mac's signing password, so the **user** has to run it in a Terminal window.
- [ ] Each monitor you want to share is cabled to **both** Macs.
- [ ] If the other Mac is already set up, have its settings file at hand. On the other Mac:

  ```sh
  cat ~/Library/Application\ Support/LogiSwitch/screens.json
  ```

## 1. List the monitors

Switch **every** monitor to **this Mac** using the monitor's own buttons. Then:

```sh
~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch --list-screens
```

For each monitor, write down its `vendor`, its `model`, and one of:
- **"DDC works. Showing input 0x…"**: that code is **this Mac's input code** on this monitor.
- **"No DDC reply"**: input switching over the cable isn't possible. Go to step 3 if it's a Samsung Smart Monitor. Otherwise this monitor gets no input switching (step 2c).

## 2. Write the settings file

The file is `~/Library/Application Support/LogiSwitch/screens.json`. Rules:

- List the monitors in the **same order as on the other Mac**. The order sets the shortcuts: first monitor ⌥1, second ⌥2.
- `vendor` and `model` come from step 1. **Compare them with the other Mac's file:** some monitors report a different model number on each input. If the model differs, write both numbers as a list on **both** Macs, for example `"model": [57501, 57504]`. The Macs name a monitor by its vendor and lowest model number in their messages, so if the lists differ they silently ignore each other's messages for that monitor.
- `name` is just a label. Use the same names as the other Mac.

### 2a. A monitor where DDC works

```json
{ "name": "Left", "vendor": 12462, "model": 26560,
  "ddc": { "thisMac": "<this Mac's code from step 1>", "otherMac": "<the other Mac's code>" } }
```

- **The other Mac's code:** if the other Mac is already set up, it's the `thisMac` value in *its* file for this monitor. The two Macs' files have `thisMac` and `otherMac` swapped. If not, switch the monitor to the other Mac with its buttons, run `LS --list-screens` on the other Mac, and use the code it shows.
- The two codes must be different. If they're the same, the monitor was showing the wrong Mac in step 1.

### 2b. A Samsung Smart Monitor

```json
{ "name": "Right", "vendor": 19501, "model": 57501,
  "samsungTV": { "host": "<monitor's IP address>",
                 "toOtherMac": ["KEY_SOURCE", "...", "KEY_ENTER"],
                 "toThisMac":  ["KEY_SOURCE", "...", "KEY_ENTER"] } }
```

- **`host`:** the same as in the other Mac's file. If it's not set up yet, find the address in the monitor's network settings or in your router. If the address changes later, LogiSwitch finds the monitor again by its device ID (saved when pairing), so `host` doesn't need editing. Reserving the address in the router is optional, but makes switching faster after a change.
- **The keys:** pressing **Source** on the remote opens an input panel with the **current input highlighted**. The keys go from there to the other input:
  - `toOtherMac`: from **this Mac's** input to the other Mac's input. For example, if the other Mac's input is the tile directly **above** this Mac's: `["KEY_SOURCE", "KEY_UP", "KEY_ENTER"]`.
  - `toThisMac`: the reverse, e.g. `["KEY_SOURCE", "KEY_DOWN", "KEY_ENTER"]`.
  - If the other Mac is already set up, take its file and **swap** `toOtherMac` and `toThisMac`.
  - If not, work them out with the user watching: press **Source** on the remote and note where each Mac's input tile sits. Don't add extra moves to "reset" the highlight first. Pressing Left or Up from an edge can jump somewhere unexpected.
- Only `KEY_` names in capitals are allowed: `KEY_SOURCE`, `KEY_UP`, `KEY_DOWN`, `KEY_LEFT`, `KEY_RIGHT`, `KEY_ENTER`, …

### 2c. Any other monitor

```json
{ "name": "Middle", "vendor": 1234, "model": 5678 }
```

LogiSwitch turns it off and on. You switch its input with its buttons.

### Example of a whole file

```json
{
  "screens": [
    { "name": "Left", "vendor": 12462, "model": 26560,
      "ddc": { "thisMac": "0x11", "otherMac": "0x31" } },
    { "name": "Right", "vendor": 19501, "model": 57501,
      "samsungTV": { "host": "192.168.1.20",
                     "toOtherMac": ["KEY_SOURCE", "KEY_UP", "KEY_ENTER"],
                     "toThisMac":  ["KEY_SOURCE", "KEY_DOWN", "KEY_ENTER"] } }
  ]
}
```

Save it and make it private:

```sh
chmod 600 ~/Library/Application\ Support/LogiSwitch/screens.json
```

Check it's valid JSON:

```sh
python3 -I -m json.tool ~/Library/Application\ Support/LogiSwitch/screens.json > /dev/null && echo valid
```

## 3. Pair with each Samsung Smart Monitor (skip if none)

The user needs the monitor's remote in hand: **Allow** must be selected on the monitor within about 30 seconds.

```sh
~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch --pair-samsung <monitor's IP address>
```

- **Expected:** `Paired. Saved to …/samsung-<address>.json`, the monitor's certificate fingerprint, and `If its address changes, LogiSwitch will find it again…`.
- Pair on your own trusted network: LogiSwitch trusts the certificate it sees now and refuses any other one later.
- **"Pairing failed":** check the address and that the monitor is on, and that this Mac is on the same network. Then run it again and press Allow faster.
- Each Mac pairs separately. Pairing one Mac doesn't pair the other.

## 4. Restart LogiSwitch

```sh
pkill -x LogiSwitch; sleep 1; open ~/Applications/LogiSwitch.app
```

If macOS asks about **Local Network**, click **Allow**.

## 5. Check

```sh
grep -E "Screens:|Shortcut|screens.json" ~/Library/Logs/LogiSwitch.log | tail -5
```

- [ ] A line `Screens: ⌥1 …, ⌥2 …` lists every monitor in the right order.
- [ ] `Shortcut ⌥1 registered` (and ⌥2…) appear. "registration failed" means another app uses that shortcut.
- [ ] No line saying `screens.json is not valid` or `… skipped`.

## 6. Get the two Macs in step (once)

At first, each Mac thinks it has every monitor. For each monitor, on the Mac that is **not** showing it:

**⇄ → *monitor name* → Turn Off Here Only**

That turns the screen off on that Mac without touching the monitor's input. From then on, ⌥1 / ⌥2 keep both Macs in step.

## 7. Test (with the user watching)

Use one monitor at a time. Before each test, the monitor shows the Mac you're pressing the key on, and no menu is open on it.

1. Press **⌥1** on the Mac showing monitor 1.
   - [ ] The monitor switches to the other Mac.
   - [ ] This Mac stops using it: windows move to its other screen and the pointer can't go onto it. If it's this Mac's last screen, it stays on here. That's by design.
   - [ ] The other Mac starts using it.
2. Press **⌥1** again on the same Mac.
   - [ ] The monitor comes back, input included.
3. Repeat with **⌥2**, and from the other Mac.

After each step, the log shows what happened:

```sh
tail -8 ~/Library/Logs/LogiSwitch.log
```

| Log line | Meaning |
|---|---|
| `input -> 0x.. sent` | DDC input switch sent |
| `input keys sent` | Samsung key presses sent |
| `input keys failed` / `could not connect` | Samsung not reachable: wrong address, not paired, or Local Network not allowed |
| `not paired, run LogiSwitch --pair-samsung …` | Do step 3 |
| `not at …, looking for it on the network` then `found at …` | The monitor's address changed and it was found again. Nothing to do. |
| `not found on the network` | The monitor is off, on another network, or blocks discovery. Check its address and pair again. |
| `no DDC connection found` | DDC isn't available for this monitor on this Mac (for example over some HDMI adapters). Remove its `ddc` block and use the monitor's button. |
| `kept on here, it's this Mac's only working screen` | Expected when it's the last screen |
| `the other Mac took it` / `gave it back` | The other Mac's messages are arriving |
| `announced screen 4c2de09d …` on one Mac, but the other Mac's own lines for that monitor show a different 8-digit label | The monitor reports different model numbers on each input. List both in `model` on both Macs (step 2). |
| `announced screen … given` with nothing on the other Mac | The Macs can't reach each other: same network? Local Network allowed on both? Same pairing key? |

If a Samsung opens the wrong thing, a menu was probably open or the monitor had been switched with its own buttons. Close it with the remote, choose the right input, and continue.

## If something goes wrong

- Turn every screen back on: **⇄ → Turn All Screens Back On Here**, or `LS --screens-on`. Over SSH: `launchctl asuser $(id -u) LS --screens-on`, with `LS` spelled out in full.
- Turn the feature off: **first** turn every screen back on (above), then delete `screens.json` and restart LogiSwitch (step 4).
