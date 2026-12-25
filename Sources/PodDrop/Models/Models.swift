import Foundation

/// Що це за медіа. Кожен вид лягає у своє меню iPod.
enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case music, audiobook, podcast
    case video          // фільм
    case tvShow, musicVideo
    var id: String { rawValue }
    var title: String {
        switch self {
        case .music: return "Музика"
        case .audiobook: return "Аудіокнига"
        case .podcast: return "Подкаст"
        case .video: return "Фільм"
        case .tvShow: return "ТВ-шоу"
        case .musicVideo: return "Музичне відео"
        }
    }
    /// Назва розділу (як у меню iPod).
    var sectionTitle: String {
        switch self {
        case .music: return "Пісні"
        case .audiobook: return "Аудіокниги"
        case .podcast: return "Подкасти"
        case .video: return "Фільми"
        case .tvShow: return "ТВ-шоу"
        case .musicVideo: return "Музичні відео"
        }
    }
    var icon: String {
        switch self {
        case .music: return "music.note"
        case .audiobook: return "book"
        case .podcast: return "mic"
        case .video: return "film"
        case .tvShow: return "tv"
        case .musicVideo: return "music.note.tv"
        }
    }
    var isVideo: Bool { self == .video || self == .tvShow || self == .musicVideo }
    /// Чи запам'ятовувати місце відтворення (книги й подкасти).
    var remembersPosition: Bool { self == .audiobook || self == .podcast }
    /// Назва типу для помічника podsync.
    var podMedia: String {
        switch self {
        case .music: return "audio"
        case .audiobook: return "audiobook"
        case .podcast: return "podcast"
        case .video: return "movie"
        case .tvShow: return "tvshow"
        case .musicVideo: return "musicvideo"
        }
    }
    init(podMedia: String) {
        switch podMedia {
        case "audiobook": self = .audiobook
        case "podcast": self = .podcast
        case "movie": self = .video
        case "tvshow": self = .tvShow
        case "musicvideo": self = .musicVideo
        default: self = .music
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
    // Серіали
    var tvShow: String = ""
    var season: Int = 0
    var episode: Int = 0
    // Опис фільму чи серії (на iPod — у «Інформації» відео)
    var summary: String = ""
    // Подкасти: дата випуску «рррр-мм-дд»
    var releaseDate: String = ""
    // Аудіокниги: читець (у файлі й на iPod — поле «Композитор»)
    var narrator: String = ""

    init() {}

    enum CodingKeys: String, CodingKey {
        case title, artist, album, albumArtist, trackNumber, trackCount, discNumber, discCount, year, genre, lyrics, compilation, gapless, tvShow, season, episode, summary, releaseDate, narrator
    }

    /// Старі бази (до 1.3) не мають нових полів — читаємо м'яко.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        albumArtist = try c.decodeIfPresent(String.self, forKey: .albumArtist) ?? ""
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber) ?? 0
        trackCount = try c.decodeIfPresent(Int.self, forKey: .trackCount) ?? 0
        discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber) ?? 0
        discCount = try c.decodeIfPresent(Int.self, forKey: .discCount) ?? 0
        year = try c.decodeIfPresent(String.self, forKey: .year) ?? ""
        genre = try c.decodeIfPresent(String.self, forKey: .genre) ?? ""
        lyrics = try c.decodeIfPresent(String.self, forKey: .lyrics) ?? ""
        compilation = try c.decodeIfPresent(Bool.self, forKey: .compilation) ?? false
        gapless = try c.decodeIfPresent(Bool.self, forKey: .gapless) ?? true
        tvShow = try c.decodeIfPresent(String.self, forKey: .tvShow) ?? ""
        season = try c.decodeIfPresent(Int.self, forKey: .season) ?? 0
        episode = try c.decodeIfPresent(Int.self, forKey: .episode) ?? 0
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate) ?? ""
        narrator = try c.decodeIfPresent(String.self, forKey: .narrator) ?? ""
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
