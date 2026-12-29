#!/bin/zsh -f
# Builds LogiSwitch.app (Apple Silicon + Intel) into ./build and signs it.
# (-f: don't read your shell startup files, so they can't change what this script runs.)
#
# Signing: the first build creates a self-signed certificate on this Mac, kept in its own
# keychain (~/Library/Keychains/logiswitch-signing.keychain-db) protected by a password you
# choose. Every build is signed with it, so macOS sees updates as the same app and keeps the
# Input Monitoring permission. The app is signed with the hardened runtime, so other software
# can't load its own code into LogiSwitch to borrow that permission.
#
# The keychain is unlocked only for the codesign step and locked again on every exit path
# (including Ctrl-C), and it also locks on sleep and after 5 minutes. This protects the key
# at rest; it can't stop malware already running as you (see README, Security and privacy).
#
#   LOGISWITCH_ADHOC=1 ./build.sh   sign ad hoc instead (no password; re-grant Input Monitoring
#                                   after every build)
set -euo pipefail
cd "$(dirname "$0")"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin   # only macOS's own tools

APP=build/LogiSwitch.app
SIGN_KC=~/Library/Keychains/logiswitch-signing.keychain-db
SIGN_ID="LogiSwitch Local Signing"
CODESIGN_FLAGS=(--force --options runtime --timestamp=none)
SUGGESTED_PASSWORD=12   # shorter is allowed, with a warning

# --- cleanup on every exit path, including Ctrl-C ---------------------------------------
TMP_DIR=""
SETUP_IN_PROGRESS=0   # a half-built signing keychain is deleted, so the next run starts clean
KC_UNLOCKED=0
cleanup() {
  if [[ -n $TMP_DIR ]]; then rm -rf "$TMP_DIR"; TMP_DIR=""; fi
  if (( SETUP_IN_PROGRESS )); then
    security delete-keychain "$SIGN_KC" 2>/dev/null || true
    echo "Signing setup did not finish and was undone. Run the command again." >&2
  elif (( KC_UNLOCKED )); then
    security lock-keychain "$SIGN_KC" 2>/dev/null || true
  fi
  SETUP_IN_PROGRESS=0; KC_UNLOCKED=0
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

# Quote a value for `security -i`, which reads commands (and so passwords) from stdin,
# keeping them off every process's command line.
esc() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; print -r -- "\"$s\""; }

# Runs `security -i` commands from stdin; fails if security printed any error.
security_batch() {
  local errors
  errors=$(security -i 2>&1 >/dev/null) || true
  if [[ -n $errors ]]; then print -r -- "$errors" >&2; return 1; fi
}

need_terminal() {
  [[ -t 0 ]] || { echo "Run this in a Terminal window: it needs to ask you for a password." >&2; exit 1; }
}

# --- build -------------------------------------------------------------------------------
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
  <key>NSLocalNetworkUsageDescription</key><string>LogiSwitch tells your other Mac when your mouse, keyboard or a monitor switches, and can switch a Samsung Smart Monitor's input. Local network only, nothing goes to the internet.</string>
</dict>
</plist>
PLIST

# --- signing -----------------------------------------------------------------------------
create_signing_identity() {
  need_terminal
  echo
  echo "One-time setup: creating a code-signing certificate for LogiSwitch on this Mac."
  echo "Choose a password to protect it."
  echo "You'll type it again whenever you update LogiSwitch."
  # Asked twice here (to catch typos you can't see); later updates ask once.
  local pw="" pw2="" try matched=0
  for try in 1 2 3; do
    IFS= read -rs "pw?New signing password (hidden as you type): "; echo
    IFS= read -rs "pw2?Type it again: "; echo
    if [[ $pw == "$pw2" ]]; then matched=1; break; fi
    echo "They didn't match."
  done
  unset pw2
  if (( ! matched )); then echo "No password set." >&2; exit 1; fi
  if (( ${#pw} < SUGGESTED_PASSWORD )); then
    echo "Note: passwords under $SUGGESTED_PASSWORD characters are easier to guess if someone copies the keychain file."
  fi

  # The private key is never written unencrypted: openssl encrypts it with a random one-time
  # password that is handed over through pipes (fd:3 / fd:4), never on a command line.
  TMP_DIR=$(mktemp -d)
  local keypass; keypass=$(openssl rand -hex 32)
  printf '%s\n' '[req]' 'distinguished_name=dn' 'prompt=no' 'x509_extensions=ext' \
    '[dn]' "CN=$SIGN_ID" \
    '[ext]' 'basicConstraints=critical,CA:false' 'keyUsage=critical,digitalSignature' \
    'extendedKeyUsage=critical,codeSigning' > "$TMP_DIR/cert.cnf"
  openssl req -x509 -newkey rsa:2048 -days 3650 -config "$TMP_DIR/cert.cnf" \
    -keyout "$TMP_DIR/key.pem" -out "$TMP_DIR/cert.pem" -passout fd:3 3< <(print -r -- "$keypass")
  openssl pkcs12 -export -inkey "$TMP_DIR/key.pem" -in "$TMP_DIR/cert.pem" -name "$SIGN_ID" \
    -out "$TMP_DIR/id.p12" -passin fd:3 -passout fd:4 3< <(print -r -- "$keypass") 4< <(print -r -- "$keypass")

  SETUP_IN_PROGRESS=1
  # Create the keychain (auto-lock on sleep and after 5 minutes), import the key as
  # non-exportable (-x), let codesign use it, and check the password unlocks it.
  {
    print -r -- "create-keychain -p $(esc "$pw") $(esc "$SIGN_KC")"
    print -r -- "set-keychain-settings -l -u -t 300 $(esc "$SIGN_KC")"
    print -r -- "import $(esc "$TMP_DIR/id.p12") -k $(esc "$SIGN_KC") -P $(esc "$keypass") -x -T /usr/bin/codesign"
    print -r -- "set-key-partition-list -S apple-tool:,apple:,codesign: -s -k $(esc "$pw") $(esc "$SIGN_KC")"
    print -r -- "lock-keychain $(esc "$SIGN_KC")"
    print -r -- "unlock-keychain -p $(esc "$pw") $(esc "$SIGN_KC")"
  } | security_batch || { echo "Could not set up the signing keychain." >&2; exit 1; }
  KC_UNLOCKED=1
  unset pw keypass
  rm -rf "$TMP_DIR"; TMP_DIR=""
  # SETUP_IN_PROGRESS stays 1 until the first signature succeeds (below).
}

unlock_signing_keychain() {
  need_terminal
  local pw try
  for try in 1 2 3; do
    IFS= read -rs "pw?Signing password for LogiSwitch: "; echo
    if print -r -- "unlock-keychain -p $(esc "$pw") $(esc "$SIGN_KC")" | security_batch 2>/dev/null; then
      KC_UNLOCKED=1; unset pw; return 0
    fi
    echo "Wrong password."
  done
  unset pw
  echo "Could not unlock the signing keychain. Forgot the password? See README → Troubleshooting." >&2
  exit 1
}

if [[ ${LOGISWITCH_ADHOC:-} == 1 ]]; then
  codesign "${CODESIGN_FLAGS[@]}" --sign - "$APP"
else
  if [[ -f $SIGN_KC ]]; then
    unlock_signing_keychain
    if ! security find-identity -p codesigning "$SIGN_KC" | grep -qF "\"$SIGN_ID\""; then
      echo "The signing keychain has no usable certificate (an earlier setup was interrupted?)." >&2
      echo "Delete it and run again:  security delete-keychain \"$SIGN_KC\"" >&2
      exit 1
    fi
  else
    create_signing_identity
  fi
  codesign "${CODESIGN_FLAGS[@]}" --keychain "$SIGN_KC" --sign "$SIGN_ID" "$APP"
  SETUP_IN_PROGRESS=0
  security lock-keychain "$SIGN_KC"; KC_UNLOCKED=0
fi
echo "Built $PWD/$APP"
