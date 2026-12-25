import Foundation

/// Уся база програми — JSON-файли в ~/Library/Application Support/PodDrop.
/// Записуються атомарно, тож навіть при вимкненні живлення не зіпсуються.
struct DatabaseContents: Codable {
    var version: Int = 2
    var history: [HistoryEntry] = []
}

final class Database {
    private let url: URL
    private let copyURL: URL
    private let queue = DispatchQueue(label: "PodDrop.db")

    init(dir: URL = Paths.appSupport) {
        url = dir.appendingPathComponent("library.json")
        copyURL = dir.appendingPathComponent("ipod-copy.json")
    }

    private static func decoder() -> JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }

    func load() -> DatabaseContents {
        guard let data = try? Data(contentsOf: url) else { return DatabaseContents() }
        if let c = try? Self.decoder().decode(DatabaseContents.self, from: data) { return c }
        return DatabaseContents()
    }

    func save(_ contents: DatabaseContents) { write(contents, to: url) }

    func loadCopy() -> IPodCopy {
        guard let data = try? Data(contentsOf: copyURL) else { return IPodCopy() }
        if let c = try? Self.decoder().decode(IPodCopy.self, from: data) { return c }
        // Пошкоджений файл не стираємо, а відкладаємо поруч.
        let broken = copyURL.deletingLastPathComponent().appendingPathComponent("ipod-copy-broken-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: copyURL, to: broken)
        return IPodCopy()
    }

    func saveCopy(_ copy: IPodCopy) { write(copy, to: copyURL) }

    private func write<T: Encodable>(_ value: T, to target: URL) {
        guard let data = try? Self.encoder().encode(value) else { return }
        queue.async { try? data.write(to: target, options: .atomic) }
    }
}
