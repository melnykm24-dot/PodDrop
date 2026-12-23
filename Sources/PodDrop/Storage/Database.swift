import Foundation

/// Уся база програми — один JSON-файл у ~/Library/Application Support/PodDrop.
/// Записується атомарно, тож навіть при вимкненні живлення не зіпсується.
struct DatabaseContents: Codable {
    var version: Int = 1
    var tracks: [TrackRecord] = []
    var compilations: [Compilation] = []
    var history: [HistoryEntry] = []
    var lastSnapshot: IPodSnapshot?
}

final class Database {
    private let url: URL
    private let queue = DispatchQueue(label: "PodDrop.db")

    init(url: URL = Paths.appSupport.appendingPathComponent("library.json")) {
        self.url = url
    }

    func load() -> DatabaseContents {
        guard let data = try? Data(contentsOf: url) else { return DatabaseContents() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let c = try? dec.decode(DatabaseContents.self, from: data) { return c }
        // Пошкоджений файл не стираємо, а відкладаємо поруч.
        let backup = url.deletingLastPathComponent().appendingPathComponent("library-broken-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: backup)
        return DatabaseContents()
    }

    func save(_ contents: DatabaseContents) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(contents) else { return }
        let target = url
        queue.async {
            try? data.write(to: target, options: .atomic)
        }
    }
}
