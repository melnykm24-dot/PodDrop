import Foundation

/// Стан елемента копії iPod відносно самого iPod.
enum ItemState: String, Codable {
    case synced      // так само, як на iPod
    case added       // новий, чекає синхронізації (файл ще на Маку)
    case modified    // змінені теги чи обкладинка
    case deleted     // буде видалений з iPod
}

/// Один трек, фільм, серія, подкаст чи книга в копії iPod на Маку.
struct LibItem: Codable, Identifiable, Hashable {
    var id: String                 // dbid на iPod або «new-UUID» для ще не закинутих
    var dbid: String?
    var tags: TrackTags
    var kind: MediaKind
    var lengthMs: Int = 0
    var size: Int64 = 0
    var filetype: String = ""
    var bitrate: Int = 0
    var samplerate: Int = 44_100
    var samplecount: Int64 = 0
    var artworkID: Int = 0
    var hasArtwork = false
    /// Картинка для показу в програмі (витягнута з iPod або нова).
    var coverFile: String?
    /// Нова обкладинка, яку треба записати на iPod.
    var newCoverFile: String?
    var removeCover = false
    /// Для нових: готовий файл на Маку, який піде на iPod.
    var localFile: String?
    var state: ItemState = .synced
    /// Рідний альбом до того, як трек потрапив у збірку (щоб повернути).
    var originalTags: TrackTags?
    var addedAt: Date = Date()
    /// Чим упізнано, якщо додано через PodDrop (для інформації).
    var note: String?
    /// Шлях до файлу на iPod (з бази), щоб дописати текст прямо у файл.
    var ipodPath: String?
    /// На iPod у треку вже є текст.
    var hasLyrics: Bool?
    /// Знайдено новий текст, який треба записати на iPod при синхронізації.
    var lyricsPending: Bool?
    /// Архівні копії на Маку: «Копія iPod» і «Оригінали».
    var archiveFile: String?
    var originalFile: String?

    var duration: Double { Double(lengthMs) / 1000 }
    var isPending: Bool { state != .synced }
    var displayTitle: String { tags.title.isEmpty ? "Без назви" : tags.title }
    var displayArtist: String { tags.artist.isEmpty ? "Невідомий виконавець" : tags.artist }
    var albumArtistOrArtist: String { tags.albumArtist.isEmpty ? tags.artist : tags.albumArtist }
    var albumKey: String { (tags.album + "|" + (tags.compilation ? "compilation" : albumArtistOrArtist)).normalizedKey }
    var codecLabel: String {
        let f = filetype.lowercased()
        if f.contains("lossless") { return "ALAC" }
        if f.contains("aac") || f.contains("mpeg-4 audio") { return "AAC" }
        if f.contains("mpeg audio") || f.contains("mp3") { return "MP3" }
        if f.contains("video") { return "Відео" }
        return filetype
    }
}

/// Плейлист у копії iPod.
struct LibPlaylist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Як він зветься на iPod зараз (nil — ще не створений на iPod).
    var onIPodName: String?
    var items: [String]
    var changed = false
    var deleted = false
}

/// Альбом (для сітки обкладинок).
struct LibAlbum: Identifiable, Hashable {
    var id: String
    var title: String
    var artist: String
    var year: String
    var isCompilation: Bool
    var coverFile: String?
    var itemIDs: [String]
    var hasPending = false
}

/// Повна копія iPod на Маку. Видно й без iPod; зміни застосовуються кнопкою «Синхронізувати».
struct IPodCopy: Codable {
    var name: String = "iPod"
    var device: PodSync.DeviceInfo?
    var capacity: Int64 = 0
    var free: Int64 = 0
    var items: [LibItem] = []
    var playlists: [LibPlaylist] = []
    var readAt: Date?

    var visible: [LibItem] { items.filter { $0.state != .deleted } }
    var pending: [LibItem] { items.filter(\.isPending) }
    var pendingPlaylists: [LibPlaylist] { playlists.filter { $0.changed || $0.deleted || $0.onIPodName == nil } }
    var hasPendingChanges: Bool { !pending.isEmpty || !pendingPlaylists.isEmpty }
    var pendingCount: Int { pending.count + pendingPlaylists.count }
    var bytesToAdd: Int64 { items.filter { $0.state == .added }.reduce(0) { $0 + $1.size } }
    var bytesToFree: Int64 { items.filter { $0.state == .deleted && $0.dbid != nil }.reduce(0) { $0 + $1.size } }

    func items(of kind: MediaKind) -> [LibItem] { visible.filter { $0.kind == kind } }
    func item(_ id: String) -> LibItem? { items.first { $0.id == id } }
    /// Швидкий пошук для великих бібліотек (тисячі треків).
    var byID: [String: LibItem] { Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    func index(_ id: String) -> Int? { items.firstIndex { $0.id == id } }

    /// Альбоми з музики, як у меню iPod.
    var albums: [LibAlbum] {
        let music = items(of: .music)
        let grouped = Dictionary(grouping: music, by: \.albumKey)
        return grouped.map { key, list in
            let sorted = list.sorted { ($0.tags.discNumber, $0.tags.trackNumber, $0.displayTitle) < ($1.tags.discNumber, $1.tags.trackNumber, $1.displayTitle) }
            let first = sorted[0]
            let comp = first.tags.compilation
            return LibAlbum(id: key, title: first.tags.album.isEmpty ? "Невідомий альбом" : first.tags.album,
                            artist: comp ? "Різні виконавці" : first.albumArtistOrArtist,
                            year: first.tags.year, isCompilation: comp,
                            coverFile: sorted.compactMap { $0.newCoverFile ?? $0.coverFile }.first,
                            itemIDs: sorted.map(\.id), hasPending: sorted.contains(where: \.isPending))
        }.sorted { ($0.artist.lowercased(), $0.year, $0.title.lowercased()) < ($1.artist.lowercased(), $1.year, $1.title.lowercased()) }
    }

    /// Виконавці (за виконавцем альбому, як на iPod Classic), без повторів.
    var artists: [String] {
        let names = items(of: .music).filter { !$0.tags.compilation }.map(\.albumArtistOrArtist).filter { !$0.isEmpty }
        var seen = Set<String>()
        return names.filter { seen.insert($0.normalizedKey).inserted }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}
