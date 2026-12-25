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
                groups[gi].items[ii].ownCover = true
            }
        }
    }

    /// Нові теги з джерела для треків у вікні імпорту (ще до обробки).
    func applyTagSourceToImport(_ result: [String: TrackTags], cover: Data?) {
        for gi in groups.indices {
            for ii in groups[gi].items.indices {
                let id = groups[gi].items[ii].id.uuidString
                guard let t = result[id] else { continue }
                let lyrics = groups[gi].items[ii].tags.lyrics
                groups[gi].items[ii].tags = t
                if !lyrics.isEmpty { groups[gi].items[ii].tags.lyrics = lyrics }
                if let cover {
                    groups[gi].items[ii].cover = cover
                    groups[gi].items[ii].ownCover = false   // користувач сам вибрав обкладинку видання
                }
                groups[gi].items[ii].recognizedBy = "вручну з джерела"
                groups[gi].items[ii].recognitionNote = nil
            }
        }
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
