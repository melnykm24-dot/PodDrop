# PodDrop

Програма для macOS (13+) для iPod Classic зі стоковою прошивкою: повна копія iPod на Маку, яку можна правити й синхронізувати.
Розпізнає треки (Chromaprint/AcoustID → MusicBrainz), шліфує теги, конвертує FLAC у ALAC (CD-якість біт у біт), переганяє відео,
і пише на iPod напряму — через помічник `podsync` на основі libgpod (база iTunesDB з підписом hash58, обкладинки ArtworkDB).

Інструкція для користувача: [docs/Як користуватися.md](docs/Як%20користуватися.md).

## Збирання

- **GitHub Actions**: кожен push у `main` збирає програму, проганяє тести і самоперевірку на несправжньому iPod і викладає DMG (Actions → останній запуск → Artifacts).
- **На Маку** (Command Line Tools і Homebrew): `bash scripts/build-app.sh` → `build/PodDrop-<версія>.dmg`.
- Самоперевірка готової програми: `build/PodDrop.app/Contents/MacOS/PodDrop --selftest /tmp/st`.

Програма не підписана сертифікатом Apple, тому перший запуск: Системні параметри → Конфіденційність і безпека → «Усе одно відкрити».

## Сторонні компоненти

- libgpod 0.8.3 (LGPL 2.1), вихідний код з патчем Debian — `Helper/libgpod/` (ліцензія `Helper/libgpod/COPYING`).
- glib, gdk-pixbuf, libplist (LGPL) — кладуться в `PodDrop.app/Contents/Frameworks` як окремі бібліотеки.
- fpcalc (Chromaprint, LGPL/MIT) — завантажується під час збирання.
