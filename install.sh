#!/bin/zsh
# Copies LogiSwitch.app to ~/Applications, starts it at login, and launches it.
# First Mac:   ./install.sh            (creates a pairing key and prints it)
# Second Mac:  ./install.sh <key>      (same key, so the two Macs trust each other)
# Undo with ./uninstall.sh
set -euo pipefail
cd "$(dirname "$0")"

if [[ $# -ge 1 ]]; then
  defaults write local.logiswitch pairKey -string "$1"
elif ! defaults read local.logiswitch pairKey >/dev/null 2>&1; then
  defaults write local.logiswitch pairKey -string "$(openssl rand -hex 16)"
fi
PAIR_KEY=$(defaults read local.logiswitch pairKey)

SRC=build/LogiSwitch.app
[[ -d $SRC ]] || ./build.sh

mkdir -p ~/Applications ~/Library/LaunchAgents
pkill -x LogiSwitch 2>/dev/null || true
rm -rf ~/Applications/LogiSwitch.app
cp -R "$SRC" ~/Applications/
xattr -dr com.apple.quarantine ~/Applications/LogiSwitch.app 2>/dev/null || true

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
echo
echo "Pairing key (use it on the other Mac):  ./install.sh $PAIR_KEY"
