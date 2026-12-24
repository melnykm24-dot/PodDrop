import Foundation
import SwiftUI
import AppKit
import UserNotifications

enum AppSection: String, CaseIterable, Identifiable {
    case importer, editor, queue, compilations, ipod, history
    var id: String { rawValue }
    var title: String {
        switch self {
        case .importer: return "Закинути"
        case .editor: return "Редактор"
        case .queue: return "Черга"
        case .compilations: return "Збірки"
        case .ipod: return "iPod"
        case .history: return "Історія"
        }
    }
    var icon: String {
        switch self {
        case .importer: return "square.and.arrow.down.on.square"
        case .editor: return "tablecells"
        case .queue: return "tray.full"
        case .compilations: return "square.stack"
        case .ipod: return "ipod"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

/// Центральний стан програми.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var db: DatabaseContents
    @Published var groups: [ImportGroup] = []
    @Published var section: AppSection = .importer
    @Published var busy: String?            // що зараз робиться (показується внизу)
    @Published var progress: Double?
    @Published var iPodName: String?
    /// Диск iPod (видно завжди, навіть коли «Музика» не віддає iPod програмі).
    @Published var iPodDisk: URL?
    /// Плейлист для перетягування готовий, чекаємо, поки треки з'являться на iPod.
    @Published var transferPending = false
    var lastDBRead: Date?
    /// Остання помилка «Музики» при пошуку iPod (наприклад, немає дозволу).
    @Published var musicError: String?
    @Published var iPodDiagnostics: String?
    @Published var alert: String?
    @Published var isAnalyzing = false
    @Published var isProcessing = false
    @Published var isSyncing = false
    @Published var pendingNewCompilation = false
    /// Нова версія вже лежить у «Програмах», а працює ще стара — треба перезапустити.
    @Published var newerVersionInstalled: String?
    /// Дія SwiftUI, що відкриває головне вікно (запам'ятовується, коли вікно з'являється).
    var openMainWindow: (() -> Void)?

    var iPodConnected: Bool { iPodName != nil || iPodDisk != nil }
    /// Чи можна змінювати iPod з програми (через «Музику»).
    var canEditIPod: Bool { iPodName != nil }
    let store = Database()
    var monitor: IPodMonitor?

    init() {
        Pref.registerDefaults()
        db = store.load()
        Paths.cleanTemp()
    }

    static var versionString: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "версія \(v), збірка \(b)"
    }

    func start() {
        log("PodDrop запущено (\(Self.versionString)).")
        monitor = IPodMonitor { [weak self] name in
            Task { @MainActor in await self?.iPodChanged(name) }
        }
        // Диск iPod: перевіряємо раз на 5 секунд; якщо база на iPod змінилась (після перетягування) — перечитуємо.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let vol = IPodMonitor.iPodVolume()
                if vol != self.iPodDisk { await self.iPodDiskChanged(vol) }
                if let vol, self.iPodName == nil, let m = IPodDatabase.modificationDate(vol), m != self.lastDBRead, !self.isSyncing {
                    if self.transferPending { await self.verifyManualTransfer() } else { await self.refreshIPod() }
                }
            }
        }
        monitor?.start()
        // Одразу просимо дозвіл керувати «Музикою», щоб запит macOS з'явився від PodDrop, а не мовчки відмовив.
        if IPodMonitor.musicRunning || IPodMonitor.iPodVolumeMounted() {
            Task.detached { _ = MusicBridge.automationPermission(ask: true) }
        }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkInstalledVersion() }
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func save() { store.save(db) }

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

    // MARK: - Похідні дані

    var queued: [TrackRecord] { db.tracks.filter { $0.location == .queued } }
    var onlyMac: [TrackRecord] { db.tracks.filter { $0.location == .onlyMac } }
    var queuedSize: Int64 { queued.reduce(0) { $0 + $1.fileSize } }
    var pendingImportSize: Int64 {
        groups.flatMap(\.items).filter { $0.include && !$0.needsDecision }.reduce(0) { $0 + $1.estimatedSize }
    }

    func record(_ id: UUID) -> TrackRecord? { db.tracks.first { $0.id == id } }

    func update(_ id: UUID, _ change: (inout TrackRecord) -> Void) {
        guard let i = db.tracks.firstIndex(where: { $0.id == id }) else { return }
        change(&db.tracks[i])
    }

    // MARK: - Історія і сповіщення

    func log(_ text: String, error: Bool = false) {
        db.history.insert(HistoryEntry(text: text, isError: error), at: 0)
        if db.history.count > 2000 { db.history.removeLast(db.history.count - 2000) }
        save()
    }

    func notify(_ title: String, _ body: String) {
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
