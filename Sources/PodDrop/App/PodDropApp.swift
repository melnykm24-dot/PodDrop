import SwiftUI
import AppKit

@main
struct PodDropApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        Window("PodDrop", id: "main") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 1000, minHeight: 640)
                .themed()
        }
        .defaultSize(width: 1100, height: 720)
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
            Button("Нова збірка") {
                state.section = .compilations
                state.pendingNewCompilation = true
            }
            .keyboardShortcut("n", modifiers: .command)
        }
        CommandMenu("iPod") {
            Button("Обробити й закинути") { Task { await state.processAll() } }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(state.groups.isEmpty || state.isAnalyzing)
            Button("Закинути чергу на iPod") { Task { await state.syncQueue() } }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!state.iPodConnected || state.queued.isEmpty)
            Button("Оновити вміст iPod") { Task { await state.refreshIPod() } }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!state.iPodConnected)
        }
        CommandMenu("Перейти") {
            ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { i, s in
                Button(s.title) { state.section = s }
                    .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
            }
        }
    }
}

extension AppState {
    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true || $0.title == "PodDrop" }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
    }
}

/// Тема: темна з помаранчевим акцентом (як просив Paul), або системна/світла.
struct ThemeModifier: ViewModifier {
    @AppStorage(Pref.theme) var theme = "dark"
    @AppStorage(Pref.orangeAccent) var orange = true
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
