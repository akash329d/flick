#!/bin/zsh
# Builds, signs and restarts Flick.
#   ./build.sh          release build, install to ~/Applications, relaunch
#   ./build.sh --test   run the unit tests first
set -euo pipefail
cd "${0:A:h}"

APP_NAME=Flick
BUNDLE_ID=io.github.akash329d.Flick
INSTALL_DIR="$HOME/Applications"
APP="$INSTALL_DIR/$APP_NAME.app"
BUILD_APP=".build/$APP_NAME.app"

# A stable self-signed identity in its own keychain, so permissions survive rebuilds and nothing touches
# the login keychain. Its password only protects this throwaway signing key.
CERT_NAME="Flick Local Signing"
KEYCHAIN="$HOME/Library/Keychains/flick-signing.keychain-db"
KEYCHAIN_PASS="flick-local"

ensure_identity() {
  if [[ ! -f "$KEYCHAIN" ]]; then
    echo "› Creating signing keychain and self-signed certificate (once)"
    local tmp; tmp=$(mktemp -d)
    cat > "$tmp/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $CERT_NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$tmp/cert.cnf" \
      -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -out "$tmp/id.p12" \
      -passout pass:p12pass -name "$CERT_NAME" 2>/dev/null
    security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
    security set-keychain-settings "$KEYCHAIN"   # no auto-lock timeout
    security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
    security import "$tmp/id.p12" -k "$KEYCHAIN" -P p12pass -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null
    rm -rf "$tmp"
  fi
  security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
}

if [[ "${1:-}" == "--test" ]]; then
  echo "› Running tests"
  swift test 2>&1 | tail -3
fi

echo "› Building (release)"
if ! LOG=$(swift build -c release --product "$APP_NAME" 2>&1); then
    echo "$LOG" | grep -E "error" >&2
    echo "✗ Build failed" >&2
    exit 1
fi
BIN=$(swift build -c release --product "$APP_NAME" --show-bin-path)/$APP_NAME
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }

echo "› Assembling bundle"
rm -rf "$BUILD_APP"
mkdir -p "$BUILD_APP/Contents/MacOS" "$BUILD_APP/Contents/Resources"
cp "$BIN" "$BUILD_APP/Contents/MacOS/$APP_NAME"
cp Resources/AppIcon.icns "$BUILD_APP/Contents/Resources/"
VERSION=$(git describe --tags --always 2>/dev/null || date +%Y.%m.%d)
cat > "$BUILD_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>Flick shows previews of your windows. They stay in memory.</string>
</dict></plist>
EOF

# Liquid Glass depends on the SDK version recorded in the binary; Xcode 27's swift build has recorded the
# deployment target there instead. Make sure it says minos 26.0, sdk = the real SDK.
SDK_VER=$(xcrun --show-sdk-version)
EXE="$BUILD_APP/Contents/MacOS/$APP_NAME"
read -r MINOS SDK <<<"$(vtool -show-build "$EXE" | awk '/minos/{m=$2} /sdk/{s=$2} END{print m, s}')"
if [[ "$MINOS" != "26.0" || "$SDK" != "$SDK_VER" ]]; then
  echo "› Fixing build version (was minos $MINOS sdk $SDK)"
  vtool -set-build-version macos 26.0 "$SDK_VER" -replace -output "$EXE.tmp" "$EXE" && mv "$EXE.tmp" "$EXE"
fi

echo "› Signing"
ensure_identity
codesign --force --keychain "$KEYCHAIN" --sign "$CERT_NAME" --identifier "$BUNDLE_ID" \
  --timestamp=none "$BUILD_APP"
codesign --verify --strict "$BUILD_APP"

echo "› Installing to $APP and restarting"
pkill -x "$APP_NAME" 2>/dev/null && sleep 0.3 || true
mkdir -p "$INSTALL_DIR"
rm -rf "$APP"
ditto "$BUILD_APP" "$APP"
open "$APP"
echo "✓ $APP_NAME running  (latency log: ~/Library/Logs/Flick/latency.log)"
