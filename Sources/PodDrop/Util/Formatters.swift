import Foundation

enum Fmt {
    /// Українська множина: 1 сезон, 2 сезони, 5 сезонів.
    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return few }
        return many
    }

    static func bytes(_ v: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: v, countStyle: .file)
    }
    static func duration(_ s: Double) -> String {
        guard s.isFinite, s > 0 else { return "–:––" }
        let t = Int(s.rounded())
        if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) }
        return String(format: "%d:%02d", t / 60, t % 60)
    }
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "uk_UA")
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}

extension String {
    /// Для порівняння назв: без регістру, діакритики і зайвих символів.
    var normalizedKey: String {
        let folded = self.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        let allowed = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(allowed))
    }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum Paths {
    static var appSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PodDrop", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var covers: URL {
        let dir = appSupport.appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// Готові файли лежать тут, поки не опиняться на iPod.
    static var processed: URL {
        let base = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PodDrop", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// Тимчасові файли конвертації. Чиститься на старті і після кожного імпорту.
    static var temp: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PodDrop", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static func cleanTemp() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PodDrop", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }
    static func safeFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>\n\r\t")
        let cleaned = s.components(separatedBy: bad).joined(separator: "_").trimmed
        return cleaned.isEmpty ? "Track" : String(cleaned.prefix(120))
    }
    static func unique(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let base = url.deletingPathExtension().lastPathComponent
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n)").appendingPathExtension(url.pathExtension)
            n += 1
        }
        return candidate
    }
}

enum Log {
    static func debug(_ s: @autoclosure () -> String) {
        #if DEBUG
        print("[PodDrop] \(s())")
        #endif
    }
}
