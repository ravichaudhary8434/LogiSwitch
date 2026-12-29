#!/bin/zsh
# Builds LogiSwitch.app (Apple Silicon + Intel) into ./build and signs it.
#
# Signing: the first build creates a self-signed certificate on this Mac, kept in its own
# keychain (~/Library/Keychains/logiswitch-signing.keychain-db) protected by a password you
# choose. Every build is signed with it, so macOS sees updates as the same app and keeps the
# Input Monitoring permission. The keychain is unlocked only while signing and locked right
# after (and on sleep / after 5 minutes), so other software can't use the certificate to pass
# itself off as LogiSwitch and inherit that permission.
#
#   LOGISWITCH_ADHOC=1 ./build.sh   sign ad hoc instead (no password; re-grant Input Monitoring
#                                   after every build)
set -euo pipefail
cd "$(dirname "$0")"

SIGN_KC=~/Library/Keychains/logiswitch-signing.keychain-db
SIGN_ID="LogiSwitch Local Signing"
OPENSSL=/usr/bin/openssl   # macOS's own LibreSSL: its .p12 format is what `security import` reads

# Quote a value for `security -i`, which reads commands (and so passwords) from stdin,
# keeping them off every process's command line.
esc() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; print -r -- "\"$s\""; }

create_signing_identity() {
  echo
  echo "One-time setup: creating a code-signing certificate for LogiSwitch on this Mac."
  echo "Choose a password to protect it. You'll type it again whenever you update LogiSwitch."
  local pw pw2
  read -rs "pw?New signing password: "; echo
  read -rs "pw2?Type it again: "; echo
  if [[ -z $pw || $pw != "$pw2" ]]; then echo "The passwords were empty or didn't match." >&2; exit 1; fi
  unset pw2
  local tmp; tmp=$(mktemp -d)
  trap "rm -rf '$tmp'" EXIT
  local p12pass; p12pass=$($OPENSSL rand -hex 16)   # protects only the temporary .p12 file
  printf '%s\n' '[req]' 'distinguished_name=dn' 'prompt=no' 'x509_extensions=ext' \
    '[dn]' "CN=$SIGN_ID" \
    '[ext]' 'basicConstraints=critical,CA:false' 'keyUsage=critical,digitalSignature' \
    'extendedKeyUsage=critical,codeSigning' > "$tmp/cert.cnf"
  $OPENSSL req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
  $OPENSSL pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$SIGN_ID" \
    -out "$tmp/id.p12" -passout "pass:$p12pass"
  # create the keychain, lock it on sleep and after 5 minutes, import the certificate, and
  # let codesign use it without a further prompt
  { print -r -- "create-keychain -p $(esc "$pw") $(esc "$SIGN_KC")"
    print -r -- "set-keychain-settings -l -u -t 300 $(esc "$SIGN_KC")"
    print -r -- "import $(esc "$tmp/id.p12") -k $(esc "$SIGN_KC") -P $(esc "$p12pass") -T /usr/bin/codesign"
    print -r -- "set-key-partition-list -S apple-tool:,apple:,codesign: -s -k $(esc "$pw") $(esc "$SIGN_KC")"
  } | security -i >/dev/null
  unset pw
  rm -rf "$tmp"
  if ! security find-certificate -c "$SIGN_ID" "$SIGN_KC" >/dev/null 2>&1; then
    echo "Could not set up the signing certificate." >&2
    security delete-keychain "$SIGN_KC" 2>/dev/null; exit 1
  fi
  trap - EXIT
  touch build/.new-signing-identity   # tells install.sh to clear the old permission once
}

APP=build/LogiSwitch.app
rm -rf build && mkdir -p "$APP/Contents/MacOS"

for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos13" \
    Sources/main.swift -o "build/LogiSwitch-$arch"
done
lipo -create build/LogiSwitch-arm64 build/LogiSwitch-x86_64 -output "$APP/Contents/MacOS/LogiSwitch"
rm build/LogiSwitch-arm64 build/LogiSwitch-x86_64

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.logiswitch</string>
  <key>CFBundleName</key><string>LogiSwitch</string>
  <key>CFBundleExecutable</key><string>LogiSwitch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>LogiSwitch tells your other Mac when your mouse or keyboard switches, so the other one can follow. Local network only, nothing goes to the internet.</string>
</dict>
</plist>
PLIST

if [[ ${LOGISWITCH_ADHOC:-} == 1 ]]; then
  codesign --force --sign - "$APP"
else
  if [[ ! -f $SIGN_KC ]]; then
    create_signing_identity          # leaves the new keychain unlocked
  else
    echo "Password for the LogiSwitch signing keychain:"
    security unlock-keychain "$SIGN_KC"
  fi
  trap 'security lock-keychain "$SIGN_KC" 2>/dev/null' EXIT
  codesign --force --keychain "$SIGN_KC" --sign "$SIGN_ID" "$APP"
  security lock-keychain "$SIGN_KC"
fi
echo "Built $PWD/$APP"
