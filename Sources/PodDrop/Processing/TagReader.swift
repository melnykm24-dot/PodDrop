import Foundation
import AVFoundation

/// Читає теги й обкладинку, які вже є у файлі.
struct ExistingTags {
    var tags = TrackTags()
    var cover: Data?
}

enum TagReader {
    static func read(_ url: URL) async -> ExistingTags {
        var result = ExistingTags()
        if url.pathExtension.lowercased() == "flac" {
            result = readFLAC(url)
        }
        // Доповнюємо тим, що бачить AVFoundation (ID3, iTunes, QuickTime).
        let asset = AVURLAsset(url: url)
        let formats = (try? await asset.load(.availableMetadataFormats)) ?? []
        var items: [AVMetadataItem] = []
        for f in formats {
            if let m = try? await asset.loadMetadata(for: f) { items.append(contentsOf: m) }
        }
        if let common = try? await asset.load(.commonMetadata) { items.append(contentsOf: common) }

        func str(_ ids: [AVMetadataIdentifier]) async -> String? {
            for id in ids {
                for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id) {
                    if let s = try? await item.load(.stringValue), !s.trimmed.isEmpty { return s.trimmed }
                }
            }
            return nil
        }

        var t = result.tags
        if t.title.isEmpty, let v = await str([.commonIdentifierTitle, .iTunesMetadataSongName, .id3MetadataTitleDescription]) { t.title = v }
        if t.artist.isEmpty, let v = await str([.commonIdentifierArtist, .iTunesMetadataArtist, .id3MetadataLeadPerformer]) { t.artist = v }
        if t.album.isEmpty, let v = await str([.commonIdentifierAlbumName, .iTunesMetadataAlbum, .id3MetadataAlbumTitle]) { t.album = v }
        if t.albumArtist.isEmpty, let v = await str([.iTunesMetadataAlbumArtist, .id3MetadataBand]) { t.albumArtist = v }
        if t.genre.isEmpty, let v = await str([.iTunesMetadataUserGenre, .id3MetadataContentType, .quickTimeMetadataGenre]) { t.genre = v }
        if t.year.isEmpty, let v = await str([.iTunesMetadataReleaseDate, .id3MetadataYear, .id3MetadataRecordingTime, .commonIdentifierCreationDate]) { t.year = String(v.prefix(4)) }
        if t.lyrics.isEmpty, let v = await str([.iTunesMetadataLyrics, .id3MetadataUnsynchronizedLyric]) { t.lyrics = v }
        if t.trackNumber == 0, let v = await str([.id3MetadataTrackNumber]) {
            let parts = v.split(separator: "/")
            t.trackNumber = Int(parts.first ?? "") ?? 0
            if parts.count > 1 { t.trackCount = Int(parts[1]) ?? 0 }
        }
        if t.trackNumber == 0 {
            for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .iTunesMetadataTrackNumber) {
                if let d = try? await item.load(.dataValue), d.count >= 6 {
                    t.trackNumber = Int(d[d.startIndex + 2]) << 8 | Int(d[d.startIndex + 3])
                    t.trackCount = Int(d[d.startIndex + 4]) << 8 | Int(d[d.startIndex + 5])
                }
            }
        }
        result.tags = t

        if result.cover == nil {
            for id in [AVMetadataIdentifier.commonIdentifierArtwork, .iTunesMetadataCoverArt, .id3MetadataAttachedPicture] {
                for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id) {
                    if let d = try? await item.load(.dataValue), !d.isEmpty { result.cover = d; break }
                }
                if result.cover != nil { break }
            }
        }

        // Якщо назви немає зовсім — беремо з імені файлу «01 - Виконавець - Назва».
        if result.tags.title.isEmpty {
            let parsed = parseFileName(url.deletingPathExtension().lastPathComponent)
            result.tags.title = parsed.title
            if result.tags.artist.isEmpty { result.tags.artist = parsed.artist }
            if result.tags.trackNumber == 0 { result.tags.trackNumber = parsed.track }
        }
        return result
    }

    static func parseFileName(_ name: String) -> (track: Int, artist: String, title: String) {
        var s = name.replacingOccurrences(of: "_", with: " ").trimmed
        var track = 0
        if let m = s.range(of: #"^\d{1,3}[\s\.\-]+"#, options: .regularExpression) {
            track = Int(s[m].filter(\.isNumber)) ?? 0
            s.removeSubrange(m)
        }
        let parts = s.components(separatedBy: " - ")
        if parts.count >= 2 {
            return (track, parts[0].trimmed, parts.dropFirst().joined(separator: " - ").trimmed)
        }
        return (track, "", s)
    }

    /// FLAC: блоки VORBIS_COMMENT (4) і PICTURE (6).
    static func readFLAC(_ url: URL) -> ExistingTags {
        var result = ExistingTags()
        guard let h = try? FileHandle(forReadingFrom: url) else { return result }
        defer { try? h.close() }
        guard let magic = try? h.read(upToCount: 4), magic == Data("fLaC".utf8) else { return result }
        var comments: [String: String] = [:]
        var last = false
        while !last {
            guard let header = try? h.read(upToCount: 4), header.count == 4 else { break }
            let b = [UInt8](header)
            last = b[0] & 0x80 != 0
            let type = b[0] & 0x7F
            let len = Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
            guard let block = try? h.read(upToCount: len), block.count == len else { break }
            let bytes = [UInt8](block)
            if type == 4 {
                var p = 0
                func le32() -> Int? {
                    guard p + 4 <= bytes.count else { return nil }
                    let v = Int(bytes[p]) | Int(bytes[p + 1]) << 8 | Int(bytes[p + 2]) << 16 | Int(bytes[p + 3]) << 24
                    p += 4; return v
                }
                guard let vendorLen = le32() else { continue }
                p += vendorLen
                guard let count = le32() else { continue }
                for _ in 0..<count {
                    guard let l = le32(), p + l <= bytes.count else { break }
                    let s = String(decoding: bytes[p..<(p + l)], as: UTF8.self)
                    p += l
                    if let eq = s.firstIndex(of: "=") {
                        let key = s[..<eq].uppercased()
                        comments[key] = String(s[s.index(after: eq)...])
                    }
                }
            } else if type == 6, result.cover == nil {
                var p = 0
                func be32() -> Int? {
                    guard p + 4 <= bytes.count else { return nil }
                    let v = Int(bytes[p]) << 24 | Int(bytes[p + 1]) << 16 | Int(bytes[p + 2]) << 8 | Int(bytes[p + 3])
                    p += 4; return v
                }
                guard let picType = be32(), let mimeLen = be32() else { continue }
                p += mimeLen
                guard let descLen = be32() else { continue }
                p += descLen + 16
                guard let dataLen = be32(), p + dataLen <= bytes.count else { continue }
                if picType == 3 || result.cover == nil {
                    result.cover = Data(bytes[p..<(p + dataLen)])
                }
            }
        }
        var t = TrackTags()
        t.title = comments["TITLE"] ?? ""
        t.artist = comments["ARTIST"] ?? ""
        t.album = comments["ALBUM"] ?? ""
        t.albumArtist = comments["ALBUMARTIST"] ?? comments["ALBUM ARTIST"] ?? ""
        t.genre = comments["GENRE"] ?? ""
        t.year = String((comments["DATE"] ?? comments["YEAR"] ?? "").prefix(4))
        t.lyrics = comments["LYRICS"] ?? comments["UNSYNCEDLYRICS"] ?? ""
        let tn = (comments["TRACKNUMBER"] ?? "").split(separator: "/")
        t.trackNumber = Int(tn.first ?? "") ?? 0
        t.trackCount = Int(comments["TRACKTOTAL"] ?? comments["TOTALTRACKS"] ?? (tn.count > 1 ? String(tn[1]) : "")) ?? 0
        let dn = (comments["DISCNUMBER"] ?? "").split(separator: "/")
        t.discNumber = Int(dn.first ?? "") ?? 0
        t.discCount = Int(comments["DISCTOTAL"] ?? comments["TOTALDISCS"] ?? (dn.count > 1 ? String(dn[1]) : "")) ?? 0
        t.compilation = comments["COMPILATION"] == "1"
        result.tags = t
        return result
    }
}
