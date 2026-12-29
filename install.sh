#!/bin/zsh
# Copies LogiSwitch.app to ~/Applications, starts it at login, and launches it.
# First Mac:   ./install.sh          (creates a random pairing key and shows it once)
# Second Mac:  ./install.sh --join   (asks for that key; it is not echoed or saved in shell history)
# Undo with ./uninstall.sh
set -euo pipefail
cd "$(dirname "$0")"

NEW_KEY=""
if [[ ${1:-} == "--join" ]]; then
  read -rs "KEY?Pairing key from the other Mac: "; echo
  if [[ ! $KEY =~ '^[0-9a-fA-F]{32,}$' ]]; then
    echo "That does not look like a pairing key (32+ hex characters)." >&2; exit 1
  fi
  defaults write local.logiswitch pairKey -string "$KEY"
  unset KEY
elif [[ $# -ge 1 ]]; then
  echo "Usage: ./install.sh [--join]" >&2; exit 1
elif ! defaults read local.logiswitch pairKey >/dev/null 2>&1; then
  NEW_KEY=$(openssl rand -hex 16)
  defaults write local.logiswitch pairKey -string "$NEW_KEY"
fi

SRC=build/LogiSwitch.app
[[ -d $SRC ]] || ./build.sh

mkdir -p ~/Applications ~/Library/LaunchAgents
pkill -x LogiSwitch 2>/dev/null || true
rm -rf ~/Applications/LogiSwitch.app
cp -R "$SRC" ~/Applications/

PLIST=~/Library/LaunchAgents/local.logiswitch.plist
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>local.logiswitch</string>
  <key>ProgramArguments</key>
  <array><string>/usr/bin/open</string><string>-a</string><string>$HOME/Applications/LogiSwitch.app</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

echo "Installed. LogiSwitch is starting (look for ⇄ in the menu bar)."
echo "First run: allow it in Privacy & Security → Input Monitoring, then reopen it,"
echo "and allow Local Network when macOS asks."
if [[ -n $NEW_KEY ]]; then
  echo
  echo "New pairing key: $NEW_KEY"
  echo "On the other Mac run ./install.sh --join and paste it. Treat it like a password."
fi
