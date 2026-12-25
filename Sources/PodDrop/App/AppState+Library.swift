import Foundation
import AppKit
import AVFoundation

/// Копія iPod на Маку: читання, правки, синхронізація.
extension AppState {
    // MARK: - Скасування

    func pushUndo(_ label: String) {
        undoStack.append(copy)
        if undoStack.count > 30 { undoStack.removeFirst(undoStack.count - 30) }
        lastUndoLabel = label
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        copy = prev
        saveCopy()
        log("Скасовано: \(lastUndoLabel ?? "остання зміна").")
        lastUndoLabel = nil
    }

    var knownArtists: Set<String> { TagPolisher.knownArtists(copy.items(of: .music).map(\.tags)) }

    // MARK: - Підключення і читання

    func iPodMountChanged() async {
        guard let mount = iPodMount else {
            deviceError = nil
            log("iPod відключено.")
            return
        }
        log("Підключено iPod «\(mount.lastPathComponent)».")
        await readIPod()
        if deviceError == nil, copy.hasPendingChanges, Pref.d.bool(forKey: Pref.autoSyncOnConnect) {
            await sync()
        }
    }

    func readIPod() async {
        guard let mount = iPodMount else { return }
        guard PodSync.isAvailable else {
            deviceError = PodSync.Failure.helperMissing.localizedDescription
            return
        }
        busy = "Читаю iPod…"
        defer { busy = nil }
        var prepError: String?
        do {
            if let added = try PodSync.prepareDevice(mount: mount, defaultModel: Pref.iPodModelNumber) {
                log("Записав на iPod службові дані для підпису бази: \(added).")
            }
        } catch {
            prepError = error.localizedDescription
        }
        do {
            let info = try await PodSync.info(mount: mount)
            merge(info, mount: mount)
            deviceError = prepError
            if info.device.checksum == "unknown" {
                deviceError = "Не вдалося визначити модель iPod. Вибери її в Налаштуваннях → iPod і перепідключи iPod."
            }
            await loadCovers(mount)
            computeSuggestions()
            if section == .add && groups.isEmpty && !copy.visible.isEmpty { section = .albums }
        } catch {
            let msg = "Не вдалося прочитати iPod: \(error.localizedDescription)"
            deviceError = msg
            log(msg, error: true)
        }
    }

    static func item(from t: PodSync.TrackInfo) -> LibItem {
        var tags = TrackTags()
        tags.title = t.title
        tags.artist = t.artist
        tags.album = t.album
        tags.albumArtist = t.albumArtist
        tags.genre = t.genre
        tags.year = t.year > 0 ? String(t.year) : ""
        tags.trackNumber = t.track
        tags.trackCount = t.trackCount
        tags.discNumber = t.disc
        tags.discCount = t.discCount
        tags.compilation = t.compilation != 0
        tags.gapless = t.gapless != 0
        tags.tvShow = t.tvShow ?? ""
        tags.season = t.season ?? 0
        tags.episode = t.episode ?? 0
        tags.summary = t.description ?? ""
        tags.releaseDate = PodSync.releaseString(t.released ?? 0)
        if MediaKind(podMedia: t.media) == .audiobook { tags.narrator = t.composer }
        var item = LibItem(id: t.dbid, dbid: t.dbid, tags: tags, kind: MediaKind(podMedia: t.media))
        item.lengthMs = t.lengthMs
        item.size = t.size
        item.filetype = t.filetype
        item.bitrate = t.bitrate
        item.samplerate = t.samplerate
        item.artworkID = t.artworkID
        item.hasArtwork = t.hasArtwork != 0
        item.ipodPath = t.path.isEmpty ? nil : t.path
        item.hasLyrics = (t.lyrics ?? 0) != 0
        if let ta = t.timeAdded, ta > 0 { item.addedAt = Date(timeIntervalSince1970: TimeInterval(ta)) }
        return item
    }

    /// Зводить свіжо прочитаний iPod з копією: незбережені правки лишаються, решта — як на iPod.
    func merge(_ info: PodSync.Info, mount: URL) {
        var old: [String: LibItem] = [:]
        for i in copy.items { if let d = i.dbid { old[d] = i } }
        var items: [LibItem] = []
        for t in info.tracks {
            var fresh = Self.item(from: t)
            if let o = old[t.dbid] {
                fresh.coverFile = o.coverFile
                fresh.originalTags = o.originalTags
                fresh.note = o.note
                fresh.archiveFile = o.archiveFile
                fresh.originalFile = o.originalFile
                if o.state == .modified || o.state == .deleted {
                    fresh.tags = o.tags
                    fresh.state = o.state
                    fresh.newCoverFile = o.newCoverFile
                    fresh.removeCover = o.removeCover
                    fresh.lyricsPending = o.lyricsPending
                }
            }
            items.append(fresh)
        }
        items += copy.items.filter { $0.state == .added }
        let ids = Set(items.map(\.id))

        var playlists: [LibPlaylist] = []
        for p in info.playlists where p.master == 0 && p.podcasts == 0 && p.smart == 0 {
            let local = copy.playlists.first { $0.onIPodName == p.name }
            if var l = local, l.changed || l.deleted {
                l.items = l.items.filter { ids.contains($0) }
                playlists.append(l)
            } else {
                playlists.append(LibPlaylist(id: local?.id ?? UUID(), name: p.name, onIPodName: p.name, items: p.tracks.filter { ids.contains($0) }))
            }
        }
        playlists += copy.playlists.filter { $0.onIPodName == nil && !$0.deleted }

        copy.items = items
        copy.playlists = playlists
        copy.device = info.device
        copy.name = info.playlists.first { $0.master != 0 }?.name ?? mount.lastPathComponent
        if let sp = PodSync.volumeSpace(mount) { copy.capacity = sp.capacity; copy.free = sp.free }
        copy.readAt = Date()
        saveCopy()
    }

    /// Обкладинки з iPod у кеш, щоб бачити альбоми навіть без iPod.
    func loadCovers(_ mount: URL) async {
        let missing = copy.items.contains { $0.hasArtwork && ($0.coverFile.map { !FileManager.default.fileExists(atPath: $0) } ?? true) }
        guard missing else { return }
        busy = "Читаю обкладинки з iPod…"
        let dir = Paths.covers.appendingPathComponent("ipod-\(copy.device?.firewireGuid.filter(\.isHexDigit) ?? "default")", isDirectory: true)
        do {
            let map = try await PodSync.exportCovers(mount: mount, into: dir, size: 240)
            for i in copy.items.indices {
                if let d = copy.items[i].dbid, let path = map[d] { copy.items[i].coverFile = path }
            }
            saveCopy()
        } catch {
            log("Обкладинки з iPod не прочитано: \(error.localizedDescription)", error: true)
        }
    }

    /// Пропозиції автоперевірки для того, що вже лежить на iPod.
    func computeSuggestions() {
        let candidates = copy.visible.filter { $0.state == .synced && ($0.kind == .music || $0.kind == .musicVideo) }
        let result = TagPolisher.polishLibrary(candidates.map { ($0.id, $0.tags, $0.kind) })
        polishSuggestions = result
        // Простота: виправляємо одразу, а скасувати можна одним натиском.
        if !result.isEmpty, Pref.d.object(forKey: Pref.autoPolish) as? Bool ?? true {
            applySuggestions(auto: true)
        }
    }

    func applySuggestions(auto: Bool = false) {
        guard !polishSuggestions.isEmpty else { return }
        pushUndo("Автоперевірка тегів")
        var n = 0
        for (id, t) in polishSuggestions {
            guard let i = copy.index(id) else { continue }
            copy.items[i].tags = t
            if copy.items[i].state == .synced { copy.items[i].state = .modified }
            n += 1
        }
        polishSuggestions = [:]
        saveCopy()
        autoPolished = n
        log("Автоперевірка: виправлено теги в \(n) трек(ах).")
    }

    /// Перевірити все ще раз (кнопка в меню): шліфує всю бібліотеку, з можливістю скасувати.
    func polishEverything() {
        let all = copy.visible.filter { $0.kind == .music || $0.kind == .musicVideo }
        let result = TagPolisher.polishLibrary(all.map { ($0.id, $0.tags, $0.kind) })
        guard !result.isEmpty else { alert = "Усе вже чисто: виправляти нічого."; return }
        polishSuggestions = result
        applySuggestions()
    }

    // MARK: - Правки

    /// Змінює теги вибраних елементів. Автоперевірка знаків і фітів — одразу.
    func editTags(_ ids: [String], label: String, _ change: (inout TrackTags) -> Void) {
        guard !ids.isEmpty else { return }
        pushUndo(label)
        let known = knownArtists
        for id in ids {
            guard let i = copy.index(id) else { continue }
            var t = copy.items[i].tags
            change(&t)
            t = TagPolisher.polish(t, kind: copy.items[i].kind, known: known)
            guard t != copy.items[i].tags else { continue }
            copy.items[i].tags = t
            if copy.items[i].state == .synced { copy.items[i].state = .modified }
        }
        saveCopy()
        if let first = ids.first { keepOpenedAlbum(containing: first) }
    }

    func setKind(_ ids: [String], _ kind: MediaKind) {
        pushUndo("Тип: \(kind.title)")
        for id in ids {
            guard let i = copy.index(id), copy.items[i].kind.isVideo == kind.isVideo else { continue }
            copy.items[i].kind = kind
            if copy.items[i].state == .synced { copy.items[i].state = .modified }
        }
        saveCopy()
    }

    /// Обкладинка для вибраного і всього того самого альбому.
    func setCover(_ ids: [String], data: Data, wholeAlbum: Bool = true) {
        guard let jpeg = ImageUtil.normalizedCover(data, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)),
              let path = ImageUtil.saveCover(jpeg, name: "cover-\(UUID().uuidString)") else {
            alert = "Не вдалося відкрити цю картинку."
            return
        }
        pushUndo("Обкладинка")
        let keys = Set(ids.compactMap { copy.item($0) }.filter { !$0.tags.album.isEmpty }.map(\.albumKey))
        for i in copy.items.indices where copy.items[i].state != .deleted {
            let it = copy.items[i]
            guard ids.contains(it.id) || (wholeAlbum && !it.tags.album.isEmpty && keys.contains(it.albumKey)) else { continue }
            copy.items[i].newCoverFile = path
            copy.items[i].coverFile = path
            copy.items[i].removeCover = false
            if it.state == .synced { copy.items[i].state = .modified }
        }
        saveCopy()
    }

    func removeCover(_ ids: [String]) {
        pushUndo("Прибрати обкладинку")
        for id in ids {
            guard let i = copy.index(id) else { continue }
            copy.items[i].newCoverFile = nil
            copy.items[i].coverFile = nil
            copy.items[i].removeCover = copy.items[i].dbid != nil
            if copy.items[i].state == .synced { copy.items[i].state = .modified }
        }
        saveCopy()
    }

    /// Видалити з iPod (при синхронізації). Нові, ще не закинуті, просто зникають з копії.
    func deleteItems(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        pushUndo("Видалити \(ids.count)")
        let set = Set(ids)
        copy.items.removeAll { set.contains($0.id) && $0.state == .added }
        for i in copy.items.indices where set.contains(copy.items[i].id) { copy.items[i].state = .deleted }
        for p in copy.playlists.indices where copy.playlists[p].items.contains(where: set.contains) {
            copy.playlists[p].items.removeAll(where: set.contains)
            copy.playlists[p].changed = true
        }
        saveCopy()
    }

    /// Скасувати зміни конкретних елементів (повернути, як на iPod) — для видалених, щоб «передумати».
    func restoreDeleted(_ ids: [String]) {
        pushUndo("Повернути")
        for id in ids { if let i = copy.index(id), copy.items[i].state == .deleted { copy.items[i].state = .modified } }
        saveCopy()
    }

    // MARK: - Плейлисти

    func uniquePlaylistName(_ base: String) -> String {
        let names = Set(copy.playlists.filter { !$0.deleted }.map { $0.name.lowercased() })
        if !names.contains(base.lowercased()) { return base }
        var n = 2
        while names.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    @discardableResult
    func newPlaylist(name: String = "Новий плейлист", with ids: [String] = [], select: Bool = true) -> UUID {
        pushUndo("Новий плейлист")
        let p = LibPlaylist(name: uniquePlaylistName(name.trimmed.isEmpty ? "Новий плейлист" : name.trimmed), onIPodName: nil, items: ids, changed: true)
        copy.playlists.append(p)
        saveCopy()
        if select { section = .playlist(p.id) }
        return p.id
    }

    func playlistIndex(_ id: UUID) -> Int? { copy.playlists.firstIndex { $0.id == id } }

    func renamePlaylist(_ id: UUID, to name: String) {
        guard let i = playlistIndex(id) else { return }
        let n = name.trimmed
        guard !n.isEmpty, n != copy.playlists[i].name else { return }
        pushUndo("Перейменувати плейлист")
        copy.playlists[i].name = uniquePlaylistName(n)
        copy.playlists[i].changed = true
        saveCopy()
    }

    func deletePlaylist(_ id: UUID) {
        guard let i = playlistIndex(id) else { return }
        pushUndo("Видалити плейлист")
        if copy.playlists[i].onIPodName == nil { copy.playlists.remove(at: i) } else { copy.playlists[i].deleted = true }
        if section == .playlist(id) { section = .albums }
        saveCopy()
    }

    func addToPlaylist(_ id: UUID, _ ids: [String]) {
        guard let i = playlistIndex(id) else { return }
        let new = ids.filter { !copy.playlists[i].items.contains($0) }
        guard !new.isEmpty else { return }
        pushUndo("Додати в плейлист")
        copy.playlists[i].items += new
        copy.playlists[i].changed = true
        saveCopy()
    }

    func removeFromPlaylist(_ id: UUID, _ ids: Set<String>) {
        guard let i = playlistIndex(id) else { return }
        pushUndo("Прибрати з плейлиста")
        copy.playlists[i].items.removeAll { ids.contains($0) }
        copy.playlists[i].changed = true
        saveCopy()
    }

    func movePlaylistItems(_ id: UUID, from: IndexSet, to: Int) {
        guard let i = playlistIndex(id) else { return }
        pushUndo("Порядок у плейлисті")
        copy.playlists[i].items.move(fromOffsets: from, toOffset: to)
        copy.playlists[i].changed = true
        saveCopy()
    }

    // MARK: - Збірки

    /// Власна збірка: альбом з позначкою «Збірка», своя назва й порядок. Рідний альбом запам'ятовується.
    func makeCompilation(_ ids: [String], name: String) {
        let n = name.trimmed
        guard !ids.isEmpty, !n.isEmpty else { return }
        pushUndo("Збірка «\(n)»")
        let artist = Pref.d.string(forKey: Pref.compilationAlbumArtist) ?? "Різні виконавці"
        for (k, id) in ids.enumerated() {
            guard let i = copy.index(id) else { continue }
            if copy.items[i].originalTags == nil { copy.items[i].originalTags = copy.items[i].tags }
            copy.items[i].tags.album = n
            copy.items[i].tags.albumArtist = artist
            copy.items[i].tags.compilation = true
            copy.items[i].tags.trackNumber = k + 1
            copy.items[i].tags.trackCount = ids.count
            copy.items[i].tags.discNumber = 1
            copy.items[i].tags.discCount = 1
            if copy.items[i].state == .synced { copy.items[i].state = .modified }
        }
        saveCopy()
    }

    func restoreOriginalAlbum(_ ids: [String]) {
        pushUndo("Повернути в рідний альбом")
        for id in ids {
            guard let i = copy.index(id), let o = copy.items[i].originalTags else { continue }
            copy.items[i].tags = o
            copy.items[i].originalTags = nil
            if copy.items[i].state == .synced { copy.items[i].state = .modified }
        }
        saveCopy()
    }

    // MARK: - Нові файли з імпорту

    static func filetype(for url: URL, info: AudioInfo, kind: MediaKind) -> String {
        if kind.isVideo { return "MPEG-4 video file" }
        switch url.pathExtension.lowercased() {
        case "mp3": return "MPEG audio file"
        case "m4b": return info.isLossless ? "Apple Lossless audio file" : "AAC audio book file"
        case "wav": return "WAV audio file"
        case "aif", "aiff": return "AIFF audio file"
        default: return info.isLossless ? "Apple Lossless audio file" : "AAC audio file"
        }
    }

    /// Готовий файл → нова позиція в копії iPod (на iPod піде при синхронізації).
    @discardableResult
    func addToCopy(file: URL, tags: TrackTags, kind: MediaKind, cover: Data?, playlist: String?, note: String?) async -> String {
        let info = await AudioInspector.inspect(file)
        var item = LibItem(id: "new-\(UUID().uuidString)", dbid: nil, tags: tags, kind: kind)
        item.state = .added
        item.localFile = file.path
        item.size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        let duration = info.duration > 0 ? info.duration : 0
        item.lengthMs = Int((duration * 1000).rounded())
        item.filetype = Self.filetype(for: file, info: info, kind: kind)
        item.bitrate = duration > 0 ? Int(Double(item.size) * 8 / duration / 1000) : 0
        item.samplerate = info.sampleRate > 0 ? Int(info.sampleRate) : 44_100
        if !kind.isVideo, let f = try? AVAudioFile(forReading: file) { item.samplecount = f.length }
        item.note = note
        if let cover, let path = ImageUtil.saveCover(cover, name: "cover-\(UUID().uuidString)") {
            item.newCoverFile = path
            item.coverFile = path
        }
        copy.items.append(item)
        if let name = playlist?.trimmed, !name.isEmpty {
            if let i = copy.playlists.firstIndex(where: { !$0.deleted && $0.name.lowercased() == name.lowercased() }) {
                copy.playlists[i].items.append(item.id)
                copy.playlists[i].changed = true
            } else {
                copy.playlists.append(LibPlaylist(name: name, onIPodName: nil, items: [item.id], changed: true))
            }
        }
        saveCopy()
        return item.id
    }

    // MARK: - Синхронізація

    static func backupRoot(_ copy: IPodCopy) -> URL {
        let id = copy.device?.firewireGuid.filter(\.isHexDigit) ?? ""
        let dir = Paths.appSupport.appendingPathComponent("Backups/\(id.isEmpty ? "ipod" : id)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Нова папка для копії бази; лишаємо п'ять останніх.
    static func newBackupDir(_ copy: IPodCopy) -> URL {
        let root = backupRoot(copy)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm-ss-SSS"
        let dir = root.appendingPathComponent(f.string(from: Date()), isDirectory: true)
        let old = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.hasDirectoryPath }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for u in old.dropLast(4) { try? FileManager.default.removeItem(at: u) }
        return dir
    }

    var backups: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: Self.backupRoot(copy), includingPropertiesForKeys: nil)) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("iTunes/iTunesDB").path) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func restoreLatestBackup() async {
        guard let mount = iPodMount, let b = backups.first else { alert = "Немає копії бази для відновлення."; return }
        busy = "Повертаю базу iPod з копії…"
        defer { busy = nil }
        do {
            try await PodSync.restore(mount: mount, backup: b)
            log("Базу iPod повернуто з копії \(b.lastPathComponent).")
            await readIPod()
        } catch {
            fail("Не вдалося повернути копію: \(error.localizedDescription)")
        }
    }

    func isDuplicate(_ item: LibItem) -> Bool {
        let key = (item.tags.title + "|" + item.tags.artist).normalizedKey
        guard !key.isEmpty else { return false }
        return copy.items.contains { o in
            o.id != item.id && o.state != .added && o.state != .deleted && o.kind == item.kind &&
            (o.tags.title + "|" + o.tags.artist).normalizedKey == key &&
            o.tags.album.normalizedKey == item.tags.album.normalizedKey &&
            abs(o.duration - item.duration) <= 2
        }
    }

    func coverFields(_ item: LibItem) -> [(String, String)] {
        if item.removeCover && item.newCoverFile == nil { return [("artworkRemove", "1")] }
        guard let f = item.newCoverFile, let d = try? Data(contentsOf: URL(fileURLWithPath: f)),
              let raw = PodSync.rawRGB(from: d, fit: item.kind.isVideo) else { return [] }
        return [("artworkRGB", raw.path), ("artworkWidth", String(raw.width)), ("artworkHeight", String(raw.height))]
    }

    func quitMusicAndSync() async {
        askQuitMusic = false
        busy = "Закриваю «Музику»…"
        let ok = await MusicBridge.quitMusic()
        busy = nil
        if ok { await sync() } else { fail("«Музика» не закрилась. Закрий її сама (⌘Q) і натисни «Синхронізувати» ще раз.") }
    }

    /// Робить iPod таким, як копія на Маку: додає, змінює, видаляє, оновлює плейлисти. Перед записом — копія бази.
    func sync() async {
        guard let mount = iPodMount else { alert = "Підключи iPod, щоб синхронізувати."; return }
        guard !isSyncing else { return }
        guard copy.hasPendingChanges else { return }
        if MusicBridge.musicRunning {
            askQuitMusic = true
            return
        }
        isSyncing = true
        busy = "Синхронізую iPod…"
        defer { isSyncing = false; busy = nil; progress = nil; Paths.cleanTemp() }

        // Місце.
        let need = copy.bytesToAdd - copy.bytesToFree
        if let sp = PodSync.volumeSpace(mount), need > 0, need > sp.free - 50_000_000 {
            fail("На iPod не вистачає місця: треба \(Fmt.bytes(need)), а вільно \(Fmt.bytes(sp.free)). Прибери щось у вкладці iPod і спробуй ще раз.")
            return
        }

        var plan = PodSync.Plan()
        plan.backupDir = Self.newBackupDir(copy).path
        var skipped: [String] = []
        var duplicates: [String] = []
        var lyricsFailed: [String] = []
        for item in copy.items {
            switch item.state {
            case .synced:
                break
            case .deleted:
                if let d = item.dbid { plan.add("delete:\(d)", [("removeFile", "1")]) }
            case .modified:
                guard let d = item.dbid else { break }
                var fields = PodSync.tagFields(item.tags, kind: item.kind) + coverFields(item)
                if item.lyricsPending == true, let p = item.ipodPath {
                    do {
                        let file = LyricsWriter.fileOnIPod(p, mount: mount)
                        try LyricsWriter.write(item.tags.lyrics, to: file)
                        fields.append(("lyricsFlag", item.tags.lyrics.trimmed.isEmpty ? "0" : "1"))
                        if let sz = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber {
                            fields.append(("fileSize", sz.stringValue))
                        }
                    } catch {
                        lyricsFailed.append("\(item.displayTitle) (\(error.localizedDescription))")
                    }
                }
                plan.add("update:\(d)", fields)
            case .added:
                guard let f = item.localFile, FileManager.default.fileExists(atPath: f) else {
                    skipped.append(item.displayTitle)
                    continue
                }
                if isDuplicate(item) { duplicates.append(item.id); continue }
                var fields: [(String, String)] = [("file", f), ("filetype", item.filetype), ("lengthMs", String(item.lengthMs)),
                                                  ("bitrate", String(item.bitrate)), ("samplerate", String(item.samplerate)),
                                                  ("samplecount", String(item.samplecount))]
                fields += PodSync.tagFields(item.tags, kind: item.kind)
                fields += coverFields(item)
                if !item.tags.lyrics.isEmpty { fields.append(("lyricsFlag", "1")) }
                plan.add("add:\(item.id)", fields)
            }
        }
        for (n, p) in copy.playlists.enumerated() {
            if p.deleted {
                if let on = p.onIPodName { plan.add("playlist:\(n)", [("name", on), ("delete", "1")]) }
                continue
            }
            guard p.changed || p.onIPodName == nil else { continue }
            let ids: [String] = p.items.compactMap { id in
                guard let it = copy.item(id), it.state != .deleted, !duplicates.contains(id) else { return nil }
                return it.state == .added ? "add:\(id)" : it.dbid
            }
            plan.add("playlist:\(n)", [("name", p.name), ("match", p.onIPodName ?? p.name), ("items", ids.joined(separator: ";"))])
        }

        // Дублікати не копіюємо вдруге.
        if !duplicates.isEmpty {
            let titles = duplicates.compactMap { copy.item($0)?.displayTitle }
            copy.items.removeAll { duplicates.contains($0.id) }
            log("Уже є на iPod, вдруге не копіюю: \(titles.joined(separator: ", ")).")
        }

        guard !plan.isEmpty else {
            saveCopy()
            if !skipped.isEmpty { fail("Не знайдено готових файлів для: \(skipped.joined(separator: ", ")). Закинь їх ще раз.") }
            return
        }

        do {
            let res = try await PodSync.apply(mount: mount, plan: plan)
            let addedIDs = Set(res.added.keys)
            // Нові треки: у плейлистах замінюємо тимчасові id на справжні, обкладинки лишаємо в кеші.
            var coverFor: [String: String] = [:]
            var filesToTrash: [String] = []
            var archiveFor: [String: (String?, String?)] = [:]
            for it in copy.items where addedIDs.contains(it.id) {
                if let dbid = res.added[it.id], let c = it.newCoverFile ?? it.coverFile { coverFor[dbid] = c }
                if let dbid = res.added[it.id] { archiveFor[dbid] = (it.archiveFile, it.originalFile) }
                if let f = it.localFile { filesToTrash.append(f) }
            }
            for i in copy.playlists.indices {
                copy.playlists[i].items = copy.playlists[i].items.map { res.added[$0] ?? $0 }
                copy.playlists[i].onIPodName = copy.playlists[i].name
                copy.playlists[i].changed = false
            }
            copy.playlists.removeAll { $0.deleted }
            copy.items.removeAll { addedIDs.contains($0.id) || ($0.state == .deleted && $0.dbid != nil) }
            refreshArchive(copy.items.filter { $0.state == .modified })
            for i in copy.items.indices where copy.items[i].state == .modified {
                copy.items[i].state = .synced
                if let c = copy.items[i].newCoverFile { copy.items[i].coverFile = c }
                copy.items[i].newCoverFile = nil
                copy.items[i].removeCover = false
                copy.items[i].lyricsPending = nil
            }
            saveCopy()
            await readIPod()
            for i in copy.items.indices { if let d = copy.items[i].dbid, let c = coverFor[d] { copy.items[i].coverFile = c } }
            for i in copy.items.indices {
                if let d = copy.items[i].dbid, let a = archiveFor[d] { copy.items[i].archiveFile = a.0; copy.items[i].originalFile = a.1 }
            }
            saveCopy()
            if Pref.d.bool(forKey: Pref.autoDeleteAfterVerify) {
                // Файл лежить на iPod (помічник це перевірив при копіюванні) — готову копію на Маку прибираємо в Кошик.
                for f in filesToTrash { try? FileManager.default.trashItem(at: URL(fileURLWithPath: f), resultingItemURL: nil) }
            }
            var parts: [String] = []
            if res.addedCount > 0 { parts.append("додано \(res.addedCount)") }
            if res.updated > 0 { parts.append("змінено \(res.updated)") }
            if res.deleted > 0 { parts.append("видалено \(res.deleted)") }
            if res.playlists > 0 { parts.append("плейлистів \(res.playlists)") }
            let summary = "iPod синхронізовано: " + (parts.isEmpty ? "без змін" : parts.joined(separator: ", ")) + "."
            log(summary)
            for e in res.errors { log(e, error: true) }
            if !lyricsFailed.isEmpty {
                log("Тексти не записано: \(lyricsFailed.joined(separator: ", ")).", error: true)
                lyricsNote = "Не вдалося записати тексти для \(lyricsFailed.count) пісень. Подробиці в «Історії»."
            }
            if !skipped.isEmpty { log("Пропущено (немає файлу на Маку): \(skipped.joined(separator: ", ")).", error: true) }
            notify("PodDrop", summary + (res.errors.isEmpty ? "" : " Є зауваження в «Історії»."))
            if !res.errors.isEmpty { alert = summary + "\n\n" + res.errors.prefix(5).joined(separator: "\n") }
        } catch {
            fail("Синхронізація не вдалася: \(error.localizedDescription)\n\nКопію бази iPod збережено, її можна повернути в Налаштуваннях → iPod.")
            await readIPod()
        }
    }

    /// Вийняти iPod. Якщо є незбережені зміни — спершу синхронізуємо.
    func eject() async {
        guard let mount = iPodMount else { return }
        if copy.hasPendingChanges { await sync() }
        guard !copy.hasPendingChanges || iPodMount == nil else { return }
        do {
            try PodSync.eject(mount)
            iPodMount = nil
            log("iPod вийнято, його можна від'єднувати.")
        } catch {
            fail("Не вдалося вийняти iPod: \(error.localizedDescription). Закрий програми, що його використовують, і спробуй ще раз.")
        }
    }

    /// Файли на iPod, яких немає в базі (наприклад, після висмикнутого кабелю). Прибирає їх.
    func cleanOrphans() async {
        guard let mount = iPodMount else { return }
        busy = "Шукаю зайві файли на iPod…"
        defer { busy = nil }
        do {
            let found = try await PodSync.orphans(mount: mount, remove: false)
            guard !found.files.isEmpty else { alert = "Зайвих файлів на iPod немає."; return }
            _ = try await PodSync.orphans(mount: mount, remove: true)
            log("Прибрано з iPod \(found.files.count) зайвих файлів (\(Fmt.bytes(found.bytes))).")
            alert = "Прибрано \(found.files.count) зайвих файлів, звільнено \(Fmt.bytes(found.bytes))."
            if let sp = PodSync.volumeSpace(mount) { copy.free = sp.free; saveCopy() }
        } catch {
            fail("Не вдалося перевірити файли: \(error.localizedDescription)")
        }
    }
}

// MARK: - Тексти пісень для того, що вже на iPod

extension AppState {
    /// Текст, введений чи знайдений вручну в «Інформації».
    func setLyrics(_ id: String, _ text: String) {
        guard let i = copy.index(id) else { return }
        pushUndo("Текст пісні")
        copy.items[i].tags.lyrics = text
        switch copy.items[i].state {
        case .added:
            if let f = copy.items[i].localFile { try? LyricsWriter.write(text, to: URL(fileURLWithPath: f)) }
        case .synced, .modified:
            copy.items[i].lyricsPending = true
            copy.items[i].state = .modified
        case .deleted: break
        }
        saveCopy()
    }

    /// «Знайти тексти»: підтягує тексти для вибраних пісень без тексту; вони запишуться на iPod при синхронізації.
    func findLyrics(_ ids: [String], force: Bool = false) async {
        let targets = ids.compactMap { copy.item($0) }.filter { item in
            item.kind == .music && item.state != .deleted &&
            (force || (item.tags.lyrics.isEmpty && item.hasLyrics != true))
        }
        guard !targets.isEmpty else {
            lyricsNote = "У цих пісень тексти вже є."
            return
        }
        pushUndo("Тексти пісень")
        var found = 0
        for (n, item) in targets.enumerated() {
            busy = "Шукаю тексти… \(n + 1) з \(targets.count)"
            progress = Double(n) / Double(targets.count)
            let plainTitle = item.tags.title.replacingOccurrences(of: #"\s*\((feat|ft)\.?[^)]*\)"#, with: "", options: [.regularExpression, .caseInsensitive])
            let artist = item.tags.albumArtist.isEmpty ? item.tags.artist : item.tags.albumArtist
            var text = await Lyrics.find(artist: item.tags.artist, title: plainTitle, album: item.tags.album, duration: item.duration)
            if text == nil, artist != item.tags.artist {
                text = await Lyrics.find(artist: artist, title: plainTitle, album: item.tags.album, duration: item.duration)
            }
            guard let text, let i = copy.index(item.id) else { continue }
            copy.items[i].tags.lyrics = text
            switch copy.items[i].state {
            case .added:
                if let f = copy.items[i].localFile { try? LyricsWriter.write(text, to: URL(fileURLWithPath: f)) }
            case .synced, .modified:
                copy.items[i].lyricsPending = true
                copy.items[i].state = .modified
            case .deleted:
                break
            }
            found += 1
        }
        busy = nil
        progress = nil
        saveCopy()
        let missed = targets.count - found
        lyricsNote = found == 0
            ? "Текстів не знайдено ні для однієї з \(targets.count) пісень."
            : "Знайдено тексти: \(found) з \(targets.count)." + (missed > 0 ? " Для \(missed) текстів немає в базі." : "") + " Вони запишуться на iPod при синхронізації."
        log("Тексти: знайдено \(found) з \(targets.count).")
    }
}
