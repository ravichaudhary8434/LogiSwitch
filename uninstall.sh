#!/bin/zsh
# Removes LogiSwitch from this Mac: app, login item, pairing key, settings and logs.
PLIST=~/Library/LaunchAgents/local.logiswitch.plist
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null
rm -f "$PLIST"
pkill -x LogiSwitch 2>/dev/null
rm -rf ~/Applications/LogiSwitch.app
security delete-generic-password -s local.logiswitch -a pairKey >/dev/null 2>&1
defaults delete local.logiswitch 2>/dev/null
rm -f ~/Library/Logs/LogiSwitch.log ~/Library/Logs/LogiSwitch.log.old
security delete-keychain ~/Library/Keychains/logiswitch-signing.keychain-db 2>/dev/null
tccutil reset ListenEvent local.logiswitch >/dev/null 2>&1
echo "LogiSwitch removed (app, login item, pairing key, signing certificate, settings, logs)."
echo "Also remove it from System Settings → Privacy & Security → Local Network if it is listed."
