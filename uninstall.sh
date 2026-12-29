#!/bin/zsh
# Removes LogiSwitch from this Mac.
PLIST=~/Library/LaunchAgents/local.logiswitch.plist
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null
rm -f "$PLIST"
pkill -x LogiSwitch 2>/dev/null
rm -rf ~/Applications/LogiSwitch.app
echo "LogiSwitch removed. Also turn it off/remove it in Privacy & Security → Input Monitoring."
