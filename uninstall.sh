#!/bin/zsh -f
# Removes LogiSwitch from this Mac: app, login item, pairing key, signing certificate,
# settings, logs and its Input Monitoring entry.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin   # only macOS's own tools
PLIST=~/Library/LaunchAgents/local.logiswitch.plist
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null
# Turn back on any monitor LogiSwitch turned off, before the app and its settings go.
~/Applications/LogiSwitch.app/Contents/MacOS/LogiSwitch --screens-on >/dev/null 2>&1
rm -f "$PLIST"
pkill -x LogiSwitch 2>/dev/null
rm -rf ~/Applications/LogiSwitch.app
security delete-generic-password -s local.logiswitch -a pairKey >/dev/null 2>&1
rm -rf ~/Library/Application\ Support/LogiSwitch
security delete-keychain ~/Library/Keychains/logiswitch-signing.keychain-db 2>/dev/null
defaults delete local.logiswitch 2>/dev/null
rm -f ~/Library/Logs/LogiSwitch.log ~/Library/Logs/LogiSwitch.log.old
tccutil reset ListenEvent local.logiswitch >/dev/null 2>&1
echo "LogiSwitch removed: app, login item, pairing key, signing certificate, settings, logs,"
echo "and its Input Monitoring entry. If it is listed under Privacy & Security → Local Network,"
echo "you can switch it off there too."
