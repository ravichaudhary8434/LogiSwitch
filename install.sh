#!/bin/zsh
# Builds LogiSwitch from source, installs it to ~/Applications, starts it at login, and launches it.
# First Mac:   ./install.sh          (creates a random pairing key and shows it once)
# Second Mac:  ./install.sh --join   (asks for that key; it is not echoed, not put on a
#                                     command line, and not saved in shell history)
# Updating:    git pull && ./install.sh   (always rebuilds, so you never reinstall an old build)
# Undo with ./uninstall.sh
set -euo pipefail
cd "$(dirname "$0")"

if [[ $# -gt 1 || ( $# -eq 1 && $1 != "--join" ) ]]; then
  echo "Usage: ./install.sh [--join]" >&2; exit 1
fi

./build.sh

# First build with a new signing certificate: clear the permission granted to older builds,
# so macOS asks once, cleanly, for the signed app. Later updates keep the permission.
if [[ -f build/.new-signing-identity ]]; then
  tccutil reset ListenEvent local.logiswitch >/dev/null 2>&1 || true
  rm -f build/.new-signing-identity
fi

APP=~/Applications/LogiSwitch.app
BIN=$APP/Contents/MacOS/LogiSwitch
mkdir -p ~/Applications ~/Library/LaunchAgents
pkill -x LogiSwitch 2>/dev/null || true
rm -rf "$APP"
cp -R build/LogiSwitch.app ~/Applications/

# Pairing key: kept in your login Keychain. It is handed to the app on stdin, never as an argument.
NEW_KEY=""
if [[ ${1:-} == "--join" ]]; then
  read -rs "KEY?Pairing key from the other Mac: "; echo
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
echo "First run: allow it in Privacy & Security → Input Monitoring, then run:"
echo "  open ~/Applications/LogiSwitch.app"
echo "and allow Local Network when macOS asks."
if [[ -n $NEW_KEY ]]; then
  echo
  echo "New pairing key: $NEW_KEY"
  echo "On the other Mac run ./install.sh --join and paste it. Treat it like a password."
  echo "(Stored in your Keychain as \"LogiSwitch pairing key\" if you need it again.)"
fi
