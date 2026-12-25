import AppKit
import Combine

/// Нотка в рядку меню. На неї можна кинути файли — вони обробляться без відкриття вікна.
/// Поруч показується, скільки змін чекає синхронізації.
@MainActor
final class StatusItemController: NSObject, NSWindowDelegate, NSDraggingDestination {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let state: AppState
    private var cancellables = Set<AnyCancellable>()

    init(state: AppState) {
        self.state = state
        super.init()
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "PodDrop")
            button.imagePosition = .imageLeading
            // Вікно кнопки пересилає події перетягування своєму делегату — тобто нам.
            button.window?.registerForDraggedTypes([.fileURL])
            button.window?.delegate = self
        }
        item.menu = buildMenu()
        state.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor in self?.refresh() } }
            .store(in: &cancellables)
        refresh()
    }

    private func refresh() {
        let n = state.copy.pendingCount
        item.button?.title = n > 0 ? " \(n)" : ""
        item.button?.toolTip = state.busy ?? (n > 0 ? "Чекають синхронізації з iPod: \(n)" : "PodDrop: кинь сюди музику")
        item.menu = buildMenu()
    }

    private func buildMenu() -> NSMenu {
        let m = NSMenu()
        if let busy = state.busy {
            let i = NSMenuItem(title: busy, action: nil, keyEquivalent: "")
            i.isEnabled = false
            m.addItem(i)
            m.addItem(.separator())
        }
        m.addItem(withTitle: "Відкрити PodDrop", action: #selector(openApp), keyEquivalent: "").target = self
        let sync = m.addItem(withTitle: "Синхронізувати iPod (\(state.copy.pendingCount))", action: #selector(syncNow), keyEquivalent: "")
        sync.target = self
        sync.isEnabled = state.iPodConnected && state.copy.hasPendingChanges && !state.isSyncing
        let eject = m.addItem(withTitle: state.iPodConnected ? "Вийняти iPod «\(state.copy.name)»" : "iPod не підключено", action: #selector(ejectIPod), keyEquivalent: "")
        eject.target = self
        eject.isEnabled = state.iPodConnected && !state.isSyncing
        m.addItem(.separator())
        m.addItem(withTitle: "Налаштування…", action: #selector(openSettings), keyEquivalent: ",").target = self
        m.addItem(withTitle: "Вийти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return m
    }

    @objc private func openApp() { state.showMainWindow() }
    @objc private func syncNow() { Task { await state.sync() } }
    @objc private func ejectIPod() { Task { await state.eject() } }
    @objc private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 14, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }
}

extension StatusItemController {
    nonisolated func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Task { @MainActor in self.item.button?.highlight(true) }
        return .copy
    }

    nonisolated func draggingExited(_ sender: NSDraggingInfo?) {
        Task { @MainActor in self.item.button?.highlight(false) }
    }

    nonisolated func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        Task { @MainActor in
            self.item.button?.highlight(false)
            self.state.importURLs(urls, autoProcess: true)
        }
        return true
    }
}
