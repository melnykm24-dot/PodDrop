import Foundation
import AppKit

/// Архів для запису на диск: «Копія iPod» (ті самі файли, що на iPod) і «Оригінали» (без втрат, з тими самими тегами).
enum Archive {
    static var base: URL {
        FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("PodDrop Архів", isDirectory: true)
    }
    static var copyDir: URL {
        if let p = Pref.d.string(forKey: Pref.archiveCopyDir), !p.isEmpty { return URL(fileURLWithPath: p, isDirectory: true) }
        return base.appendingPathComponent("Копія iPod", isDirectory: true)
    }
    static var originalsDir: URL {
        if let p = Pref.d.string(forKey: Pref.archiveOriginalsDir), !p.isEmpty { return URL(fileURLWithPath: p, isDirectory: true) }
        return base.appendingPathComponent("Оригінали", isDirectory: true)
    }
    static var copyOn: Bool { Pref.d.object(forKey: Pref.archiveCopy) as? Bool ?? true }
    static var originalsOn: Bool { Pref.d.object(forKey: Pref.archiveOriginals) as? Bool ?? true }

    /// Шлях усередині архіву: Виконавець/Рік - Альбом/NN Назва; для відео, подкастів і книг — свої розділи.
    static func relative(_ t: TrackTags, kind: MediaKind, ext: String) -> String {
        func s(_ x: String, _ fallback: String) -> String { Paths.safeFileName(x.trimmed.isEmpty ? fallback : x.trimmed) }
        let year = String(t.year.prefix(4))
        switch kind {
        case .video:
            return "Фільми/" + s(t.title + (year.isEmpty ? "" : " (\(year))"), "Фільм") + "." + ext
        case .tvShow:
            let ep = t.episode > 0 ? String(format: "%02d ", t.episode) : ""
            return "Серіали/\(s(t.tvShow, "Серіал"))/Сезон \(max(t.season, 1))/\(s(ep + t.title, "Серія")).\(ext)"
        case .musicVideo:
            return "Кліпи/\(s(t.artist, "Виконавець"))/\(s(t.title, "Кліп")).\(ext)"
        case .podcast:
            return "Подкасти/\(s(t.album, "Подкаст"))/\(s((t.releaseDate.isEmpty ? "" : t.releaseDate + " ") + t.title, "Випуск")).\(ext)"
        case .audiobook:
            return "Аудіокниги/\(s(t.artist, "Автор"))/\(s(t.album.isEmpty ? t.title : t.album, "Книга"))/\(s(t.title, "Книга")).\(ext)"
        case .music:
            let who = t.compilation ? "Різні виконавці" : (t.albumArtist.isEmpty ? t.artist : t.albumArtist)
            let album = (year.isEmpty ? "" : year + " - ") + (t.album.isEmpty ? "Без альбому" : t.album)
            let disc = t.discCount > 1 && t.discNumber > 0 ? "\(t.discNumber)-" : ""
            let num = t.trackNumber > 0 ? disc + String(format: "%02d ", t.trackNumber) : ""
            return "\(s(who, "Невідомий виконавець"))/\(s(album, "Альбом"))/\(s(num + t.title, "Трек")).\(ext)"
        }
    }

    static func place(_ src: URL, at dst: URL) throws {
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: dst.path) { try FileManager.default.removeItem(at: dst) }
        try FileManager.default.copyItem(at: src, to: dst)
    }

    static func saveCover(_ cover: Data?, near file: URL) {
        guard let cover, !cover.isEmpty else { return }
        let u = file.deletingLastPathComponent().appendingPathComponent("cover.jpg")
        if !FileManager.default.fileExists(atPath: u.path) { try? cover.write(to: u) }
    }

    static func sameBytes(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        guard let sa = (try? fm.attributesOfItem(atPath: a.path))?[.size] as? NSNumber,
              let sb = (try? fm.attributesOfItem(atPath: b.path))?[.size] as? NSNumber, sa == sb else { return false }
        return fm.contentsEqual(atPath: a.path, andPath: b.path)
    }
}

extension AppState {
    /// Після обробки: готовий файл (той самий, що піде на iPod) — у «Копію iPod», джерело без втрат з тими самими тегами — в «Оригінали».
    func archive(itemID: String, ready file: URL, source: URL?, sourceLossless: Bool, tags: TrackTags, kind: MediaKind, cover: Data?) {
        var copyPath: String?
        var origPath: String?
        if Archive.copyOn {
            let dst = Archive.copyDir.appendingPathComponent(Archive.relative(tags, kind: kind, ext: file.pathExtension.lowercased()))
            do {
                try Archive.place(file, at: dst)
                if !Archive.sameBytes(file, dst) { throw ConversionError.failed("копія не збіглася з файлом для iPod") }
                Archive.saveCover(cover, near: dst)
                copyPath = dst.path
            } catch { log("Архів «Копія iPod»: не вдалося зберегти «\(tags.title)»: \(error.localizedDescription)", error: true) }
        }
        if Archive.originalsOn, let source, FileManager.default.fileExists(atPath: source.path) {
            let srcExt = source.pathExtension.lowercased()
            let ext = sourceLossless ? "flac" : srcExt
            let dst = Archive.originalsDir.appendingPathComponent(Archive.relative(tags, kind: kind, ext: ext))
            do {
                try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                if sourceLossless && srcExt != "flac" {
                    do { try FLACTagger.encode(input: source, output: dst) }
                    catch {
                        // macOS не зміг закодувати FLAC — зберігаємо оригінал як є, без втрат.
                        let raw = dst.deletingPathExtension().appendingPathExtension(srcExt)
                        try Archive.place(source, at: raw)
                        origPath = raw.path
                    }
                } else {
                    try Archive.place(source, at: dst)
                }
                let target = origPath.map { URL(fileURLWithPath: $0) } ?? dst
                try? AnyTagger.write(tags: tags, cover: cover, kind: kind, to: target)
                Archive.saveCover(cover, near: target)
                origPath = target.path
            } catch { log("Архів «Оригінали»: не вдалося зберегти «\(tags.title)»: \(error.localizedDescription)", error: true) }
        }
        if let i = copy.index(itemID) {
            copy.items[i].archiveFile = copyPath
            copy.items[i].originalFile = origPath
            saveCopy()
        }
    }

    /// Після синхронізації змінених треків: ті самі теги — і в архівні копії.
    func refreshArchive(_ items: [LibItem]) {
        for it in items {
            let cover = (it.newCoverFile ?? it.coverFile).flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
            for p in [it.archiveFile, it.originalFile].compactMap({ $0 }) where FileManager.default.fileExists(atPath: p) {
                try? AnyTagger.write(tags: it.tags, cover: cover, kind: it.kind, to: URL(fileURLWithPath: p))
            }
        }
    }

    /// «Зберегти в архів» для того, що вже на iPod: копіює файли з iPod у «Копію iPod» з тегами з бази.
    func exportToArchive(_ ids: [String]) async {
        guard let mount = iPodMount else { alert = "Підключи iPod, щоб скопіювати з нього файли в архів."; return }
        var n = 0
        for (k, id) in ids.enumerated() {
            guard let it = copy.item(id) else { continue }
            busy = "Зберігаю в архів \(k + 1) з \(ids.count): \(it.displayTitle)"
            let src: URL? = it.localFile.map { URL(fileURLWithPath: $0) } ?? it.ipodPath.map { LyricsWriter.fileOnIPod($0, mount: mount) }
            guard let src, FileManager.default.fileExists(atPath: src.path) else { continue }
            let dst = Archive.copyDir.appendingPathComponent(Archive.relative(it.tags, kind: it.kind, ext: src.pathExtension.lowercased()))
            do {
                try Archive.place(src, at: dst)
                let cover = it.coverFile.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
                try? AnyTagger.write(tags: it.tags, cover: cover, kind: it.kind, to: dst)
                Archive.saveCover(cover, near: dst)
                if let i = copy.index(id) { copy.items[i].archiveFile = dst.path }
                n += 1
            } catch { log("Архів: не вдалося зберегти «\(it.displayTitle)»: \(error.localizedDescription)", error: true) }
        }
        busy = nil
        saveCopy()
        lyricsNote = n > 0 ? "У архів збережено \(n) з \(ids.count). Папка «Копія iPod» у Налаштуваннях → Загальні." : "Нічого не збережено: файлів не знайдено."
    }
}
