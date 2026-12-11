#!/bin/zsh
# Jednopříkazový release: další patch verze (nebo zadaná), build, GitHub release,
# appcast commit + push. Pravidla viz AGENTS.md.
# Použití: ./publish-release.sh [X.Y.Z] [--dry-run]
set -euo pipefail
cd "$(dirname "$0")"

DRY_RUN=0
VERSION=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    *) VERSION="$arg" ;;
  esac
done

if [[ -z "$VERSION" ]]; then
  CURRENT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
  VERSION=$(echo "$CURRENT" | awk -F. '{$3++; print $1 "." $2 "." $3}')
fi

echo "==> Release $VERSION (aktuální verze: $(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist))"

if [[ -n "$(git status --porcelain)" ]]; then
  if [[ "$DRY_RUN" == "1" ]]; then
    echo "    (dry-run: strom je špinavý – ostrý release by teď skončil chybou)"
  else
    echo "Pracovní strom není čistý – nejdřív commitni změny (release se dělá z committnutého kódu)." >&2
    git status --short >&2
    exit 1
  fi
fi

if [[ "$DRY_RUN" == "1" ]]; then
  echo "    dry-run: spustil by ./release.sh $VERSION, vytvořil GitHub release v$VERSION, commitnul appcast jako „Release $VERSION“ a pushnul main."
  exit 0
fi

./release.sh "$VERSION"

ZIP="build/releases/Lumichat-$VERSION.zip"
if gh release view "v$VERSION" >/dev/null 2>&1; then
  echo "==> GitHub release v$VERSION už existuje – zip nepřepisuji."
else
  echo "==> Vytvářím GitHub release v$VERSION…"
  gh release create "v$VERSION" "$ZIP" --title "Lumichat $VERSION" --notes ""
fi

cp build/releases/appcast.xml appcast.xml
git add Resources/Info.plist appcast.xml
git commit -m "Release $VERSION"
git push origin main

echo "==> Ověřuji živý feed…"
FEED="https://raw.githubusercontent.com/folpy/lumichat/main/appcast.xml"
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  if curl -s "$FEED" | grep -q "<title>$VERSION</title>"; then
    echo "Hotovo: Lumichat $VERSION je zveřejněný – v aplikaci se nabídne přes „Zkontrolovat aktualizace…“."
    exit 0
  fi
  sleep 3
done
echo "Pozor: feed ještě neobsahuje $VERSION (CDN může chvíli servírovat starou verzi) – zkus za chvíli znovu:" >&2
echo "  curl -s $FEED | grep \"<title>$VERSION</title>\"" >&2
exit 1
