import Foundation

/// Ключі налаштувань (UserDefaults / @AppStorage).
enum Pref {
    static let acoustIDKey = "acoustIDKey"
    static let autoDeleteAfterVerify = "autoDeleteAfterVerify"
    static let removeFromMusicLibrary = "removeFromMusicLibrary"
    static let trashOriginals = "trashOriginals"
    static let fetchLyrics = "fetchLyrics"
    static let fetchCovers = "fetchCovers"
    static let coverMaxSize = "coverMaxSize"
    static let minCoverSize = "minCoverSize"
    static let gaplessAll = "gaplessAll"
    static let askPlaylistForLoose = "askPlaylistForLoose"
    static let autoSyncOnConnect = "autoSyncOnConnect"
    static let showMenuBarIcon = "showMenuBarIcon"
    static let compilationAlbumArtist = "compilationAlbumArtist"
    static let discogsToken = "discogsToken"
    static let theme = "theme"                 // system / dark / light
    static let orangeAccent = "orangeAccent"
    static let renamePattern = "renamePattern"
    static let filenamePattern = "filenamePattern"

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
            theme: "dark",
            orangeAccent: true,
            renamePattern: "%track% %title%",
            filenamePattern: "%artist% - %title%"
        ])
    }

    static var d: UserDefaults { .standard }
    static var acoustID: String { d.string(forKey: acoustIDKey)?.trimmed ?? "" }
}
