# PodDrop

Програма для macOS (13+), що готує музику для iPod Classic зі стоковою прошивкою: розпізнає треки (Chromaprint/AcoustID → MusicBrainz), пише теги, обкладинки й тексти, конвертує в ALAC 16/44,1 і закидає на iPod через «Музику».

Інструкція для користувача: [docs/Як користуватися.md](docs/Як%20користуватися.md).

## Збирання

- **GitHub Actions**: кожен push у `main` збирає `PodDrop.dmg` (вкладка Actions → останній запуск → Artifacts).
- **На Маку з Xcode**: відкрити `PodDrop.xcodeproj` → Product → Archive (або просто ⌘R).
- **На Маку без Xcode** (лише Command Line Tools: `xcode-select --install`): `bash scripts/build-app.sh` → `build/PodDrop.dmg`.

Програма не підписана сертифікатом Apple, тому перший запуск: Системні параметри → Конфіденційність і безпека → «Усе одно відкрити».
