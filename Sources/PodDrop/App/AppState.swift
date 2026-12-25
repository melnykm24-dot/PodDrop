import Foundation
import SwiftUI
import AppKit
import UserNotifications

/// Розділи бокової панелі (як меню iPod).
enum AppSection: Hashable {
    case add
    case artists, albums, songs
    case media(MediaKind)
    case playlist(UUID)
    case history

    var title: String {
        switch self {
        case .add: return "Додати"
        case .artists: return "Виконавці"
        case .albums: return "Альбоми"
        case .songs: return "Пісні"
        case .media(let k): return k.sectionTitle
        case .playlist: return "Плейлист"
        case .history: return "Історія"
        }
    }
    var icon: String {
        switch self {
        case .add: return "plus.circle"
        case .artists: return "music.mic"
        case .albums: return "square.stack"
        case .songs: return "music.note"
        case .media(let k): return k.icon
        case .playlist: return "music.note.list"
        case .history: return "clock.arrow.circlepath"
        }
    }
    /// Розділи для меню «Перейти» з гарячими клавішами ⌘1…⌘9.
    static let shortcuts: [AppSection] = [.add, .artists, .albums, .songs, .media(.video), .media(.tvShow), .media(.podcast), .media(.audiobook), .history]
}

/// Центральний стан програми.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var db: DatabaseContents
    /// Повна копія iPod на Маку (видно й без iPod).
    @Published var copy: IPodCopy
    @Published var groups: [ImportGroup] = []
    @Published var section: AppSection = .albums {
        didSet {
            guard oldValue != section else { return }
            if !navigating { navBack.append(NavLocation(section: oldValue, album: openedAlbum, artist: openedArtist)); navForward = [] }
            if !navigating { navigatingReset = true; openedAlbum = nil; openedArtist = nil; navigatingReset = false }
        }
    }
    /// Відкритий альбом (у «Альбомах» чи «Виконавцях»), щоб працювала стрілка «Назад».
    @Published var openedAlbum: String? {
        didSet {
            guard oldValue != openedAlbum, !navigating, !navigatingReset else { return }
            navBack.append(NavLocation(section: section, album: oldValue, artist: openedArtist)); navForward = []
        }
    }
    @Published var openedArtist: String? {
        didSet {
            guard oldValue != openedArtist, !navigating, !navigatingReset else { return }
            navBack.append(NavLocation(section: section, album: openedAlbum, artist: oldValue)); navForward = []
        }
    }
    @Published var navBack: [NavLocation] = []
    @Published var navForward: [NavLocation] = []
    private var navigating = false
    private var navigatingReset = false

    struct NavLocation: Equatable { var section: AppSection; var album: String?; var artist: String? }

    var canGoBack: Bool { !navBack.isEmpty }
    var canGoForward: Bool { !navForward.isEmpty }

    func goBack() {
        guard let to = navBack.popLast() else { return }
        navForward.append(NavLocation(section: section, album: openedAlbum, artist: openedArtist))
        jump(to)
    }

    func goForward() {
        guard let to = navForward.popLast() else { return }
        navBack.append(NavLocation(section: section, album: openedAlbum, artist: openedArtist))
        jump(to)
    }

    /// Після правки тегів ключ альбому міг змінитися: лишаємося в тому ж альбомі, без запису в історію.
    func keepOpenedAlbum(containing id: String) {
        guard let oa = openedAlbum, !copy.albums.contains(where: { $0.id == oa }),
              let a = copy.albums.first(where: { $0.itemIDs.contains(id) }) else { return }
        navigating = true
        openedAlbum = a.id
        navigating = false
    }

    private func jump(_ to: NavLocation) {
        navigating = true
        section = to.section
        openedArtist = to.artist
        openedAlbum = to.album
        navigating = false
    }
    @Published var busy: String?            // що зараз робиться (показується внизу)
    @Published var progress: Double?
    /// Підключений iPod (диск).
    @Published var iPodMount: URL?
    /// Чому не вдалося прочитати чи записати iPod (показується у вкладці iPod).
    @Published var deviceError: String?
    @Published var alert: String?
    @Published var isAnalyzing = false
    @Published var isProcessing = false
    @Published var isSyncing = false
    /// Пропозиції автоперевірки для вже наявної бібліотеки iPod (id → нові теги).
    @Published var polishSuggestions: [String: TrackTags] = [:]
    /// Скільки треків автоперевірка щойно виправила (для смужки «Скасувати»).
    @Published var autoPolished = 0
    /// Коротке повідомлення про тексти пісень (смужка вгорі).
    @Published var lyricsNote: String?
    /// Треки, які треба один раз перевірити за звуком (кнопка «Перевірити за звуком»).
    var listenOnce = Set<UUID>()
    /// Стан до останніх змін (кнопка «Скасувати», ⌘Z).
    @Published var undoStack: [IPodCopy] = []
    @Published var askQuitMusic = false
    /// Нова версія вже лежить у «Програмах», а працює ще стара — треба перезапустити.
    @Published var newerVersionInstalled: String?
    /// Дія SwiftUI, що відкриває головне вікно (запам'ятовується, коли вікно з'являється).
    var openMainWindow: (() -> Void)?
    var lastUndoLabel: String?

    var iPodConnected: Bool { iPodMount != nil }
    let store = Database()

    init() {
        Pref.registerDefaults()
        db = store.load()
        copy = store.loadCopy()
        Paths.cleanTemp()
        if copy.items.isEmpty { section = .add }
    }

    static var versionString: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "версія \(v), збірка \(b)"
    }

    func start() {
        log("PodDrop запущено (\(Self.versionString)).")
        // Для знімків екрана в перевірках: `--show songs|albums|artists|add|playlist`.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--show"), args.count > i + 1 {
            switch args[i + 1] {
            case "songs": section = .songs
            case "albums": section = .albums
            case "artists": section = .artists
            case "add": section = .add
            case "history": section = .history
            case "playlist": if let p = copy.playlists.first { section = .playlist(p.id) }
            default: break
            }
        }
        if let i = args.firstIndex(of: "--import"), args.count > i + 1 {
            importURLs([URL(fileURLWithPath: args[i + 1])])
        }
        if args.contains("--demo-banner") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.autoPolished = 7 }
        }
        if let i = args.firstIndex(of: "--frame"), args.count > i + 1 {
            let parts = args[i + 1].split(separator: ",").compactMap { Double($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                guard parts.count == 2, let w = WindowGuard.mainWindow,
                      let vis = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
                w.setFrame(NSRect(x: vis.minX + 20, y: vis.maxY - parts[1], width: parts[0], height: parts[1]), display: true)
            }
        }
        if let i = args.firstIndex(of: "--then"), args.count > i + 1 {
            let target = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                switch target {
                case "songs": self?.section = .songs
                case "albums": self?.section = .albums
                case "artists": self?.section = .artists
                default: break
                }
            }
        }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.checkMount() }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkMount() }
        }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkInstalledVersion() }
        }
        checkMount()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func checkMount() {
        let now = PodSync.mountedIPod()
        guard now != iPodMount else { return }
        iPodMount = now
        Task { await iPodMountChanged() }
    }

    func save() { store.save(db) }
    func saveCopy() { store.saveCopy(copy) }

    func checkInstalledVersion() {
        let plist = Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let d = NSDictionary(contentsOf: plist),
              let v = d["CFBundleShortVersionString"] as? String, let b = d["CFBundleVersion"] as? String else { return }
        let running = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if b != running { newerVersionInstalled = "\(v) (збірка \(b))" }
    }

    /// Перезапуск: відкриваємо програму з диска наново і закриваємо цю копію.
    func relaunch() {
        let url = Bundle.main.bundleURL
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    var pendingImportSize: Int64 {
        groups.flatMap(\.items).filter { $0.include && !$0.needsDecision }.reduce(0) { $0 + $1.estimatedSize }
    }

    // MARK: - Історія і сповіщення

    func log(_ text: String, error: Bool = false) {
        db.history.insert(HistoryEntry(text: text, isError: error), at: 0)
        if db.history.count > 2000 { db.history.removeLast(db.history.count - 2000) }
        save()
    }

    func notify(_ title: String, _ body: String) {
        // Сповіщення можливі лише з програми (.app); у тестах і самоперевірці з терміналу — мовчки пропускаємо.
        guard Bundle.main.bundleURL.pathExtension == "app", !SelfTest.isRunning else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func fail(_ text: String) {
        alert = text
        log(text, error: true)
    }
}
