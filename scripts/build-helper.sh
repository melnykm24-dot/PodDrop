#!/bin/bash
# Збирає помічника podsync (прямий запис на iPod) разом з libgpod 0.8.3 (LGPL, вихідний код у Helper/libgpod).
# Потрібні бібліотеки з Homebrew: glib, gdk-pixbuf, libplist.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-.build-helper/podsync}"
mkdir -p "$(dirname "$OUT")"
for f in glib gdk-pixbuf libplist pkgconf; do
  brew list --formula "$f" >/dev/null 2>&1 || brew install "$f"
done
PREFIX="$(brew --prefix)"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$PREFIX/share/pkgconfig:${PKG_CONFIG_PATH:-}"
GETTEXT="$(brew --prefix gettext)"
PKGS="glib-2.0 gobject-2.0 gmodule-2.0 gdk-pixbuf-2.0 libplist-2.0"
echo "==> podsync: $(pkg-config --modversion glib-2.0) glib, $(pkg-config --modversion gdk-pixbuf-2.0) gdk-pixbuf, $(pkg-config --modversion libplist-2.0) libplist"
# shellcheck disable=SC2046
clang -O2 -w -arch arm64 -mmacosx-version-min=13.0 \
  -DHAVE_CONFIG_H -DHAVE_PIXBUF -IHelper/libgpod -IHelper/libgpod/gpod -I"$GETTEXT/include" \
  $(pkg-config --cflags $PKGS) \
  Helper/podsync.c Helper/libgpod/*.c \
  -o "$OUT" \
  $(pkg-config --libs $PKGS) -L"$GETTEXT/lib" -lintl -lsqlite3 -lz
echo "==> Готово: $OUT"
