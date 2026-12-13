#!/bin/bash
# Builds Orbit from source and installs it as a normal Mac app.
# Usage:  cd path/to/Orbit && bash install.sh
set -euo pipefail
cd "$(dirname "$0")"

bold() { printf "\033[1m%s\033[0m\n" "$1"; }

bold "▸ Checking Apple's build tools…"
if ! xcrun --find swift >/dev/null 2>&1; then
  echo "  Apple's free Command Line Tools are needed (one-time)."
  echo "  A window will pop up — click Install, wait for it to finish, then run this script again."
  xcode-select --install 2>/dev/null || true
  exit 1
fi
echo "  $(swift --version 2>&1 | head -1)"

bold "▸ Building Orbit (first build takes a minute)…"
if ! swift build -c release; then
  echo ""
  echo "✗ Build failed — copy the error lines above (the ones with 'error:') and send them over."
  exit 1
fi
BIN_DIR="$(swift build -c release --show-bin-path)"

bold "▸ Packaging Orbit.app…"
APP="build/Orbit.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Orbit" "$APP/Contents/MacOS/Orbit"
cp Resources/Info.plist "$APP/Contents/Info.plist"

ICONSET="build/Orbit.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d Resources/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Orbit.icns"
# Sign every build with the same certificate, so macOS remembers Orbit's permissions
# (Screen Recording, Spotify control) and Keychain access between updates.
SIGN_ID="Orbit Local Signing"
ensure_signing_identity() {
  if security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then return 0; fi
  bold "▸ One-time setup: creating Orbit's own signing certificate…"
  echo "  (macOS may ask for your Mac password once: type it and click Always Allow)"
  local tmp; tmp="$(mktemp -d)"
  cat > "$tmp/cert.cnf" <<'CNF'
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = Orbit Local Signing
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" \
      -keyout "$tmp/key.pem" -out "$tmp/cert.pem" >/dev/null 2>&1 || { rm -rf "$tmp"; return 1; }
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$SIGN_ID" \
      -out "$tmp/orbit.p12" -passout pass:orbit >/dev/null 2>&1 || { rm -rf "$tmp"; return 1; }
  security import "$tmp/orbit.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P orbit \
      -T /usr/bin/codesign >/dev/null 2>&1 || { rm -rf "$tmp"; return 1; }
  rm -rf "$tmp"
}
if ensure_signing_identity && codesign --force --deep --sign "$SIGN_ID" --identifier com.orbit.visualizer "$APP" >/dev/null 2>&1; then
  echo "  Signed with \"$SIGN_ID\": macOS will keep Orbit's permissions from now on"
else
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1
  echo "  Signed ad-hoc (the stable certificate didn't work): permissions may need re-granting after updates"
fi

if [ -w /Applications ]; then DEST="/Applications"; else DEST="$HOME/Applications"; mkdir -p "$DEST"; fi

bold "▸ Installing to ${DEST}…"
pkill -x Orbit 2>/dev/null || true
sleep 0.5
rm -rf "$DEST/Orbit.app"
cp -R "$APP" "$DEST/Orbit.app"
xattr -dr com.apple.quarantine "$DEST/Orbit.app" 2>/dev/null || true

bold "▸ Launching…"
open "$DEST/Orbit.app"

cat <<'EOF'

✓ Orbit is running — look for the ◉ icon in your menu bar.

macOS will ask two things the first time:
  1. "Orbit wants to control Spotify"            → OK   (reads the current song)
  2. "Screen & System Audio Recording"           → Allow, then quit & reopen Orbit
     (this is how it hears the music; nothing is recorded)

Shortcuts:  ⌃⌥F full screen · ⌃⌥M hide/show · ⌃⌥V visualizer · ⌃⌥L move widgets
EOF
