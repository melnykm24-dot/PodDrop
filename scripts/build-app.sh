#!/bin/bash
# Збирає PodDrop.app і PodDrop.dmg. Працює на Маку з Xcode або лише з Command Line Tools
# (xcode-select --install), а також на GitHub Actions.
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH="${ARCH:-arm64}"
OUT="build"
APP="$OUT/PodDrop.app"

rm -rf "$OUT"
mkdir -p "$OUT"

echo "==> Компіляція ($ARCH)"
swift build -c release --arch "$ARCH"
BIN_DIR="$(swift build -c release --arch "$ARCH" --show-bin-path)"

echo "==> Збираю PodDrop.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/PodDrop" "$APP/Contents/MacOS/PodDrop"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -n "${GITHUB_RUN_NUMBER:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${GITHUB_RUN_NUMBER}" "$APP/Contents/Info.plist"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
bash scripts/fetch-fpcalc.sh "$APP/Contents/Resources"

echo "==> Помічник для запису на iPod"
bash scripts/build-helper.sh "$APP/Contents/Resources/podsync"
brew list --formula dylibbundler >/dev/null 2>&1 || brew install dylibbundler
# Кладемо бібліотеки glib, gdk-pixbuf і libplist у програму, щоб Paul не треба було нічого встановлювати.
dylibbundler -od -b -x "$APP/Contents/Resources/podsync" -d "$APP/Contents/Frameworks/" -p @executable_path/../Frameworks/ >/dev/null
if otool -L "$APP/Contents/Resources/podsync" "$APP"/Contents/Frameworks/*.dylib | grep -E "/opt/homebrew|/usr/local/(opt|Cellar)"; then
  echo "ПОМИЛКА: помічник посилається на бібліотеки поза програмою"; exit 1
fi

echo "==> Підпис (локальний, без Apple ID)"
for f in "$APP"/Contents/Frameworks/*.dylib; do codesign --force -s - "$f"; done
codesign --force -s - "$APP/Contents/Resources/podsync"
codesign --force --deep -s - "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
echo "==> DMG (версія $VERSION)"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Програми"
[ -f "docs/Як користуватися.md" ] && cp "docs/Як користуватися.md" "$STAGE/"
# hdiutil іноді відповідає «Resource busy» — пробуємо кілька разів.
for i in 1 2 3 4 5; do
  if hdiutil create -volname "PodDrop $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT/PodDrop-$VERSION.dmg"; then break; fi
  [ "$i" = 5 ] && exit 1
  echo "hdiutil зайнятий, повтор через 5 с"; sleep 5
done
rm -rf "$STAGE"
echo "$VERSION" > "$OUT/version.txt"
echo "==> Готово: $OUT/PodDrop-$VERSION.dmg"
