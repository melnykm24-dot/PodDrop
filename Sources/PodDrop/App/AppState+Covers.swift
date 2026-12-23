import Foundation
import AppKit
import UniformTypeIdentifiers

/// Ручні обкладинки: вибрати файл або перетягнути картинку (з Finder чи браузера).
extension AppState {
    /// Діалог вибору картинки.
    static func pickImage() -> Data? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.prompt = "Вибрати обкладинку"
        guard p.runModal() == .OK, let u = p.url else { return nil }
        return try? Data(contentsOf: u)
    }

    static func albumKey(_ t: TrackTags) -> String {
        (t.album + "|" + (t.albumArtist.isEmpty ? t.artist : t.albumArtist)).normalizedKey
    }

    /// Обкладинка для треку у вікні імпорту. wholeAlbum — для всіх треків того ж альбому в групі; allInGroup — для всієї групи.
    func setImportCover(group gid: UUID, item iid: UUID?, data: Data, allInGroup: Bool = false) {
        guard let gi = groups.firstIndex(where: { $0.id == gid }) else { return }
        let jpeg = ImageUtil.normalizedCover(data, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)) ?? data
        let key: String? = iid.flatMap { id in groups[gi].items.first { $0.id == id } }.map { Self.albumKey($0.tags) }
        for ii in groups[gi].items.indices {
            let item = groups[gi].items[ii]
            let sameAlbum = key != nil && !item.tags.album.isEmpty && Self.albumKey(item.tags) == key
            if allInGroup || item.id == iid || sameAlbum {
                groups[gi].items[ii].cover = jpeg
            }
        }
    }

    /// Обкладинка для вже оброблених треків: для всього альбому, всюди (файл, «Музика», iPod).
    func setAlbumCover(for recordIDs: [UUID], data: Data) {
        guard let jpeg = ImageUtil.normalizedCover(data, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)) else {
            alert = "Не вдалося відкрити цю картинку."
            return
        }
        let keys = Set(recordIDs.compactMap { record($0) }.map { Self.albumKey($0.tags) })
        let targets = db.tracks.filter { recordIDs.contains($0.id) || (!$0.tags.album.isEmpty && keys.contains(Self.albumKey($0.tags))) }
        guard let path = ImageUtil.saveCover(jpeg, name: "album-\(UUID().uuidString)") else { return }
        for r in targets { update(r.id) { $0.coverFile = path } }
        // Якщо це моя збірка — у збірки та сама обкладинка.
        for ci in db.compilations.indices where targets.contains(where: { $0.compilationID == db.compilations[ci].id }) {
            db.compilations[ci].coverFile = path
        }
        save()
        log("Нова обкладинка для «\(targets.first?.tags.album ?? "")»: \(targets.count) трек(ів).")
        Task {
            busy = "Ставлю обкладинку…"
            for r in targets { await applyTags(r.id) }
            busy = nil
            if !iPodConnected, targets.contains(where: { $0.iPodPersistentID != nil }) {
                notify("PodDrop", "Обкладинка з'явиться на iPod, коли його підключиш.")
            }
        }
    }

    func chooseAlbumCover(for recordIDs: [UUID]) {
        if let d = Self.pickImage() { setAlbumCover(for: recordIDs, data: d) }
    }
}

enum ImageDrop {
    static let types: [UTType] = [.fileURL, .image, .png, .jpeg, .tiff]

    /// Дістає картинку з перетягування: файл з Finder або саму картинку з браузера.
    static func load(_ providers: [NSItemProvider], completion: @escaping @MainActor (Data) -> Void) {
        guard let p = providers.first else { return }
        func done(_ d: Data?) {
            guard let d, NSImage(data: d) != nil else { return }
            Task { @MainActor in completion(d) }
        }
        if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = p.loadObject(ofClass: URL.self) { url, _ in done(url.flatMap { try? Data(contentsOf: $0) }) }
        } else if let t = [UTType.png, .jpeg, .tiff, .image].first(where: { p.hasItemConformingToTypeIdentifier($0.identifier) }) {
            p.loadDataRepresentation(forTypeIdentifier: t.identifier) { d, _ in done(d) }
        }
    }
}
