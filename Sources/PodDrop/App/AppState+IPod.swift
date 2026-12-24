import Foundation
import AppKit

extension AppState {
    /// iPod з'явився чи зник як диск (незалежно від «Музики»).
    func iPodDiskChanged(_ url: URL?) async {
        let was = iPodDisk
        iPodDisk = url
        if let url, was == nil {
            log("Диск iPod «\(url.lastPathComponent)» підключено.")
            if iPodName == nil { await refreshIPod() }
        } else if url == nil, was != nil {
            log("Диск iPod відключено.")
        }
    }

    func iPodChanged(_ name: String?) async {
        let was = iPodName
        iPodName = name
        if let name, was == nil {
            log("Підключено iPod «\(name)».")
            await refreshIPod()
            await applyPendingTagSync()
            if Pref.d.bool(forKey: Pref.autoSyncOnConnect), !queued.isEmpty { await syncQueue() }
        } else if name == nil, let was {
            log("iPod «\(was)» відключено.")
        }
    }

    // MARK: - Чому iPod не видно

    /// Перевіряє все по черзі: диск iPod, «Музика», дозвіл, джерела. Результат — у iPodDiagnostics.
    func diagnoseIPod(ask: Bool = true) async {
        var lines: [String] = []
        let vol = IPodMonitor.iPodVolume()
        lines.append(vol.map { "Диск iPod: знайдено «\($0.lastPathComponent)»." } ?? "Диск iPod: не знайдено. Увімкни на iPod «Керувати музикою вручну» (у «Музиці» або Finder), тоді він підключається як диск.")
        let running = IPodMonitor.musicRunning
        lines.append(running ? "«Музика»: запущена." : "«Музика»: не запущена, запускаю.")
        if !running { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Music.app")); try? await Task.sleep(nanoseconds: 4_000_000_000) }
        let perm = await Task.detached { MusicBridge.automationPermission(ask: ask) }.value
        switch perm {
        case .granted: lines.append("Дозвіл керувати «Музикою»: є.")
        case .denied: lines.append("Дозвіл керувати «Музикою»: ЗАБОРОНЕНО. Системні параметри → Конфіденційність і безпека → Автоматизація → PodDrop → увімкни «Музика».")
        case .notRunning: lines.append("Дозвіл: не вдалося перевірити, «Музика» не відповідає.")
        case .unknown(let c): lines.append("Дозвіл: невідомо (код \(c)).")
        }
        do {
            let src = try await MusicBridge.listSources()
            lines.append("Джерела в «Музиці»: \(src.isEmpty ? "жодного" : src).")
        } catch {
            lines.append("Джерела в «Музиці»: помилка — \(error.localizedDescription)")
        }
        do {
            let name = try await MusicBridge.findIPod(volumeName: vol?.lastPathComponent)
            lines.append(name.map { "iPod у «Музиці»: «\($0)»." } ?? "iPod у «Музиці»: серед джерел не знайдено.")
            if let name, iPodName == nil { await iPodChanged(name) }
        } catch {
            lines.append("iPod у «Музиці»: помилка — \(error.localizedDescription)")
        }
        iPodDiagnostics = lines.joined(separator: "\n")
        log("Перевірка iPod: " + lines.joined(separator: " "))
    }

    func openAutomationSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(u) }
    }

    // MARK: - Читання iPod і зіставлення з базою

    func refreshIPod() async {
        guard iPodConnected else { return }
        busy = "Читаю вміст iPod…"
        defer { busy = nil }
        // Без «Музики» читаємо базу прямо з диска iPod.
        if iPodName == nil, let vol = iPodDisk {
            do {
                var snap = try IPodDatabase.snapshot(volume: vol)
                match(&snap)
                db.lastSnapshot = snap
                lastDBRead = IPodDatabase.modificationDate(vol)
                save()
            } catch {
                fail(error.localizedDescription)
            }
            return
        }
        do {
            var snap = try await MusicBridge.snapshot()
            match(&snap)
            db.lastSnapshot = snap
            save()
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// Шукає кожен трек iPod у базі програми: за ID, а як ні — за назвою, виконавцем і тривалістю.
    func match(_ snap: inout IPodSnapshot) {
        var byPID: [String: Int] = [:]
        var byKey: [String: [Int]] = [:]
        for (i, r) in db.tracks.enumerated() {
            if let p = r.iPodPersistentID { byPID[p] = i }
            byKey[(r.tags.title + "|" + r.tags.artist).normalizedKey, default: []].append(i)
        }
        var seen = Set<UUID>()
        for ti in snap.tracks.indices {
            let t = snap.tracks[ti]
            var idx = byPID[t.persistentID]
            if idx == nil {
                idx = byKey[(t.name + "|" + t.artist).normalizedKey]?.first { i in
                    !seen.contains(db.tracks[i].id) && (db.tracks[i].duration == 0 || abs(db.tracks[i].duration - t.duration) <= 3)
                }
            }
            guard let i = idx else { continue }
            seen.insert(db.tracks[i].id)
            snap.tracks[ti].matchedRecordID = db.tracks[i].id
            db.tracks[i].iPodPersistentID = t.persistentID
            db.tracks[i].location = .onIPod
            db.tracks[i].playlists = snap.playlists.filter { $0.trackIDs.contains(t.persistentID) }.map(\.name)
        }
        // Що раніше було на iPod, а тепер зникло.
        for i in db.tracks.indices where db.tracks[i].location == .onIPod && !seen.contains(db.tracks[i].id) {
            db.tracks[i].iPodPersistentID = nil
            if let p = db.tracks[i].processedPath, FileManager.default.fileExists(atPath: p) {
                db.tracks[i].location = .onlyMac
            } else {
                db.tracks[i].location = .failed
                db.tracks[i].lastError = "Трека вже немає ні на iPod, ні на Маку."
            }
        }
    }

    // MARK: - Черга → iPod

    func syncQueue() async {
        guard !isSyncing else { return }
        if iPodName == nil, iPodDisk != nil { await prepareManualTransfer(); return }
        guard let source = iPodName else { alert = "Підключи iPod, і черга закинеться сама."; return }
        let items = queued.filter { $0.libraryPersistentID != nil }
        guard !items.isEmpty else { return }
        if let free = db.lastSnapshot?.freeSpace, free > 0, queuedSize > free - 200_000_000 {
            fail("На iPod не вистачає місця: треба \(Fmt.bytes(queuedSize)), вільно \(Fmt.bytes(free)).")
            return
        }
        isSyncing = true
        defer { isSyncing = false; busy = nil; progress = nil }

        var copied = 0
        for (n, rec) in items.enumerated() {
            busy = "Закидаю на iPod \(n + 1) з \(items.count): \(rec.displayTitle)"
            progress = Double(n) / Double(items.count)
            do {
                let pid = try await MusicBridge.copyToIPod(libraryPID: rec.libraryPersistentID!, source: source, playlists: rec.playlists)
                update(rec.id) { $0.iPodPersistentID = pid; $0.lastError = nil }
                copied += 1
            } catch {
                update(rec.id) { $0.lastError = error.localizedDescription }
                log("Не вдалося закинути «\(rec.displayTitle)»: \(error.localizedDescription)", error: true)
            }
        }
        save()
        // Перевіряємо, що все справді на iPod, і тільки тоді прибираємо з Мака.
        await refreshIPod()
        let verified = items.filter { record($0.id)?.location == .onIPod }
        log("На iPod закинуто і перевірено: \(verified.count) з \(items.count).")
        if Pref.d.bool(forKey: Pref.autoDeleteAfterVerify) {
            for rec in verified { await removeFromMac(rec.id) }
        }
        save()
        if copied > 0 { notify("PodDrop", "На iPod: \(verified.count) трек(ів).") }
    }

    // MARK: - Закидання без доступу «Музики» до iPod

    static let transferPlaylist = "PodDrop → iPod"

    /// «Музика» не дає програмі писати на iPod, тож готуємо плейлист у «Музиці», а перетягує його Paul.
    /// Потім програма сама читає базу iPod з диска, перевіряє, що треки там, і прибирає їх з Мака.
    func prepareManualTransfer() async {
        let items = queued.filter { $0.libraryPersistentID != nil }
        guard !items.isEmpty else { return }
        if let free = db.lastSnapshot?.freeSpace, free > 0, queuedSize > free - 200_000_000 {
            fail("На iPod не вистачає місця: треба \(Fmt.bytes(queuedSize)), вільно \(Fmt.bytes(free)).")
            return
        }
        busy = "Готую плейлист для iPod у «Музиці»…"
        defer { busy = nil }
        do {
            try await MusicBridge.prepareTransferPlaylist(name: Self.transferPlaylist, pids: items.compactMap(\.libraryPersistentID))
            transferPending = true
            log("Плейлист «\(Self.transferPlaylist)» готовий: \(items.count) трек(ів). Перетягни його треки на iPod у «Музиці».")
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// Після перетягування: читаємо базу з диска, позначаємо, що вже на iPod, і прибираємо з Мака.
    func verifyManualTransfer() async {
        let before = queued.map(\.id)
        await refreshIPod()
        let verified = before.filter { record($0)?.location == .onIPod }
        let left = before.count - verified.count
        log("Перевірено на iPod: \(verified.count) з \(before.count).")
        if Pref.d.bool(forKey: Pref.autoDeleteAfterVerify) {
            for id in verified { await removeFromMac(id) }
        }
        if left == 0 {
            transferPending = false
            try? await MusicBridge.deletePlaylistInLibrary(Self.transferPlaylist)
            if !verified.isEmpty { notify("PodDrop", "На iPod: \(verified.count) трек(ів).") }
        } else if !verified.isEmpty {
            alert = "На iPod уже \(verified.count), ще \(left) не видно. Перетягни решту і перевір ще раз."
        } else {
            alert = "Поки жодного трека з черги на iPod не видно. Перетягни їх на iPod у «Музиці» і перевір ще раз."
        }
        save()
    }

    /// Прибирає файли з Мака (у Кошик, тож їх можна повернути).
    func removeFromMac(_ id: UUID) async {
        guard let rec = record(id) else { return }
        var trashed: [String] = []
        if Pref.d.bool(forKey: Pref.removeFromMusicLibrary), let pid = rec.libraryPersistentID {
            let musicCopy = await MusicBridge.libraryLocation(pid: pid)
            try? await MusicBridge.deleteFromLibrary(pid: pid)
            if let m = musicCopy, m != rec.processedPath { trashed.append(m) }
            update(id) { $0.libraryPersistentID = nil }
        }
        if let p = rec.processedPath { trashed.append(p) }
        if Pref.d.bool(forKey: Pref.trashOriginals), let s = rec.sourcePath { trashed.append(s) }
        for path in trashed where FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        }
        update(id) { $0.processedPath = nil }
    }

    /// Видаляє треки, яких немає на iPod: прибирає з бібліотеки «Музики» і кладе готові файли в Кошик.
    /// Файли, які ти кидав у програму, не чіпає. Треки, що вже на iPod, лишаються на iPod.
    func deleteFromMac(_ ids: [UUID]) async {
        var n = 0
        busy = "Видаляю з Мака…"
        for id in ids {
            guard let rec = record(id), rec.location != .onIPod else { continue }
            if let pid = rec.libraryPersistentID {
                let musicCopy = await MusicBridge.libraryLocation(pid: pid)
                do { try await MusicBridge.deleteFromLibrary(pid: pid) }
                catch { log("«Музика» не видалила «\(rec.displayTitle)»: \(error.localizedDescription)", error: true) }
                if let m = musicCopy, m != rec.processedPath, FileManager.default.fileExists(atPath: m) {
                    try? FileManager.default.trashItem(at: URL(fileURLWithPath: m), resultingItemURL: nil)
                }
            }
            if let p = rec.processedPath, FileManager.default.fileExists(atPath: p) {
                try? FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil)
            }
            for ci in db.compilations.indices { db.compilations[ci].trackIDs.removeAll { $0 == id } }
            db.tracks.removeAll { $0.id == id }
            n += 1
        }
        busy = nil
        save()
        if n > 0 { log("Видалено з Мака: \(n) трек(ів). Файли в Кошику.") }
    }

    /// Прибрати з черги: трек лишається на Маку, на iPod не піде.
    func moveToMacOnly(_ ids: [UUID]) {
        for id in ids { update(id) { if $0.location == .queued { $0.location = .onlyMac } } }
        save()
    }

    /// Зміна тегів для кількох треків одразу. Порожні поля не чіпаються.
    func bulkEditTags(_ ids: [UUID], title: String, artist: String, album: String, albumArtist: String, year: String, genre: String, cover: Data?) {
        for id in ids {
            update(id) { r in
                if ids.count == 1, !title.trimmed.isEmpty { r.tags.title = title.trimmed }
                if !artist.trimmed.isEmpty { r.tags.artist = artist.trimmed }
                if !album.trimmed.isEmpty { r.tags.album = album.trimmed }
                if !albumArtist.trimmed.isEmpty { r.tags.albumArtist = albumArtist.trimmed }
                if !year.trimmed.isEmpty { r.tags.year = year.trimmed }
                if !genre.trimmed.isEmpty { r.tags.genre = genre.trimmed }
            }
        }
        if let cover, let jpeg = ImageUtil.normalizedCover(cover, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)),
           let path = ImageUtil.saveCover(jpeg, name: "bulk-\(UUID().uuidString)") {
            for id in ids { update(id) { $0.coverFile = path } }
        }
        save()
        log("Змінено теги: \(ids.count) трек(ів).")
        Task {
            busy = "Записую теги…"
            for id in ids { await applyTags(id) }
            busy = nil
        }
    }

    /// Прибрати з iPod, але лишити на Маку (тільки для треків, чиї файли ще на Маку).
    func removeFromIPodKeepMac(_ pids: [String]) async {
        var moved = 0, skipped = 0
        await iPodAction("Прибираю з iPod…") { [self] src in
            for pid in pids {
                guard let rec = db.tracks.first(where: { $0.iPodPersistentID == pid }),
                      let p = rec.processedPath, FileManager.default.fileExists(atPath: p), rec.libraryPersistentID != nil else {
                    skipped += 1; continue
                }
                try await MusicBridge.deleteFromIPod(pid: pid, source: src)
                update(rec.id) { $0.iPodPersistentID = nil; $0.location = .onlyMac }
                moved += 1
            }
        }
        save()
        if moved > 0 { log("Прибрано з iPod і лишено на Маку: \(moved).") }
        if skipped > 0 { alert = "\(skipped) трек(ів) уже немає на Маку, тож їх не прибрано з iPod, щоб вони не зникли назовсім." }
    }

    /// Видалити зовсім: з iPod і з Мака (файли в Кошик).
    func deleteEverywhere(_ pids: [String]) async {
        let recIDs = pids.compactMap { pid in db.tracks.first { $0.iPodPersistentID == pid }?.id }
        await deleteFromIPod(pids)
        for id in recIDs { update(id) { $0.location = .onlyMac; $0.iPodPersistentID = nil } }
        await deleteFromMac(recIDs)
    }

    func enqueue(_ ids: [UUID]) {
        for id in ids { update(id) { if $0.libraryPersistentID != nil { $0.location = .queued } } }
        save()
        if iPodConnected { Task { await syncQueue() } }
    }

    // MARK: - Дії у вікні iPod

    func ensureRecord(for t: IPodTrack) -> UUID {
        if let id = t.matchedRecordID, record(id) != nil { return id }
        var tags = TrackTags()
        tags.title = t.name; tags.artist = t.artist; tags.album = t.album; tags.albumArtist = t.albumArtist; tags.compilation = t.compilation
        var rec = TrackRecord(tags: tags)
        rec.duration = t.duration
        rec.fileSize = t.size
        rec.iPodPersistentID = t.persistentID
        rec.location = .onIPod
        db.tracks.append(rec)
        if let si = db.lastSnapshot?.tracks.firstIndex(where: { $0.persistentID == t.persistentID }) {
            db.lastSnapshot?.tracks[si].matchedRecordID = rec.id
        }
        save()
        return rec.id
    }

    func iPodAction(_ title: String, _ body: @escaping (String) async throws -> Void) async {
        guard let source = iPodName else {
            alert = iPodDisk != nil
                ? "«Музика» не дає програмам змінювати iPod на сучасній macOS. Це можна зробити в самій «Музиці»: вибери iPod у бічній панелі."
                : "Ці зміни можна робити лише з підключеним iPod."
            return
        }
        busy = title
        do { try await body(source) } catch { fail(error.localizedDescription) }
        busy = nil
        await refreshIPod()
    }

    func moveTrack(_ pid: String, from: String?, to: String) async {
        await iPodAction("Переношу трек у «\(to)»…") { src in
            try await MusicBridge.addToPlaylist(pid: pid, playlist: to, source: src)
            if let from { try await MusicBridge.removeFromPlaylist(pid: pid, playlist: from, source: src) }
        }
    }

    func removeFromPlaylist(_ pid: String, playlist: String) async {
        await iPodAction("Прибираю з плейлиста…") { src in try await MusicBridge.removeFromPlaylist(pid: pid, playlist: playlist, source: src) }
    }

    func deleteFromIPod(_ pids: [String]) async {
        await iPodAction("Видаляю з iPod…") { src in
            for p in pids { try await MusicBridge.deleteFromIPod(pid: p, source: src) }
        }
        log("Видалено з iPod: \(pids.count) трек(ів).")
    }

    func createIPodPlaylist(_ name: String) async {
        await iPodAction("Створюю плейлист…") { src in try await MusicBridge.createPlaylist(name, source: src) }
    }

    func deleteIPodPlaylist(_ name: String) async {
        await iPodAction("Видаляю плейлист…") { src in try await MusicBridge.deletePlaylist(name, source: src) }
    }

    func renameIPodPlaylist(_ name: String, to new: String) async {
        await iPodAction("Перейменовую плейлист…") { src in try await MusicBridge.renamePlaylist(name, to: new, source: src) }
    }
}
