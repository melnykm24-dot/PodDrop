import Foundation

enum ImportItemStatus: Equatable {
    case waiting, analyzing, ready, problem(String), processing, done, failed(String)
}

/// Один файл у вікні перевірки перед закиданням.
struct ImportItem: Identifiable {
    var id = UUID()
    var url: URL
    var info: AudioInfo?
    var tags = TrackTags()
    var cover: Data?
    var recordingID: String?
    var releaseID: String?
    var releaseGroupID: String?
    var releaseCandidates: [String] = []
    var releaseScores: [String: Int] = [:]   // якість релізу: студійний альбом вище за сингл і збірку
    var bestGroupID: String?                 // найкраща група релізів (альбом)
    var matchedRecordingIDs: Set<String> = []
    var diag: [String] = []                  // подробиці розпізнавання (видно в меню треку)
    var recognizedBy: String?          // «за звуком», «за назвою», nil
    var recognitionNote: String?       // чому не впізнано (показується під треком)
    var catalog: String?               // звідки теги: «Apple Music», «Deezer», «MusicBrainz»
    var catalogCoverURL: URL?          // обкладинка видання з каталогу
    var status: ImportItemStatus = .waiting
    var include = true
    var keepLossy = false
    var kind: MediaKind = .music
    /// Для якого типу вже заповнено поля (щоб зміна типу не запускала пошук двічі).
    var filledKind: MediaKind?
    /// Теги з самого файлу (почищені), до розпізнавання — щоб повернути їх, якщо збіг хибний.
    var fileTags: TrackTags?
    /// Для якої пісні (виконавець|назва) програма сама знайшла текст; nil — текст з файлу чи вписаний вручну.
    var lyricsAutoKey: String?
    /// Обкладинка — картинка, яку користувач сам закинув чи вибрав; автоматичний пошук її не міняє.
    var ownCover = false
    var progress: Double = 0

    var qualityWarning: String? { kind == .music ? info?.qualityWarning : nil }
    var needsDecision: Bool { qualityWarning != nil && !keepLossy }
    var estimatedSize: Int64 {
        guard let info else { return 0 }
        switch kind {
        case .video: return Int64(info.duration * 1_650_000 / 8)
        default:
            if info.isLossless { return Int64(info.duration * 44_100 * 4 * 0.6) }   // ALAC ≈ 60% від WAV
            return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
    }
}

enum ImportGroupOrigin: Equatable {
    case folder(String)
    case loose
}

/// Група файлів, кинутих разом: папка або окремі треки.
struct ImportGroup: Identifiable {
    var id = UUID()
    var origin: ImportGroupOrigin
    var items: [ImportItem]
    var destination: ImportDestination = .library
    /// Для окремих треків: питаємо, чи зробити з них плейлист.
    var offerPlaylist = false
    var newName: String = ""
    /// Розібрана назва папки (виконавець, альбом, рік, вініл/CD/Deluxe).
    var folderInfo: TagCleaner.FolderInfo?
    /// Картинка, закинута разом із файлами (cover.jpg, folder.png…), — обкладинка за замовчуванням.
    var droppedCover: Data?

    var title: String {
        switch origin {
        case .folder(let n): return "Папка «\(n)»"
        case .loose: return items.count == 1 ? "Окремий трек" : "Окремі треки (\(items.count))"
        }
    }

    /// Чи всі треки з одного альбому.
    var isSingleAlbum: Bool {
        let keys = Set(items.filter(\.include).map { ($0.tags.album + "|" + ($0.tags.albumArtist.isEmpty ? $0.tags.artist : $0.tags.albumArtist)).normalizedKey })
        return keys.count == 1 && !(items.first?.tags.album.isEmpty ?? true)
    }
}
