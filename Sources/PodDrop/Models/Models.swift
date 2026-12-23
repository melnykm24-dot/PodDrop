import Foundation

/// Де трек зараз фізично знаходиться.
enum TrackLocation: String, Codable {
    case queued        // оброблений, чекає підключення iPod
    case onlyMac       // є на Маку (в «Музиці»), але не на iPod
    case onIPod        // є на iPod (на Маку може вже не бути)
    case failed
}

/// Що це за медіа.
enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case music, audiobook, podcast, video
    var id: String { rawValue }
    var title: String {
        switch self {
        case .music: return "Музика"
        case .audiobook: return "Аудіокнига"
        case .podcast: return "Подкаст"
        case .video: return "Відео"
        }
    }
}

/// Теги, які ми пишемо у файл і передаємо «Музиці».
struct TrackTags: Codable, Hashable {
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var albumArtist: String = ""
    var trackNumber: Int = 0
    var trackCount: Int = 0
    var discNumber: Int = 0
    var discCount: Int = 0
    var year: String = ""
    var genre: String = ""
    var lyrics: String = ""
    var compilation: Bool = false
    var gapless: Bool = true
}

/// Один трек у базі програми.
struct TrackRecord: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var tags: TrackTags
    /// Рідний альбом до того, як трек потрапив у збірку. Потрібен, щоб повернути.
    var originalTags: TrackTags?
    var originalCoverFile: String?
    var duration: Double = 0
    var fileSize: Int64 = 0
    var kind: MediaKind = .music
    var sourcePath: String?          // файл, який кинули в програму
    var processedPath: String?       // готовий ALAC/відео файл
    var coverFile: String?           // обкладинка в кеші програми
    var musicBrainzRecordingID: String?
    var musicBrainzReleaseID: String?
    var libraryPersistentID: String? // ID треку в бібліотеці «Музики»
    var iPodPersistentID: String?    // ID копії на iPod
    var location: TrackLocation = .queued
    var compilationID: UUID?
    var playlists: [String] = []     // плейлисти, в які він має потрапити / в яких є
    var lossyWarning: String?
    var addedAt: Date = Date()
    var lastError: String?
    /// Теги змінено, коли iPod був відключений: застосувати на iPod при наступному підключенні.
    var needsTagSync: Bool = false

    var displayTitle: String { tags.title.isEmpty ? (sourcePath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "Без назви") : tags.title }
}

/// Власна збірка Paul, що на iPod виглядає як альбом-«Збірка» з обкладинкою.
struct Compilation: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var coverFile: String?
    var trackIDs: [UUID] = []
    var createdAt: Date = Date()
}

/// Знімок вмісту iPod з останнього підключення (його можна дивитись без iPod).
struct IPodTrack: Codable, Identifiable, Hashable {
    var id: String { persistentID }
    var persistentID: String
    var name: String
    var artist: String
    var album: String
    var albumArtist: String
    var duration: Double
    var size: Int64
    var compilation: Bool
    var kind: String
    var matchedRecordID: UUID?
}

struct IPodPlaylist: Codable, Identifiable, Hashable {
    var id: String { name }
    var name: String
    var trackIDs: [String]
}

struct IPodSnapshot: Codable {
    var name: String
    var capacity: Int64
    var freeSpace: Int64
    var tracks: [IPodTrack]
    var playlists: [IPodPlaylist]
    var takenAt: Date

    var compilations: [String: [IPodTrack]] {
        Dictionary(grouping: tracks.filter { $0.compilation && !$0.album.isEmpty }, by: { $0.album })
    }
}

struct HistoryEntry: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var date: Date = Date()
    var text: String
    var isError: Bool = false
}

/// Куди піде група файлів після обробки.
enum ImportDestination: Hashable {
    case library                 // просто в бібліотеку / альбомом
    case playlist(String)
    case compilation(String)
}
