import Foundation
import AppKit
import CoreServices

enum MusicBridgeError: LocalizedError {
    case script(String)
    case noIPod
    case notFound
    var errorDescription: String? {
        switch self {
        case .script(let s):
            if s.contains("-1743") || s.lowercased().contains("not authorized") {
                return "Немає дозволу керувати «Музикою». Увімкни його: Системні параметри → Конфіденційність і безпека → Автоматизація → PodDrop → Музика."
            }
            return "«Музика» відповіла помилкою: \(s)"
        case .noIPod: return "iPod не видно в «Музиці». Підключи його кабелем і зачекай, поки він з'явиться в боковій панелі «Музики»."
        case .notFound: return "Трек не знайдено в «Музиці»."
        }
    }
}

/// Необов'язкове додавання в «Музику» (налаштування «Також додавати в Музику»).
/// На iPod PodDrop пише сам, «Музика» для цього не потрібна.
enum MusicBridge {
    // MARK: - Запуск скриптів

    private static let scriptQueue = DispatchQueue(label: "PodDrop.osascript")

    static func runAppleScript(_ source: String) async throws -> String {
        try await run(["-"], source)
    }

    static func runJXA(_ source: String) async throws -> String {
        try await run(["-l", "JavaScript", "-"], source)
    }

    private static func run(_ args: [String], _ source: String) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            scriptQueue.async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = args
                let input = Pipe(), out = Pipe(), err = Pipe()
                p.standardInput = input
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch { cont.resume(throwing: MusicBridgeError.script(error.localizedDescription)); return }
                input.fileHandleForWriting.write(Data(source.utf8))
                try? input.fileHandleForWriting.close()
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                let errData = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let o = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if p.terminationStatus != 0 {
                    cont.resume(throwing: MusicBridgeError.script(String(decoding: errData, as: UTF8.self).trimmed))
                } else {
                    cont.resume(returning: o)
                }
            }
        }
    }

    /// Рядок для AppleScript у лапках.
    static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Рядок для JavaScript (JSON-літерал завжди безпечний).
    static func js(_ s: String) -> String {
        let d = try? JSONSerialization.data(withJSONObject: [s], options: [.fragmentsAllowed])
        let arr = d.map { String(decoding: $0, as: UTF8.self) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }

    static var musicRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
    }

    /// Закриває «Музику», щоб вона не перезаписала базу iPod своєю старою копією. true — закрилась.
    static func quitMusic() async -> Bool {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music") { app.terminate() }
        for _ in 0..<40 {
            if !musicRunning { return true }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return !musicRunning
    }

    /// Додає файл у бібліотеку «Музики» і повертає persistent ID нового треку.
    static func addToLibrary(path: String) async throws -> String {
        let script = """
        set f to POSIX file \(q(path))
        tell application "Music"
            set t to add f to library playlist 1
            return persistent ID of t
        end tell
        """
        let id = try await runAppleScript(script)
        guard !id.isEmpty else { throw MusicBridgeError.notFound }
        return id
    }
}
