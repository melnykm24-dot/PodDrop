#!/bin/bash
# Завантажує fpcalc (Chromaprint, для розпізнавання за звуком) і кладе його в указану папку.
# Якщо не вдалось — програма все одно працює, просто впізнає треки за тегами.
set -uo pipefail
DEST="${1:?вкажи папку}"
mkdir -p "$DEST"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

AUTH=()
if [ -n "${GITHUB_TOKEN:-}" ]; then AUTH=(-H "Authorization: Bearer $GITHUB_TOKEN"); fi

URL="$(curl -fsSL "${AUTH[@]}" https://api.github.com/repos/acoustid/chromaprint/releases/latest 2>/dev/null \
  | grep -Eo '"browser_download_url": *"[^"]*fpcalc[^"]*macos[^"]*\.tar\.gz"' \
  | grep -Eo 'https://[^"]+' | grep -E 'universal|arm64' | head -n1)"

CANDIDATES=("$URL"
  "https://github.com/acoustid/chromaprint/releases/download/v1.5.1/chromaprint-fpcalc-1.5.1-macos-universal.tar.gz"
  "https://github.com/acoustid/chromaprint/releases/download/v1.5.1/chromaprint-fpcalc-1.5.1-macos-x86_64.tar.gz")

for u in "${CANDIDATES[@]}"; do
  [ -z "$u" ] && continue
  echo "fpcalc: пробую $u"
  if curl -fsSL "$u" -o "$TMP/fpcalc.tar.gz"; then
    mkdir -p "$TMP/x" && tar -xzf "$TMP/fpcalc.tar.gz" -C "$TMP/x"
    BIN="$(find "$TMP/x" -type f -name fpcalc | head -n1)"
    if [ -n "$BIN" ]; then
      cp "$BIN" "$DEST/fpcalc"
      chmod +x "$DEST/fpcalc"
      xattr -c "$DEST/fpcalc" 2>/dev/null || true
      codesign --force -s - "$DEST/fpcalc" 2>/dev/null || true
      echo "fpcalc: готово"
      exit 0
    fi
  fi
done
echo "fpcalc: не вдалося завантажити, розпізнавання буде лише за тегами" >&2
exit 0
