import Foundation

/// Мінімальний запис тегів iTunes у .m4a/.m4v/.m4b файли (атоми moov/udta/meta/ilst).
/// Вміє: назву, виконавця, альбом, виконавця альбому, номер треку і диска, рік, жанр,
/// текст пісні, обкладинку, позначки «Збірка» (cpil) і «Без пауз» (pgap), тип медіа (stik).
/// Якщо moov стоїть перед аудіоданими, зсуви в таблицях stco/co64 виправляються.
enum MP4Tagger {
    enum TagError: LocalizedError {
        case notMP4, noMoov, writeFailed(String)
        var errorDescription: String? {
            switch self {
            case .notMP4: return "Файл не схожий на MP4/M4A."
            case .noMoov: return "У файлі немає блоку moov."
            case .writeFailed(let s): return "Не вдалося записати теги: \(s)"
            }
        }
    }

    struct Box {
        var type: String
        var start: Int      // зсув початку заголовка
        var headerSize: Int
        var size: Int       // повний розмір разом із заголовком
        var payloadStart: Int { start + headerSize }
        var end: Int { start + size }
    }

    static func write(tags: TrackTags, cover: Data?, kind: MediaKind, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let top = parseBoxes(data, from: 0, to: data.count)
        guard top.contains(where: { $0.type == "ftyp" }) else { throw TagError.notMP4 }
        guard let moov = top.first(where: { $0.type == "moov" }) else { throw TagError.noMoov }

        let ilst = buildIlst(tags: tags, cover: cover, kind: kind)
        try writeIlst(ilst, data: data, moov: moov, to: url)
    }

    /// Записує або міняє лише текст пісні (©lyr), решту тегів файлу не чіпає.
    static func setLyrics(_ lyrics: String, in url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let top = parseBoxes(data, from: 0, to: data.count)
        guard top.contains(where: { $0.type == "ftyp" }) else { throw TagError.notMP4 }
        guard let moov = top.first(where: { $0.type == "moov" }) else { throw TagError.noMoov }
        let lyr = "\u{A9}lyr"
        var items = Data()
        for b in existingIlstItems(data, moov: moov) where b.type != lyr {
            items.append(data.subdata(in: b.start..<b.end))
        }
        if let t = text(lyr, lyrics) { items.append(t) }
        try writeIlst(box("ilst", items), data: data, moov: moov, to: url)
    }

    /// Атоми всередині наявного moov/udta/meta/ilst.
    static func existingIlstItems(_ data: Data, moov: Box) -> [Box] {
        for udta in parseBoxes(data, from: moov.payloadStart, to: moov.end) where udta.type == "udta" {
            for meta in parseBoxes(data, from: udta.payloadStart, to: udta.end) where meta.type == "meta" {
                // meta — «повний» атом: 4 байти версії/прапорців перед дітьми.
                for ilst in parseBoxes(data, from: meta.payloadStart + 4, to: meta.end) where ilst.type == "ilst" {
                    return parseBoxes(data, from: ilst.payloadStart, to: ilst.end)
                }
            }
        }
        return []
    }

    static func writeIlst(_ ilst: Data, data: Data, moov: Box, to url: URL) throws {
        var newMoov = rebuildMoov(data: data, moov: moov, ilst: ilst)
        let delta = newMoov.count - moov.size
        if delta != 0 {
            // Чанки, що лежать після старого moov, зсунуться на delta.
            patchChunkOffsets(in: &newMoov, threshold: moov.end, delta: delta)
        }

        var out = Data(capacity: data.count + delta)
        out.append(data.subdata(in: 0..<moov.start))
        out.append(newMoov)
        out.append(data.subdata(in: moov.end..<data.count))

        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        do {
            try out.write(to: tmp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw TagError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: - Парсинг

    static func parseBoxes(_ data: Data, from: Int, to: Int) -> [Box] {
        var boxes: [Box] = []
        var pos = from
        while pos + 8 <= to {
            var size = Int(readU32(data, pos))
            let type = String(bytes: data[(pos + 4)..<(pos + 8)], encoding: .isoLatin1) ?? "????"
            var header = 8
            if size == 1 {
                guard pos + 16 <= to else { break }
                size = Int(readU64(data, pos + 8))
                header = 16
            } else if size == 0 {
                size = to - pos
            }
            guard size >= header, pos + size <= to else { break }
            boxes.append(Box(type: type, start: pos, headerSize: header, size: size))
            pos += size
        }
        return boxes
    }

    static func readU32(_ d: Data, _ o: Int) -> UInt32 {
        d.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            let i = o
            return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
        }
    }

    static func readU64(_ d: Data, _ o: Int) -> UInt64 {
        UInt64(readU32(d, o)) << 32 | UInt64(readU32(d, o + 4))
    }

    // MARK: - Збирання

    static func box(_ type: String, _ payload: Data) -> Data {
        var d = Data()
        d.appendU32(UInt32(payload.count + 8))
        d.append(type.data(using: .isoLatin1)!)
        d.append(payload)
        return d
    }

    /// Атом із вкладеним data-атомом, як у iTunes.
    static func item(_ type: String, dataType: UInt32, _ value: Data) -> Data {
        var payload = Data()
        payload.appendU32(dataType)   // версія 0 + тип
        payload.appendU32(0)          // локаль
        payload.append(value)
        return box(type, box("data", payload))
    }

    static func text(_ type: String, _ s: String) -> Data? {
        let t = s.trimmed
        guard !t.isEmpty else { return nil }
        return item(type, dataType: 1, Data(t.utf8))
    }

    static func flag(_ type: String, _ v: UInt8) -> Data {
        item(type, dataType: 21, Data([v]))
    }

    static func buildIlst(tags: TrackTags, cover: Data?, kind: MediaKind) -> Data {
        var items = Data()
        let nam = "\u{A9}nam", art = "\u{A9}ART", alb = "\u{A9}alb", day = "\u{A9}day", gen = "\u{A9}gen", lyr = "\u{A9}lyr", too = "\u{A9}too"
        // Для подкастів повна дата випуску (так її показує iPod), для решти — рік.
        let date = tags.releaseDate.count == 10 ? tags.releaseDate + "T12:00:00Z" : tags.year
        [text(nam, tags.title), text(art, tags.artist), text("aART", tags.albumArtist), text(alb, tags.album),
         text(day, date), text(gen, tags.genre), text(lyr, tags.lyrics), text("\u{A9}wrt", tags.narrator), text(too, "PodDrop")]
            .compactMap { $0 }.forEach { items.append($0) }

        if tags.trackNumber > 0 {
            var v = Data()
            v.appendU16(0); v.appendU16(UInt16(clamping: tags.trackNumber)); v.appendU16(UInt16(clamping: tags.trackCount)); v.appendU16(0)
            items.append(item("trkn", dataType: 0, v))
        }
        if tags.discNumber > 0 {
            var v = Data()
            v.appendU16(0); v.appendU16(UInt16(clamping: tags.discNumber)); v.appendU16(UInt16(clamping: tags.discCount))
            items.append(item("disk", dataType: 0, v))
        }
        let described = kind.isVideo || kind == .podcast || kind == .audiobook
        if described, let d = text("desc", String(tags.summary.prefix(255))) { items.append(d) }
        if described, tags.summary.count > 255, let d = text("ldes", tags.summary) { items.append(d) }
        items.append(flag("cpil", tags.compilation ? 1 : 0))
        items.append(flag("pgap", tags.gapless ? 1 : 0))
        switch kind {
        case .audiobook: items.append(flag("stik", 2))
        case .podcast: items.append(flag("stik", 21)); items.append(flag("pcst", 1))
        case .video: items.append(flag("stik", 9))
        case .tvShow:
            items.append(flag("stik", 10))
            if let t = text("tvsh", tags.tvShow) { items.append(t) }
            if tags.season > 0 { var v = Data(); v.appendU32(UInt32(tags.season)); items.append(item("tvsn", dataType: 21, v)) }
            if tags.episode > 0 { var v = Data(); v.appendU32(UInt32(tags.episode)); items.append(item("tves", dataType: 21, v)) }
        case .musicVideo: items.append(flag("stik", 6))
        case .music: items.append(flag("stik", 1))
        }
        if let cover, !cover.isEmpty {
            let isPNG = cover.starts(with: [0x89, 0x50, 0x4E, 0x47])
            items.append(item("covr", dataType: isPNG ? 14 : 13, cover))
        }
        return box("ilst", items)
    }

    static func buildMeta(ilst: Data) -> Data {
        var hdlr = Data()
        hdlr.appendU32(0)                       // version/flags
        hdlr.appendU32(0)                       // pre_defined
        hdlr.append("mdir".data(using: .ascii)!)
        hdlr.append("appl".data(using: .ascii)!)
        hdlr.appendU32(0); hdlr.appendU32(0)    // reserved
        hdlr.append(0)                          // порожнє ім'я
        var payload = Data()
        payload.appendU32(0)                    // meta — full box
        payload.append(box("hdlr", hdlr))
        payload.append(ilst)
        payload.append(box("free", Data(count: 1024)))  // запас для майбутніх правок
        return box("meta", payload)
    }

    static func rebuildMoov(data: Data, moov: Box, ilst: Data) -> Data {
        let children = parseBoxes(data, from: moov.payloadStart, to: moov.end)
        var payload = Data()
        var udtaChildren = Data()
        for child in children {
            if child.type == "udta" {
                // Залишаємо все з udta, крім старого meta.
                for sub in parseBoxes(data, from: child.payloadStart, to: child.end) where sub.type != "meta" {
                    udtaChildren.append(data.subdata(in: sub.start..<sub.end))
                }
            } else {
                payload.append(data.subdata(in: child.start..<child.end))
            }
        }
        udtaChildren.append(buildMeta(ilst: ilst))
        payload.append(box("udta", udtaChildren))
        return box("moov", payload)
    }

    /// Виправляє абсолютні зсуви чанків у stco/co64 всередині вже зібраного moov.
    static func patchChunkOffsets(in moov: inout Data, threshold: Int, delta: Int) {
        let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "edts", "dinf"]
        func walk(_ from: Int, _ to: Int) {
            for b in parseBoxes(moov, from: from, to: to) {
                if containers.contains(b.type) {
                    walk(b.payloadStart, b.end)
                } else if b.type == "stco" {
                    let count = Int(readU32(moov, b.payloadStart + 4))
                    var p = b.payloadStart + 8
                    for _ in 0..<count where p + 4 <= b.end {
                        let v = Int(readU32(moov, p))
                        if v >= threshold { moov.replaceU32(at: p, UInt32(truncatingIfNeeded: v + delta)) }
                        p += 4
                    }
                } else if b.type == "co64" {
                    let count = Int(readU32(moov, b.payloadStart + 4))
                    var p = b.payloadStart + 8
                    for _ in 0..<count where p + 8 <= b.end {
                        let v = Int(readU64(moov, p))
                        if v >= threshold { moov.replaceU64(at: p, UInt64(v + delta)) }
                        p += 8
                    }
                }
            }
        }
        walk(0, moov.count)
    }
}

extension Data {
    mutating func appendU16(_ v: UInt16) { append(contentsOf: [UInt8(v >> 8), UInt8(v & 0xFF)]) }
    mutating func appendU32(_ v: UInt32) {
        append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
    }
    mutating func replaceU32(at o: Int, _ v: UInt32) {
        let bytes: [UInt8] = [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        replaceSubrange(o..<(o + 4), with: bytes)
    }
    mutating func replaceU64(at o: Int, _ v: UInt64) {
        replaceU32(at: o, UInt32(v >> 32))
        replaceU32(at: o + 4, UInt32(v & 0xFFFF_FFFF))
    }
}
