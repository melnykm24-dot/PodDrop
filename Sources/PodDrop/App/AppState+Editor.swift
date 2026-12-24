import Foundation
import AppKit
import UniformTypeIdentifiers

/// Поля тегів для редактора (як колонки в Mp3tag).
enum TagField: String, CaseIterable, Identifiable {
    case title, artist, album, albumArtist, year, genre, track, trackCount, disc, discCount, lyrics
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: return "Назва"
        case .artist: return "Виконавець"
        case .album: return "Альбом"
        case .albumArtist: return "Виконавець альбому"
        case .year: return "Рік"
        case .genre: return "Жанр"
        case .track: return "Трек №"
        case .trackCount: return "Треків"
        case .disc: return "Диск №"
        case .discCount: return "Дисків"
        case .lyrics: return "Текст пісні"
        }
    }
    var placeholder: String {
        switch self {
        case .title: return "%title%"
        case .artist: return "%artist%"
        case .album: return "%album%"
        case .albumArtist: return "%albumartist%"
        case .year: return "%year%"
        case .genre: return "%genre%"
        case .track: return "%track%"
        case .trackCount: return "%totaltracks%"
        case .disc: return "%disc%"
        case .discCount: return "%totaldiscs%"
        case .lyrics: return "%lyrics%"
        }
    }
    var isText: Bool { ![.track, .trackCount, .disc, .discCount].contains(self) }

    func get(_ t: TrackTags) -> String {
        switch self {
        case .title: return t.title
        case .artist: return t.artist
        case .album: return t.album
        case .albumArtist: return t.albumArtist
        case .year: return t.year
        case .genre: return t.genre
        case .track: return t.trackNumber > 0 ? String(t.trackNumber) : ""
        case .trackCount: return t.trackCount > 0 ? String(t.trackCount) : ""
        case .disc: return t.discNumber > 0 ? String(t.discNumber) : ""
        case .discCount: return t.discCount > 0 ? String(t.discCount) : ""
        case .lyrics: return t.lyrics
        }
    }
    func set(_ t: inout TrackTags, _ v: String) {
        let s = v.trimmed
        switch self {
        case .title: t.title = s
        case .artist: t.artist = s
        case .album: t.album = s
        case .albumArtist: t.albumArtist = s
        case .year: t.year = s
        case .genre: t.genre = s
        case .track: t.trackNumber = Int(s) ?? 0
        case .trackCount: t.trackCount = Int(s) ?? 0
        case .disc: t.discNumber = Int(s) ?? 0
        case .discCount: t.discCount = Int(s) ?? 0
        case .lyrics: t.lyrics = v
        }
    }
}

enum CaseMode: String, CaseIterable, Identifiable {
    case title = "Кожне Слово З Великої", sentence = "Як у реченні", upper = "ВЕЛИКІ ЛІТЕРИ", lower = "малі літери"
    var id: String { rawValue }
    func apply(_ s: String) -> String {
        switch self {
        case .upper: return s.uppercased()
        case .lower: return s.lowercased()
        case .sentence: let l = s.lowercased(); return l.prefix(1).uppercased() + l.dropFirst()
        case .title: return TagCleaner.fixCase(s.lowercased())
        }
    }
}

extension AppState {
    /// Записує змінені теги всюди (файл, «Музика», iPod) і в історію.
    func commitTags(_ ids: [UUID], label: String) {
        save()
        log("\(label): \(ids.count) трек(ів).")
        Task {
            busy = "Записую теги…"
            for (n, id) in ids.enumerated() { progress = Double(n) / Double(max(ids.count, 1)); await applyTags(id) }
            busy = nil; progress = nil
        }
    }

    func editTags(_ ids: [UUID], changes: [TagField: String], compilation: Bool?) {
        guard !changes.isEmpty || compilation != nil else { return }
        for id in ids {
            update(id) { r in
                for (f, v) in changes { f.set(&r.tags, v) }
                if let c = compilation { r.tags.compilation = c }
            }
        }
        commitTags(ids, label: "Змінено теги")
    }

    func changeCase(_ ids: [UUID], fields: [TagField], mode: CaseMode) {
        for id in ids { update(id) { r in for f in fields where f.isText { f.set(&r.tags, mode.apply(f.get(r.tags))) } } }
        commitTags(ids, label: "Змінено регістр")
    }

    func replaceText(_ ids: [UUID], field: TagField, find: String, with replacement: String, caseSensitive: Bool) {
        guard !find.isEmpty else { return }
        for id in ids {
            update(id) { r in
                let v = field.get(r.tags)
                field.set(&r.tags, v.replacingOccurrences(of: find, with: replacement, options: caseSensitive ? [] : [.caseInsensitive]))
            }
        }
        commitTags(ids, label: "Замінено текст")
    }

    /// Нумерує треки в тому порядку, як вони виділені/відсортовані.
    func autoNumber(_ ids: [UUID], start: Int = 1, setTotal: Bool = true) {
        for (i, id) in ids.enumerated() {
            update(id) { r in
                r.tags.trackNumber = start + i
                if setTotal { r.tags.trackCount = ids.count }
            }
        }
        commitTags(ids, label: "Пронумеровано")
    }

    func clearField(_ ids: [UUID], field: TagField) {
        for id in ids { update(id) { field.set(&$0.tags, "") } }
        commitTags(ids, label: "Очищено поле «\(field.label)»")
    }

    /// Теги з назви файлу за шаблоном, наприклад «%track% - %artist% - %title%».
    static func parseFilename(_ name: String, pattern: String) -> [TagField: String]? {
        var regex = "^"
        var fields: [TagField] = []
        var rest = Substring(pattern)
        while !rest.isEmpty {
            if rest.first == "%", let end = rest.dropFirst().firstIndex(of: "%") {
                let token = "%" + rest[rest.index(after: rest.startIndex)..<end] + "%"
                if let f = TagField.allCases.first(where: { $0.placeholder == token.lowercased() }) {
                    fields.append(f)
                    regex += f.isText ? "(.+?)" : "(\\d+)"
                } else if token == "%dummy%" {
                    regex += ".+?"
                }
                rest = rest[rest.index(after: end)...]
            } else {
                regex += NSRegularExpression.escapedPattern(for: String(rest.first!))
                rest = rest.dropFirst()
            }
        }
        regex += "$"
        guard let re = try? NSRegularExpression(pattern: regex),
              let m = re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)), m.numberOfRanges == fields.count + 1 else { return nil }
        var out: [TagField: String] = [:]
        for (i, f) in fields.enumerated() {
            if let r = Range(m.range(at: i + 1), in: name) { out[f] = String(name[r]).replacingOccurrences(of: "_", with: " ").trimmed }
        }
        return out
    }

    func filenameToTags(_ ids: [UUID], pattern: String) -> Int {
        var ok = 0
        for id in ids {
            guard let r = record(id), let path = r.sourcePath ?? r.processedPath else { continue }
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            guard let vals = Self.parseFilename(name, pattern: pattern) else { continue }
            update(id) { rec in for (f, v) in vals { f.set(&rec.tags, v) } }
            ok += 1
        }
        if ok > 0 { commitTags(ids, label: "Теги з назви файлу") }
        return ok
    }

    static func formatName(_ t: TrackTags, pattern: String) -> String {
        var s = pattern
        for f in TagField.allCases where f != .lyrics {
            var v = f.get(t)
            if f == .track || f == .disc, let n = Int(v) { v = String(format: "%02d", n) }
            s = s.replacingOccurrences(of: f.placeholder, with: v, options: .caseInsensitive)
        }
        return Paths.safeFileName(s.trimmed)
    }

    /// Перейменовує готові файли на Маку за тегами. «Музиці» повідомляємо нове місце файлу.
    func renameFiles(_ ids: [UUID], pattern: String) async -> Int {
        var ok = 0
        for id in ids {
            guard let r = record(id), let p = r.processedPath, FileManager.default.fileExists(atPath: p) else { continue }
            let old = URL(fileURLWithPath: p)
            let newName = Self.formatName(r.tags, pattern: pattern)
            guard !newName.isEmpty else { continue }
            var target = old.deletingLastPathComponent().appendingPathComponent(newName).appendingPathExtension(old.pathExtension)
            if target.path == old.path { continue }
            target = Paths.unique(target)
            do {
                try FileManager.default.moveItem(at: old, to: target)
                update(id) { $0.processedPath = target.path }
                if let pid = r.libraryPersistentID { try? await MusicBridge.setLocation(pid: pid, path: target.path) }
                ok += 1
            } catch {
                log("Не вдалося перейменувати «\(old.lastPathComponent)»: \(error.localizedDescription)", error: true)
            }
        }
        save()
        if ok > 0 { log("Перейменовано файлів: \(ok).") }
        return ok
    }

    func removeCover(_ ids: [UUID]) {
        for id in ids { update(id) { $0.coverFile = nil } }
        commitTags(ids, label: "Прибрано обкладинку")
    }

    func exportCover(_ id: UUID) {
        guard let r = record(id), let p = r.coverFile else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Paths.safeFileName((r.tags.album.isEmpty ? r.tags.title : r.tags.album)) + ".jpg"
        panel.allowedContentTypes = [.jpeg]
        if panel.runModal() == .OK, let u = panel.url { try? FileManager.default.copyItem(at: URL(fileURLWithPath: p), to: u) }
    }

    /// Застосовує результат «Джерел тегів» до записів у бібліотеці.
    func applyTagSource(_ result: [UUID: TrackTags], cover: Data?) {
        var path: String?
        if let cover { path = ImageUtil.saveCover(cover, name: "src-\(UUID().uuidString)") }
        for (id, tags) in result {
            update(id) { r in
                r.tags.title = tags.title; r.tags.artist = tags.artist; r.tags.album = tags.album
                r.tags.albumArtist = tags.albumArtist; r.tags.year = tags.year; r.tags.genre = tags.genre.isEmpty ? r.tags.genre : tags.genre
                r.tags.trackNumber = tags.trackNumber; r.tags.trackCount = tags.trackCount
                r.tags.discNumber = tags.discNumber; r.tags.discCount = tags.discCount; r.tags.compilation = tags.compilation
                if let path { r.coverFile = path }
            }
        }
        commitTags(Array(result.keys), label: "Теги з джерела")
    }

    /// Те саме для треків у вікні імпорту (ще до обробки).
    func applyTagSourceToImport(_ result: [UUID: TrackTags], cover: Data?) {
        for gi in groups.indices {
            for ii in groups[gi].items.indices {
                let id = groups[gi].items[ii].id
                guard let t = result[id] else { continue }
                let lyrics = groups[gi].items[ii].tags.lyrics
                groups[gi].items[ii].tags = t
                if !lyrics.isEmpty { groups[gi].items[ii].tags.lyrics = lyrics }
                if let cover { groups[gi].items[ii].cover = cover }
                groups[gi].items[ii].recognizedBy = "вручну з джерела"
                groups[gi].items[ii].recognitionNote = nil
            }
        }
    }
}
