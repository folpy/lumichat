#!/bin/zsh
# Vydání nové verze: ./release.sh 0.3.0
# Zvýší build číslo, sestaví aplikaci, zabalí podepsanou aktualizaci (zip)
# a vygeneruje appcast.xml. Pak ještě: zip nahraj jako asset GitHub release
# s tagem v<verze> a appcast.xml commitni do kořene repozitáře (feed URL).
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${1:?použití: ./release.sh <verze, např. 0.3.0>}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Verze musí být ve tvaru X.Y.Z (např. 0.3.0)." >&2
    exit 1
fi

PLIST="Resources/Info.plist"
OLD_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")
BUILD=$((OLD_BUILD + 1))
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$PLIST"
echo "==> Verze $VERSION (build $BUILD)"

./build.sh

RELEASES_DIR="build/releases"
mkdir -p "$RELEASES_DIR"
ZIP_NAME="Lumichat-$VERSION.zip"
STAGING="$RELEASES_DIR/staging"
rm -rf "$STAGING"
mkdir -p "$STAGING"
cp -R build/Lumichat.app "$STAGING/Lumichat.app"
ditto -c -k --keepParent "$STAGING/Lumichat.app" "$RELEASES_DIR/$ZIP_NAME"
rm -rf "$STAGING"

SPARKLE_DIR="build/Sparkle-2.10.1"
GENERATE_APPCAST="$SPARKLE_DIR/bin/generate_appcast"
DOWNLOAD_PREFIX="${LUMICHAT_DOWNLOAD_URL_PREFIX:-https://github.com/folpy/lumichat/releases/download/v$VERSION/}"

# Feed necháváme obsahovat jen nejnovější verzi (Sparkle aktualizuje vždy na poslední item) –
# jinak by generate_appcast přepsal adresy starých zipů na novou release URL.
find "$RELEASES_DIR" -maxdepth 1 -type f ! -name "$ZIP_NAME" -delete
rm -rf "$RELEASES_DIR/old_updates" "$RELEASES_DIR/appcast.xml"

echo "==> Generuji appcast (podepisuji EdDSA klíčem)…"
if [[ -f ".sparkle/ed25519-private-key" ]]; then
    "$GENERATE_APPCAST" --ed-key-file .sparkle/ed25519-private-key \
        --download-url-prefix "$DOWNLOAD_PREFIX" "$RELEASES_DIR"
else
    "$GENERATE_APPCAST" --account dev.lumichat.app \
        --download-url-prefix "$DOWNLOAD_PREFIX" "$RELEASES_DIR"
fi

echo ""
echo "Hotovo: $RELEASES_DIR/$ZIP_NAME"
echo "Appcast: $RELEASES_DIR/appcast.xml"
echo ""
echo "Další kroky:"
echo "1. Vytvoř GitHub release s tagem v$VERSION (repo folpy/lumichat) a přilož $ZIP_NAME."
echo "2. Zkopíruj $RELEASES_DIR/appcast.xml do kořene repozitáře a pushni (tam na něj ukazuje SUFeedURL)."
