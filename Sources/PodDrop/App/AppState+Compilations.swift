import Foundation
import AppKit

/// Власні збірки: на iPod це альбом із позначкою «Збірка», своєю обкладинкою і порядком треків,
/// тож він живе в Cover Flow. Рідний альбом кожного треку зберігається в базі, щоб його повернути.
extension AppState {
    func compilation(_ id: UUID) -> Compilation? { db.compilations.first { $0.id == id } }

    @discardableResult
    func createCompilation(_ name: String) -> UUID {
        let c = Compilation(name: name.trimmed.isEmpty ? "Нова збірка" : name.trimmed)
        db.compilations.append(c)
        log("Створено збірку «\(c.name)».")
        save()
        return c.id
    }

    func attachToCompilation(named name: String, recordID: UUID) {
        let cid = db.compilations.first { $0.name == name }?.id ?? createCompilation(name)
        addTracks([recordID], to: cid)
    }

    func addTracks(_ ids: [UUID], to cid: UUID) {
        guard let ci = db.compilations.firstIndex(where: { $0.id == cid }) else { return }
        for id in ids {
            // Якщо трек був в іншій збірці — переїжджає звідти.
            if let old = record(id)?.compilationID, old != cid, let oi = db.compilations.firstIndex(where: { $0.id == old }) {
                db.compilations[oi].trackIDs.removeAll { $0 == id }
                Task { await renumber(old) }
            }
            if !db.compilations[ci].trackIDs.contains(id) { db.compilations[ci].trackIDs.append(id) }
            update(id) { r in
                if r.originalTags == nil { r.originalTags = r.tags; r.originalCoverFile = r.coverFile }
                r.compilationID = cid
            }
        }
        // Якщо в збірки ще немає обкладинки — беремо від першого треку.
        if db.compilations[ci].coverFile == nil, let first = db.compilations[ci].trackIDs.first, let cover = record(first)?.coverFile,
           let data = try? Data(contentsOf: URL(fileURLWithPath: cover)) {
            db.compilations[ci].coverFile = ImageUtil.saveCover(data, name: "comp-\(cid.uuidString)")
        }
        save()
        Task { await renumber(cid) }
    }

    func removeTracks(_ ids: [UUID], from cid: UUID) {
        guard let ci = db.compilations.firstIndex(where: { $0.id == cid }) else { return }
        db.compilations[ci].trackIDs.removeAll { ids.contains($0) }
        for id in ids {
            update(id) { r in
                if let orig = r.originalTags { r.tags = orig }
                if let oc = r.originalCoverFile { r.coverFile = oc }
                r.originalTags = nil
                r.originalCoverFile = nil
                r.compilationID = nil
            }
        }
        save()
        Task {
            for id in ids { await applyTags(id) }
            await renumber(cid)
        }
    }

    func moveTracks(in cid: UUID, from: IndexSet, to: Int) {
        guard let ci = db.compilations.firstIndex(where: { $0.id == cid }) else { return }
        db.compilations[ci].trackIDs.move(fromOffsets: from, toOffset: to)
        save()
        Task { await renumber(cid) }
    }

    func renameCompilation(_ cid: UUID, to name: String) {
        guard let ci = db.compilations.firstIndex(where: { $0.id == cid }), !name.trimmed.isEmpty else { return }
        db.compilations[ci].name = name.trimmed
        save()
        Task { await renumber(cid) }
    }

    func setCompilationCover(_ cid: UUID, imageData: Data) {
        guard let ci = db.compilations.firstIndex(where: { $0.id == cid }),
              let jpeg = ImageUtil.normalizedCover(imageData, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)) else { return }
        db.compilations[ci].coverFile = ImageUtil.saveCover(jpeg, name: "comp-\(cid.uuidString)-\(Int(Date().timeIntervalSince1970))")
        save()
        Task { await renumber(cid) }
    }

    func deleteCompilation(_ cid: UUID) {
        guard let c = compilation(cid) else { return }
        removeTracks(c.trackIDs, from: cid)
        db.compilations.removeAll { $0.id == cid }
        log("Збірку «\(c.name)» розібрано, треки повернулися в рідні альбоми.")
        save()
    }

    /// Переписує теги всіх треків збірки: назва альбому, «Збірка», порядок, обкладинка.
    func renumber(_ cid: UUID) async {
        guard let c = compilation(cid) else { return }
        let albumArtist = Pref.d.string(forKey: Pref.compilationAlbumArtist) ?? "Різні виконавці"
        for (i, id) in c.trackIDs.enumerated() {
            update(id) { r in
                r.tags.album = c.name
                r.tags.albumArtist = albumArtist
                r.tags.compilation = true
                r.tags.trackNumber = i + 1
                r.tags.trackCount = c.trackIDs.count
                r.tags.discNumber = 1
                r.tags.discCount = 1
                if let cover = c.coverFile { r.coverFile = cover }
            }
        }
        save()
        busy = "Оновлюю збірку «\(c.name)»…"
        for id in c.trackIDs { await applyTags(id) }
        busy = nil
    }

    /// Записує теги треку всюди, де він є: у файл на Маку, у «Музику», і на iPod через «Музику».
    func applyTags(_ id: UUID) async {
        guard let r = record(id) else { return }
        let coverData = r.coverFile.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
        if let p = r.processedPath, FileManager.default.fileExists(atPath: p),
           ["m4a", "m4b", "m4v"].contains(URL(fileURLWithPath: p).pathExtension.lowercased()) {
            do { try MP4Tagger.write(tags: r.tags, cover: coverData, kind: r.kind, to: URL(fileURLWithPath: p)) }
            catch { log("Теги у файлі «\(r.displayTitle)»: \(error.localizedDescription)", error: true) }
        }
        if let pid = r.libraryPersistentID {
            try? await MusicBridge.setTags(r.tags, kind: r.kind, pid: pid, onIPod: nil, coverPath: r.coverFile)
        }
        if let ipid = r.iPodPersistentID {
            if let src = iPodName {
                do {
                    try await MusicBridge.setTags(r.tags, kind: r.kind, pid: ipid, onIPod: src, coverPath: r.coverFile)
                    update(id) { $0.needsTagSync = false }
                } catch {
                    update(id) { $0.needsTagSync = true }
                }
            } else {
                // iPod не підключений: зробимо при наступному підключенні.
                update(id) { $0.needsTagSync = true }
            }
        }
        save()
    }

    func applyPendingTagSync() async {
        let pending = db.tracks.filter { $0.needsTagSync && $0.iPodPersistentID != nil }
        guard !pending.isEmpty else { return }
        busy = "Оновлюю теги на iPod (\(pending.count))…"
        for r in pending { await applyTags(r.id) }
        busy = nil
        log("Оновлено теги на iPod: \(pending.count) трек(ів).")
        await refreshIPod()
    }
}
