#!/bin/zsh -f
# Builds LogiSwitch from source, installs it to ~/Applications, starts it at login, and launches it.
# First Mac:   ./install.sh          (creates a random pairing key and shows it once)
# Second Mac:  ./install.sh --join   (asks for that key; it is not echoed, not put on a
#                                     command line, and not saved in shell history)
# Updating:    git pull && ./install.sh   (always rebuilds, so you never reinstall an old build)
# Undo with ./uninstall.sh
# (-f: don't read your shell startup files, so they can't change what this script runs.)
set -euo pipefail
cd "$(dirname "$0")"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin   # only macOS's own tools

if [[ $# -gt 1 || ( $# -eq 1 && $1 != "--join" ) ]]; then
  echo "Usage: ./install.sh [--join]" >&2; exit 1
fi
if [[ ${1:-} == "--join" && ! -t 0 ]]; then
  echo "Run this in a Terminal window: it needs to ask you for the pairing key." >&2; exit 1
fi

./build.sh

APP=~/Applications/LogiSwitch.app
BIN=$APP/Contents/MacOS/LogiSwitch

# macOS ties Input Monitoring to the app's signing identity. If the new build's identity
# differs from the installed one (first install, new certificate, or switching between signed
# and ad-hoc builds), clear the old entry so macOS asks once, cleanly. Signed updates with the
# same certificate keep the permission.
identity() { codesign -d -r- "$1" 2>&1 | sed -n 's/^#* *designated => //p'; }
NEW_IDENTITY=$(identity build/LogiSwitch.app)
OLD_IDENTITY=""
[[ -d $APP ]] && OLD_IDENTITY=$(identity "$APP")
PERMISSION_RESET=0
if [[ -z $NEW_IDENTITY || $NEW_IDENTITY != "$OLD_IDENTITY" ]]; then
  tccutil reset ListenEvent local.logiswitch >/dev/null 2>&1 || true
  PERMISSION_RESET=1
fi

mkdir -p ~/Applications ~/Library/LaunchAgents
# Stopping LogiSwitch with pkill skips its normal quit in older versions, so first turn back on
# any screen it turned off (the new build reads the same saved state).
build/LogiSwitch.app/Contents/MacOS/LogiSwitch --screens-on >/dev/null 2>&1 || true
pkill -x LogiSwitch 2>/dev/null || true
rm -rf "$APP"
cp -R build/LogiSwitch.app ~/Applications/

# Pairing key: kept in a private file (~/Library/Application Support/LogiSwitch/pairing-key).
# It is handed to the app on stdin, never as an argument.
NEW_KEY=""
if [[ ${1:-} == "--join" ]]; then
  IFS= read -rs "KEY?Pairing key from the other Mac: "; echo
  print -rn -- "$KEY" | "$BIN" --set-key
  unset KEY
elif ! "$BIN" --has-key; then
  NEW_KEY=$("$BIN" --new-key)
fi

# Start at login. The path is XML-escaped in case the home folder name contains & or <.
PLIST=~/Library/LaunchAgents/local.logiswitch.plist
APP_XML=$(print -r -- "$APP" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>local.logiswitch</string>
  <key>ProgramArguments</key>
  <array><string>/usr/bin/open</string><string>-a</string><string>$APP_XML</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

echo
echo "Installed. LogiSwitch is starting (look for ⇄ in the menu bar)."
if (( PERMISSION_RESET )); then
  echo "Allow it in Privacy & Security → Input Monitoring when asked, then run:"
  echo "  open ~/Applications/LogiSwitch.app"
  echo "and allow Local Network when macOS asks."
else
  echo "Same signing certificate as before: your permissions were kept."
fi
if [[ -n $NEW_KEY ]]; then
  echo
  echo "New pairing key: $NEW_KEY"
  echo "On the other Mac run ./install.sh --join and paste it. Treat it like a password."
  echo "(Saved in ~/Library/Application Support/LogiSwitch/pairing-key if you need it again.)"
fi
