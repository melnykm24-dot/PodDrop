import Foundation
import AppKit

/// Стежить за підключенням iPod: за монтуванням диска (у ручному режимі iPod з'являється як диск)
/// і, про всяк випадок, раз на 20 секунд питає «Музику», якщо вона запущена.
final class IPodMonitor {
    private let onChange: (String?) -> Void
    private var timer: Timer?
    private var current: String?
    private var observers: [NSObjectProtocol] = []

    init(onChange: @escaping (String?) -> Void) { self.onChange = onChange }

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.check(waitForMusic: true)
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.check(waitForMusic: false)
        })
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.check(waitForMusic: false) }
        check(waitForMusic: Self.iPodVolumeMounted())
    }

    static func iPodVolumeMounted() -> Bool { iPodVolume() != nil }

    /// Диск iPod (у ручному режимі iPod підключається як диск з папкою iPod_Control).
    static func iPodVolume() -> URL? {
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        return vols.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("iPod_Control").path) }
    }

    static func volumeSpace(_ url: URL) -> (capacity: Int64, free: Int64)? {
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let c = v.volumeTotalCapacity, let f = v.volumeAvailableCapacity else { return nil }
        return (Int64(c), Int64(f))
    }

    static var musicRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
    }

    func check(waitForMusic: Bool) {
        let mounted = Self.iPodVolumeMounted()
        // Не запускаємо «Музику» без потреби: лише коли iPod справді підключений.
        guard mounted || Self.musicRunning else {
            report(nil)
            return
        }
        Task.detached { [weak self] in
            let volName = Self.iPodVolume()?.lastPathComponent
            var name: String? = nil
            var lastError: String? = nil
            func attempt() async {
                do { name = try await MusicBridge.findIPod(volumeName: volName); lastError = nil }
                catch { lastError = error.localizedDescription }
            }
            await attempt()
            if name == nil && waitForMusic && mounted {
                // «Музиці» треба кілька секунд, щоб побачити iPod.
                for _ in 0..<12 {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    await attempt()
                    if name != nil { break }
                }
            }
            let finalName = name, finalError = lastError
            await MainActor.run {
                AppState.shared.musicError = finalError
                self?.report(finalName)
            }
        }
    }

    private func report(_ name: String?) {
        guard name != current else { return }
        current = name
        onChange(name)
    }
}
