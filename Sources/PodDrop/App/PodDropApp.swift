import SwiftUI
import AppKit

@main
struct PodDropApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var state = AppState.shared

    init() {
        SelfTest.runIfRequested()
    }

    var body: some Scene {
        // Нова назва вікна: macOS не підставить старий розмір і положення від попередніх версій.
        Window("PodDrop", id: "library") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 900, minHeight: 540)
                .themed()
        }
        .defaultSize(width: 1100, height: 700)
        .commands { PodDropCommands(state: state) }

        Settings {
            SettingsView()
                .environmentObject(state)
                .themed()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            AppState.shared.start()
            WindowGuard.shared.start()
            // Бічна кнопка миші «Назад»/«Вперед».
            NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { e in
                if e.buttonNumber == 3 { AppState.shared.goBack(); return nil }
                if e.buttonNumber == 4 { AppState.shared.goForward(); return nil }
                return e
            }
            if UserDefaults.standard.bool(forKey: Pref.showMenuBarIcon) {
                self.statusItem = StatusItemController(state: AppState.shared)
            }
        }
    }

    /// Закрите вікно не вимикає програму: нотка в рядку меню працює далі.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: Pref.showMenuBarIcon)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Task { @MainActor in AppState.shared.showMainWindow() } }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in AppState.shared.importURLs(urls) }
    }
}

struct PodDropCommands: Commands {
    @ObservedObject var state: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Додати файли…") { state.chooseFiles() }
                .keyboardShortcut("o", modifiers: .command)
            Button("Новий плейлист") { state.newPlaylist() }
                .keyboardShortcut("n", modifiers: .command)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Скасувати зміну") { state.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(state.undoStack.isEmpty)
        }
        CommandMenu("iPod") {
            Button("Обробити й закинути") { Task { await state.processAll() } }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(state.groups.isEmpty || state.isAnalyzing)
            Button("Синхронізувати") { Task { await state.sync() } }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!state.iPodConnected || !state.copy.hasPendingChanges || state.isSyncing)
            Button("Перечитати iPod") { Task { await state.readIPod() } }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!state.iPodConnected || state.isSyncing)
            Button("Перевірити всі теги") { state.polishEverything() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            Divider()
            Button("Вийняти iPod") { Task { await state.eject() } }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!state.iPodConnected || state.isSyncing)
        }
        CommandGroup(after: .windowSize) {
            Button("Звичайний розмір вікна") { WindowGuard.shared.resetMainWindow() }
                .keyboardShortcut("0", modifiers: [.command, .option])
        }
        CommandMenu("Перейти") {
            Button("Назад") { state.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!state.canGoBack)
            Button("Вперед") { state.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!state.canGoForward)
            Divider()
            ForEach(Array(AppSection.shortcuts.enumerated()), id: \.offset) { i, s in
                Button(s.title) { state.section = s }
                    .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
            }
        }
    }
}

extension AppState {
    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = WindowGuard.mainWindow {
            w.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
    }
}

/// Тема: як у системі (стиль Apple), або світла/темна; акцент системний або помаранчевий.
struct ThemeModifier: ViewModifier {
    @AppStorage(Pref.theme) var theme = "system"
    @AppStorage(Pref.orangeAccent) var orange = false
    func body(content: Content) -> some View {
        content
            .preferredColorScheme(theme == "dark" ? .dark : theme == "light" ? .light : nil)
            .tint(orange ? .orange : .accentColor)
            .accentColor(orange ? .orange : nil)
    }
}

extension View {
    func themed() -> some View { modifier(ThemeModifier()) }
}
