import Foundation

/// Ключі налаштувань (UserDefaults / @AppStorage).
enum Pref {
    static let acoustIDKey = "acoustIDKey"
    static let autoDeleteAfterVerify = "autoDeleteAfterVerify"
    static let removeFromMusicLibrary = "removeFromMusicLibrary"
    static let trashOriginals = "trashOriginals"
    static let fetchLyrics = "fetchLyrics"
    /// Перевіряти кожен трек за звуком (AcoustID) під час додавання. Вимкнено: лише кнопкою «Перевірити за звуком».
    static let listenAlways = "listenAlways"
    /// Архів для диска: «Копія iPod» і «Оригінали».
    static let archiveCopy = "archiveCopy"
    static let archiveOriginals = "archiveOriginals"
    static let archiveCopyDir = "archiveCopyDir"
    static let archiveOriginalsDir = "archiveOriginalsDir"
    static let fetchCovers = "fetchCovers"
    static let coverMaxSize = "coverMaxSize"
    static let minCoverSize = "minCoverSize"
    static let gaplessAll = "gaplessAll"
    static let askPlaylistForLoose = "askPlaylistForLoose"
    static let autoSyncOnConnect = "autoSyncOnConnect"
    static let showMenuBarIcon = "showMenuBarIcon"
    static let compilationAlbumArtist = "compilationAlbumArtist"
    static let discogsToken = "discogsToken"
    static let useCatalog = "useCatalog"       // теги за каталогом Apple Music (типово так)
    static let autoPolish = "autoPolish"       // автоперевірка тегів одразу (типово так)
    static let theme = "theme"                 // system / dark / light
    static let orangeAccent = "orangeAccent"
    static let renamePattern = "renamePattern"
    static let filenamePattern = "filenamePattern"
    static let iPodModel = "iPodModel"
    static let alsoAddToMusic = "alsoAddToMusic"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            acoustIDKey: "",
            autoDeleteAfterVerify: true,
            removeFromMusicLibrary: true,
            trashOriginals: true,
            fetchLyrics: true,
            fetchCovers: true,
            coverMaxSize: 1000,
            minCoverSize: 500,
            gaplessAll: true,
            askPlaylistForLoose: true,
            autoSyncOnConnect: true,
            showMenuBarIcon: true,
            compilationAlbumArtist: "Різні виконавці",
            discogsToken: "",
            theme: "system",
            orangeAccent: false,
            renamePattern: "%track% %title%",
            filenamePattern: "%artist% - %title%",
            iPodModel: "C293",
            alsoAddToMusic: false
        ])
    }

    static var d: UserDefaults { .standard }
    /// Модель iPod для SysInfo, якщо iPod сам її не записав (типово — Classic 160 ГБ 2009, як у Ð²Ð»Ð°ÑÐ½Ð¸Ðº).
    static var iPodModelNumber: String { d.string(forKey: iPodModel) ?? "C293" }
    static var acoustID: String { d.string(forKey: acoustIDKey)?.trimmed ?? "" }
}
