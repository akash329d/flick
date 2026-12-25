#!/bin/zsh
# Builds and signs Flick.
#   ./build.sh            Build, install to ~/Applications and relaunch
#   ./build.sh --test     The same, running the unit tests first
#   ./build.sh --release  Build dist/Flick-<version>.dmg and .zip instead of installing, plus dist/appcast.xml
#                         (the update feed) when SPARKLE_PRIVATE_KEY is set
#
# Signing: with FLICK_SIGNING_P12 set (a base64 .p12 with the password "flick"; the secret protects it), every build is signed with that
# certificate, so a release keeps its permissions across updates. Otherwise a local build uses a self-signed
# certificate it creates once, and a build on CI is signed ad hoc.
set -euo pipefail
cd "${0:A:h}"

APP_NAME=Flick
BUNDLE_ID=io.github.akash329d.Flick
REPO=akash329d/flick
SPARKLE_PUBLIC_KEY=pApjU9f5v8U+Y1g+87/KnpKnHPe8tDPTnDUv/v0uzIg=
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

# Imports FLICK_SIGNING_P12 into a temporary keychain and prints the identity's name.
import_identity() {
  KEYCHAIN="$RUNNER_TEMP_DIR/flick-ci.keychain-db"
  KEYCHAIN_PASS=$(uuidgen)
  echo "$FLICK_SIGNING_P12" | base64 --decode > "$RUNNER_TEMP_DIR/id.p12"
  security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
  security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
  security import "$RUNNER_TEMP_DIR/id.p12" -k "$KEYCHAIN" -P flick -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null
  rm "$RUNNER_TEMP_DIR/id.p12"
  # codesign only searches keychains in the search list, and a self-signed identity is matched by its fingerprint.
  security list-keychains -d user -s "$KEYCHAIN" $(security list-keychains -d user | tr -d '"')
  CERT_NAME=$(security find-identity "$KEYCHAIN" | awk '/"/{print $2; exit}')
}

MODE=install
for arg in "$@"; do
  case "$arg" in
    --test) echo "› Running tests"; swift test 2>&1 | tail -3 ;;
    --release) MODE=release ;;
    *) echo "unknown option $arg" >&2; exit 2 ;;
  esac
done

# A release runs natively on both Apple silicon and Intel; a local build is for this Mac only.
ARCHS=()
[[ "$MODE" == release ]] && ARCHS=(--arch arm64 --arch x86_64)
echo "› Building (release)"
if ! LOG=$(swift build -c release --product "$APP_NAME" "${ARCHS[@]}" 2>&1); then
    echo "$LOG" | grep -E "error" >&2
    echo "✗ Build failed" >&2
    exit 1
fi
BIN=$(swift build -c release --product "$APP_NAME" "${ARCHS[@]}" --show-bin-path)/$APP_NAME
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }

echo "› Assembling bundle"
rm -rf "$BUILD_APP"
mkdir -p "$BUILD_APP/Contents/MacOS" "$BUILD_APP/Contents/Resources"
cp "$BIN" "$BUILD_APP/Contents/MacOS/$APP_NAME"
mkdir -p "$BUILD_APP/Contents/Frameworks"
ditto "$(dirname "$BIN")/Sparkle.framework" "$BUILD_APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$BUILD_APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"  # Only sandboxed apps need them.
cp .build/artifacts/sparkle/Sparkle/LICENSE "$BUILD_APP/Contents/Resources/Sparkle-LICENSE"  # Sparkle is MIT.
install_name_tool -add_rpath @executable_path/../Frameworks "$BUILD_APP/Contents/MacOS/$APP_NAME"
cp Resources/AppIcon.icns "$BUILD_APP/Contents/Resources/"
# Version from the latest tag (v1.2.3 → 1.2.3); build number from the commit count.
VERSION=$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)
VERSION=${VERSION:-0.0.0}
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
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
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>SUFeedURL</key><string>https://github.com/$REPO/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>
  <key>SUAllowsAutomaticUpdates</key><false/>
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
if [[ -n "${FLICK_SIGNING_P12:-}" ]]; then
  RUNNER_TEMP_DIR=$(mktemp -d)
  import_identity
  SIGN=(--keychain "$KEYCHAIN" --sign "$CERT_NAME" --timestamp=none)
elif [[ -n "${CI:-}" ]]; then
  SIGN=(--sign -)
else
  ensure_identity
  SIGN=(--keychain "$KEYCHAIN" --sign "$CERT_NAME" --timestamp=none)
fi
# Inside out: Sparkle's helpers, then Sparkle, then the app.
SPARKLE="$BUILD_APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for part in "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app" "$SPARKLE"; do codesign --force "${SIGN[@]}" "$part"; done
codesign --force "${SIGN[@]}" --identifier "$BUNDLE_ID" "$BUILD_APP"
if [[ -n "${FLICK_SIGNING_P12:-}" ]]; then security delete-keychain "$KEYCHAIN"; fi  # Also leaves the search list.
codesign --verify --deep --strict "$BUILD_APP"

if [[ "$MODE" == release ]]; then
  echo "› Packaging $VERSION"
  # This version's section of the changelog: the notes on GitHub and in the update window.
  awk -v heading="## $VERSION" '/^## /{on = ($0 == heading); next} on' CHANGELOG.md > .build/notes.md
  grep -q . .build/notes.md || { echo "CHANGELOG.md has no section for $VERSION" >&2; exit 1; }
  rm -rf dist && mkdir -p dist/dmg
  ditto "$BUILD_APP" "dist/dmg/$APP_NAME.app"
  ln -s /Applications dist/dmg/Applications
  hdiutil create -volname "$APP_NAME" -srcfolder dist/dmg -fs HFS+ -format UDZO -ov \
    "dist/$APP_NAME-$VERSION.dmg" >/dev/null
  ditto -c -k --keepParent "$BUILD_APP" "dist/$APP_NAME-$VERSION.zip"
  rm -rf dist/dmg
  if [[ -n "${SPARKLE_PRIVATE_KEY:-}" ]]; then
    # The update feed Sparkle reads: the newest version only, signed so a tampered download is refused.
    SIG=$(echo "$SPARKLE_PRIVATE_KEY" | .build/artifacts/sparkle/Sparkle/bin/sign_update --ed-key-file - "dist/$APP_NAME-$VERSION.zip")
    cat > dist/appcast.xml <<FEED
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>$APP_NAME</title>
    <item>
      <title>$APP_NAME $VERSION</title>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown"><![CDATA[$(<.build/notes.md)]]></description>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <enclosure url="https://github.com/$REPO/releases/download/v$VERSION/$APP_NAME-$VERSION.zip" $SIG type="application/octet-stream"/>
    </item>
  </channel>
</rss>
FEED
  fi
  echo "✓ dist/$APP_NAME-$VERSION.dmg and .zip"
  exit 0
fi

echo "› Installing to $APP and restarting"
pkill -x "$APP_NAME" 2>/dev/null && sleep 0.3 || true
mkdir -p "$INSTALL_DIR"
rm -rf "$APP"
ditto "$BUILD_APP" "$APP"
open "$APP"
echo "✓ $APP_NAME running"
