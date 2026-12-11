#!/bin/zsh
# Sestavení .app bez Xcode: přímý swiftc (stačí Command Line Tools) + ruční bundle.
# Pro vývoj v Xcode lze otevřít Package.swift přes `swift package` není potřeba — stačí tento skript.
set -euo pipefail
cd "$(dirname "$0")"

SDK="$(xcrun --show-sdk-path)"
OUT_DIR="build"
APP_BUNDLE="$OUT_DIR/Lumichat.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS"

# Sparkle (automatické aktualizace) – stahuje se jednou do build/ a cachuje.
SPARKLE_VERSION="2.10.1"
SPARKLE_SHA256="1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27"
SPARKLE_DIR="$OUT_DIR/Sparkle-$SPARKLE_VERSION"
SPARKLE_FRAMEWORK="$SPARKLE_DIR/Sparkle.framework"
if [[ ! -d "$SPARKLE_FRAMEWORK" ]]; then
    echo "==> Stahuji Sparkle $SPARKLE_VERSION…"
    TARBALL="$OUT_DIR/Sparkle-$SPARKLE_VERSION.tar.xz"
    curl -fsSL -o "$TARBALL" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
    echo "$SPARKLE_SHA256  $TARBALL" | shasum -a 256 -c - >/dev/null
    mkdir -p "$SPARKLE_DIR"
    tar -xf "$TARBALL" -C "$SPARKLE_DIR"
fi

echo "==> Kompiluji (swiftc, macOS 14+, arm64)…"
swiftc -swift-version 5 -parse-as-library \
  -target arm64-apple-macosx14.0 \
  -sdk "$SDK" \
  -O \
  -F "$SPARKLE_DIR" \
  -framework Security -framework AppKit -framework WebKit -framework Sparkle \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -o "$APP_BUNDLE/Contents/MacOS/Lumichat" \
  Sources/LumichatCore/*.swift Sources/Lumichat/*.swift

cp Resources/Info.plist "$APP_BUNDLE/Contents/Info.plist"
# Adresa appcastu jde přepsat pro build bez změny zdroje: LUMICHAT_FEED_URL=https://… ./build.sh
if [[ -n "${LUMICHAT_FEED_URL:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :SUFeedURL $LUMICHAT_FEED_URL" "$APP_BUNDLE/Contents/Info.plist"
fi
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp Resources/AppIcon.icns "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
mkdir -p "$APP_BUNDLE/Contents/Frameworks"
rm -rf "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
cp -R "$SPARKLE_FRAMEWORK" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Hotovo: $APP_BUNDLE"
echo "Spustit: open $APP_BUNDLE"
