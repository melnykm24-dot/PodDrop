import Foundation

/// Читає базу iPod (iPod_Control/iTunes/iTunesDB) прямо з диска, без «Музики».
/// Лише читання: список треків, плейлисти, місце на диску. Нічого не записує.
enum IPodDatabase {
    enum DBError: LocalizedError {
        case notFound, badFormat(String)
        var errorDescription: String? {
            switch self {
            case .notFound: return "На диску iPod немає бази iTunesDB."
            case .badFormat(let s): return "Не вдалося прочитати базу iPod: \(s)"
            }
        }
    }

    struct Chunk { let tag: String; let start: Int; let headerLen: Int; let totalLen: Int }

    static func dbURL(_ volume: URL) -> URL { volume.appendingPathComponent("iPod_Control/iTunes/iTunesDB") }

    static func modificationDate(_ volume: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: dbURL(volume).path)[.modificationDate]) as? Date
    }

    static func snapshot(volume: URL) throws -> IPodSnapshot {
        let url = dbURL(volume)
        guard let data = try? Data(contentsOf: url) else { throw DBError.notFound }
        let parsed = try parse(data)
        let space = IPodMonitor.volumeSpace(volume)
        return IPodSnapshot(name: volume.lastPathComponent, capacity: space?.capacity ?? 0, freeSpace: space?.free ?? 0,
                            tracks: parsed.tracks, playlists: parsed.playlists, takenAt: Date())
    }

    // MARK: - Розбір

    static func u32(_ d: Data, _ o: Int) -> Int {
        guard o + 4 <= d.count else { return 0 }
        return d.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            return Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
        }
    }
    static func u64(_ d: Data, _ o: Int) -> UInt64 { UInt64(u32(d, o)) | UInt64(u32(d, o + 4)) << 32 }
    static func tag(_ d: Data, _ o: Int) -> String {
        guard o + 4 <= d.count else { return "" }
        return String(bytes: d[d.startIndex + o ..< d.startIndex + o + 4], encoding: .ascii) ?? ""
    }
    static func chunk(_ d: Data, _ o: Int) -> Chunk? {
        let t = tag(d, o)
        guard t.hasPrefix("mh"), o + 12 <= d.count else { return nil }
        let h = u32(d, o + 4), tot = u32(d, o + 8)
        guard h >= 12, h <= d.count - o else { return nil }
        return Chunk(tag: t, start: o, headerLen: h, totalLen: tot)
    }

    /// mhod з рядком: тип і текст.
    static func mhod(_ d: Data, _ c: Chunk) -> (type: Int, text: String)? {
        let type = u32(d, c.start + 12)
        guard type < 50 || type == 100 else { return (type, "") }
        let p = c.start + c.headerLen
        let enc = u32(d, p), len = u32(d, p + 4)
        let s = p + 16
        guard len > 0, s + len <= d.count, s + len <= c.start + c.totalLen else { return (type, "") }
        let bytes = d[d.startIndex + s ..< d.startIndex + s + len]
        let text = enc == 2 ? String(decoding: bytes, as: UTF8.self) : (String(data: bytes, encoding: .utf16LittleEndian) ?? "")
        return (type, text)
    }

    static func parse(_ d: Data) throws -> (tracks: [IPodTrack], playlists: [IPodPlaylist]) {
        guard let root = chunk(d, 0), root.tag == "mhbd" else { throw DBError.badFormat("немає заголовка mhbd") }
        var tracks: [IPodTrack] = []
        var idToPID: [Int: String] = [:]
        var playlists: [IPodPlaylist] = []
        var playlistsFromType3: [IPodPlaylist] = []
        var pos = root.headerLen
        let end = min(root.totalLen, d.count)
        while pos < end, let sd = chunk(d, pos), sd.tag == "mhsd" {
            let type = u32(d, pos + 12)
            if let list = chunk(d, pos + sd.headerLen) {
                if type == 1, list.tag == "mhlt" {
                    let count = u32(d, list.start + 8)
                    var p = list.start + list.headerLen
                    for _ in 0..<count {
                        guard let it = chunk(d, p), it.tag == "mhit" else { break }
                        let t = readTrack(d, it)
                        tracks.append(t.track)
                        idToPID[t.id] = t.track.persistentID
                        p += it.totalLen
                    }
                } else if (type == 2 || type == 3), list.tag == "mhlp" {
                    let parsed = readPlaylists(d, list)
                    if type == 2 { playlists = parsed } else { playlistsFromType3 = parsed }
                }
            }
            guard sd.totalLen > 0 else { break }
            pos += sd.totalLen
        }
        let raw = playlists.isEmpty ? playlistsFromType3 : playlists
        let resolved = raw.map { pl in IPodPlaylist(name: pl.name, trackIDs: pl.trackIDs.compactMap { Int($0).flatMap { idToPID[$0] } }) }
        return (tracks, resolved)
    }

    static func readTrack(_ d: Data, _ it: Chunk) -> (id: Int, track: IPodTrack) {
        let s = it.start
        let id = u32(d, s + 16)
        let compilation = s + 30 < d.count ? d[d.startIndex + s + 30] != 0 : false
        let size = u32(d, s + 36)
        let lengthMs = u32(d, s + 40)
        let dbid = it.headerLen >= 120 ? u64(d, s + 112) : UInt64(id)
        let mediaType = it.headerLen >= 212 ? u32(d, s + 208) : 1
        var title = "", album = "", artist = "", albumArtist = "", kind = ""
        let nMhod = u32(d, s + 12)
        var p = s + it.headerLen
        for _ in 0..<nMhod {
            guard let mc = chunk(d, p), mc.tag == "mhod", mc.totalLen > 0 else { break }
            if let m = mhod(d, mc) {
                switch m.type {
                case 1: title = m.text
                case 3: album = m.text
                case 4: artist = m.text
                case 6: kind = m.text
                case 22: albumArtist = m.text
                default: break
                }
            }
            p += mc.totalLen
        }
        let mediaName: String = {
            switch mediaType {
            case 2: return "Відео"
            case 4: return "Подкаст"
            case 8: return "Аудіокнига"
            default: return kind.isEmpty ? "Музика" : kind
            }
        }()
        return (id, IPodTrack(persistentID: String(format: "%016llX", dbid), name: title, artist: artist, album: album,
                              albumArtist: albumArtist, duration: Double(lengthMs) / 1000, size: Int64(size),
                              compilation: compilation, kind: mediaName, matchedRecordID: nil))
    }

    static func readPlaylists(_ d: Data, _ list: Chunk) -> [IPodPlaylist] {
        var out: [IPodPlaylist] = []
        let count = u32(d, list.start + 8)
        var p = list.start + list.headerLen
        for _ in 0..<count {
            guard let pl = chunk(d, p), pl.tag == "mhyp", pl.totalLen > 0 else { break }
            let nMhod = u32(d, pl.start + 12)
            let nItems = u32(d, pl.start + 16)
            let master = u32(d, pl.start + 20) & 0xFF != 0
            var name = ""
            var q = pl.start + pl.headerLen
            for _ in 0..<nMhod {
                guard let mc = chunk(d, q), mc.tag == "mhod", mc.totalLen > 0 else { break }
                if let m = mhod(d, mc), m.type == 1 { name = m.text }
                q += mc.totalLen
            }
            var ids: [String] = []
            for _ in 0..<nItems {
                guard let ip = chunk(d, q), ip.tag == "mhip", ip.totalLen > 0 else { break }
                ids.append(String(u32(d, ip.start + 24)))
                q += ip.totalLen
            }
            if !master && !name.isEmpty { out.append(IPodPlaylist(name: name, trackIDs: ids)) }
            p += pl.totalLen
        }
        return out
    }
}
