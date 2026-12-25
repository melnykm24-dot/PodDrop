import AppKit

/// Стежить, щоб головне вікно завжди вміщалося на екрані: після зміни екрана, роздільності
/// чи відновлення старого розміру вікно стискається до видимої області, і вміст не ховається
/// під верхню панель чи за край екрана.
@MainActor
final class WindowGuard {
    static let shared = WindowGuard()
    private var started = false
    private var loggedOverflow = false

    static var mainWindow: NSWindow? {
        NSApp.windows.first { w in
            let id = w.identifier?.rawValue ?? ""
            return id.contains("library") || (w.title == "PodDrop" && !(w is NSPanel))
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didEndLiveResizeNotification, NSWindow.didExitFullScreenNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let w = note.object as? NSWindow else { return }
                Task { @MainActor in WindowGuard.shared.fit(w) }
            }
        }
        // SwiftUI може повернути стиль вікна після оновлення панелі, тому перевіряти часто (це дешево).
        nc.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { note in
            guard let w = note.object as? NSWindow, w.styleMask.contains(.fullSizeContentView) else { return }
            Task { @MainActor in WindowGuard.shared.harden(w) }
        }
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in if let w = WindowGuard.mainWindow { WindowGuard.shared.fit(w) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if let w = WindowGuard.mainWindow { self.fit(w) }
        }
    }

    /// Стиснути й посунути вікно в межі видимої частини екрана (без рядка меню і Dock).
    /// Вміст вікна починається під верхньою панеллю, а не під нею: тоді списки ніколи
    /// не ховаються під панель, хоч би як macOS рахував відступи.
    func harden(_ w: NSWindow) {
        guard w === WindowGuard.mainWindow, !CommandLine.arguments.contains("--keep-fullsize") else { return }
        if w.styleMask.contains(.fullSizeContentView) {
            w.styleMask.remove(.fullSizeContentView)
        }
        if w.titlebarAppearsTransparent { w.titlebarAppearsTransparent = false }
    }

    func fit(_ w: NSWindow) {
        harden(w)
        guard w === WindowGuard.mainWindow, !w.styleMask.contains(.fullScreen),
              let vis = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
        var f = w.frame
        if f.height > vis.height { f.size.height = vis.height }
        if f.width > vis.width { f.size.width = vis.width }
        if f.maxY > vis.maxY { f.origin.y = vis.maxY - f.height }
        if f.minY < vis.minY { f.origin.y = vis.minY }
        if f.minX < vis.minX { f.origin.x = vis.minX }
        if f.maxX > vis.maxX { f.origin.x = vis.maxX - f.width }
        if f != w.frame {
            AppState.shared.log("Вікно не вміщалося на екрані, тому його підігнано під екран.")
            w.setFrame(f, display: true, animate: false)
        }
        // Якщо вміст вищий за вікно, SwiftUI обрізає його згори й знизу. Записати в «Історію»,
        // щоб було видно, коли таке трапиться.
        if let content = w.contentView {
            let need = content.fittingSize.height, have = w.contentLayoutRect.height
            if need > have + 1 && !loggedOverflow {
                loggedOverflow = true
                AppState.shared.log("Вміст вікна вищий за вікно: \(Int(need)) > \(Int(have)) точок.")
            }
        }
    }

    /// «Вікно → Звичайний розмір вікна»: 1100×700 посередині екрана.
    func resetMainWindow() {
        guard let w = WindowGuard.mainWindow, let vis = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
        if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        let size = NSSize(width: min(1100, vis.width), height: min(700, vis.height))
        w.setFrame(NSRect(x: vis.midX - size.width / 2, y: vis.midY - size.height / 2, width: size.width, height: size.height), display: true)
    }
}
