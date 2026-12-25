import Foundation
import AVFoundation

/// Перетворення в AAC (M4A) для форматів, які iPod не грає, і зшивання аудіокниги з кількох файлів в один M4B з главами.
enum AudioExport {
    /// Будь-який звук, який читає macOS (OGG/Opus там, де macOS їх відкриває, CAF тощо), → AAC у M4A.
    static func toM4A(input: URL, output: URL) async throws {
        try await export(AVURLAsset(url: input), to: output)
    }

    static func export(_ asset: AVAsset, to output: URL) async throws {
        try? FileManager.default.removeItem(at: output)
        guard let s = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw ConversionError.cannotCreate("macOS не може перетворити цей файл у формат для iPod.")
        }
        s.outputURL = output
        s.outputFileType = .m4a
        s.shouldOptimizeForNetworkUse = true   // moov на початку файлу
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            s.exportAsynchronously {
                switch s.status {
                case .completed: c.resume()
                default: c.resume(throwing: ConversionError.failed(s.error?.localizedDescription ?? "Перетворення не вдалося."))
                }
            }
        }
    }

    /// Кілька файлів книги → один M4B. Повертає глави: назва й початок у секундах, і загальну тривалість.
    static func stitch(_ parts: [(url: URL, title: String)], output: URL) async throws -> (chapters: [(String, Double)], duration: Double) {
        let comp = AVMutableComposition()
        guard let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ConversionError.cannotCreate("Не вдалося почати збирати книгу.")
        }
        var cursor = CMTime.zero
        var chapters: [(String, Double)] = []
        for p in parts {
            let asset = AVURLAsset(url: p.url)
            guard let src = try await asset.loadTracks(withMediaType: .audio).first else {
                throw ConversionError.failed("У файлі «\(p.url.lastPathComponent)» немає звуку.")
            }
            let dur = try await asset.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: src, at: cursor)
            chapters.append((p.title, cursor.seconds))
            cursor = cursor + dur
        }
        let tmp = output.deletingPathExtension().appendingPathExtension("m4a")
        try await export(comp, to: tmp)
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: tmp, to: output)
        return (chapters, cursor.seconds)
    }
}

/// Глави в MP4/M4B у вигляді текстової доріжки QuickTime (так їх пише iTunes і читає iPod).
enum MP4Chapters {
    typealias Box = MP4Tagger.Box

    static func u16(_ v: Int) -> Data { Data([UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }
    static func u32(_ v: Int) -> Data { Data([UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }
    static func box(_ t: String, _ p: Data) -> Data { MP4Tagger.box(t, p) }
    static func full(_ t: String, _ p: Data) -> Data { box(t, u32(0) + p) }

    static func add(_ chapters: [(String, Double)], duration: Double, to url: URL) throws {
        guard !chapters.isEmpty else { return }
        let data = try Data(contentsOf: url)
        let top = MP4Tagger.parseBoxes(data, from: 0, to: data.count)
        guard let moov = top.first(where: { $0.type == "moov" }) else { throw MP4Tagger.TagError.noMoov }
        let kids = MP4Tagger.parseBoxes(data, from: moov.payloadStart, to: moov.end)
        guard let mvhd = kids.first(where: { $0.type == "mvhd" }) else { throw MP4Tagger.TagError.noMoov }

        // mvhd: шкала часу і наступний номер доріжки (останні 4 байти).
        let v1 = data[mvhd.payloadStart] == 1
        let movieScale = Int(MP4Tagger.readU32(data, mvhd.payloadStart + (v1 ? 20 : 12)))
        let nextID = Int(MP4Tagger.readU32(data, mvhd.end - 4))
        let chapterID = max(nextID, 2)

        // Тексти глав.
        var samples = Data()
        var sizes: [Int] = []
        for (title, _) in chapters {
            let t = Data(title.utf8.prefix(1000))
            var s = u16(t.count) + t
            s.append(contentsOf: [0, 0, 0, 0x0C, 0x65, 0x6E, 0x63, 0x64, 0, 0, 1, 0])   // encd: UTF-8
            sizes.append(s.count)
            samples.append(s)
        }
        let totalMs = max(Int((duration * 1000).rounded()), 1)
        var deltas: [Int] = []
        for (i, c) in chapters.enumerated() {
            let start = Int((c.1 * 1000).rounded())
            let end = i + 1 < chapters.count ? Int((chapters[i + 1].1 * 1000).rounded()) : totalMs
            deltas.append(max(end - start, 1))
        }

        // Доріжка глав. stco — останній атом усього moov, щоб потім вписати зсув.
        let identity = u32(0x10000) + u32(0) + u32(0) + u32(0) + u32(0x10000) + u32(0) + u32(0) + u32(0) + u32(0x40000000)
        let tkhd = full("tkhd", u32(0) + u32(0) + u32(chapterID) + u32(0) + u32(Int(duration * Double(max(movieScale, 1))))
                        + Data(count: 8) + u16(0) + u16(0) + u16(0) + u16(0) + identity + u32(0) + u32(0))
        let mdhd = full("mdhd", u32(0) + u32(0) + u32(1000) + u32(totalMs) + u16(0x55C4) + u16(0))
        let hdlr = full("hdlr", u32(0) + Data("text".utf8) + Data(count: 12) + Data("Chapters".utf8) + Data([0]))
        let gmin = full("gmin", u16(0x40) + u16(0x8000) + u16(0x8000) + u16(0x8000) + u16(0) + u16(0))
        let gmhd = box("gmhd", gmin + box("text", identity))
        let dinf = box("dinf", full("dref", u32(1) + box("url ", u32(1))))
        var textEntry = Data(count: 6) + u16(1)                 // reserved, data_reference_index
        textEntry += u32(0) + u32(1)                            // displayFlags, justification
        textEntry += Data(count: 6) + Data(count: 8) + Data(count: 8) // bgColor, defaultTextBox, reserved
        textEntry += u16(0) + u16(0) + Data([0]) + u16(0)       // font number, face, reserved
        textEntry += Data(count: 6) + Data([0])                 // foreColor, порожня назва шрифту
        let stsd = full("stsd", u32(1) + box("text", textEntry))
        var stts = u32(deltas.count); for d in deltas { stts += u32(1) + u32(d) }
        var stsz = u32(0) + u32(sizes.count); for s in sizes { stsz += u32(s) }
        let stsc = u32(1) + u32(1) + u32(sizes.count) + u32(1)
        let stbl = box("stbl", stsd + full("stts", stts) + full("stsz", stsz) + full("stsc", stsc) + full("stco", u32(1) + u32(0)))
        let chapterTrak = box("trak", tkhd + box("mdia", mdhd + hdlr + box("minf", gmhd + dinf + stbl)))

        // Новий moov: mvhd з новим номером, звукова доріжка з посиланням tref/chap, решта як є, глави в кінці.
        var payload = Data()
        var linked = false
        for k in kids {
            var chunk = data.subdata(in: k.start..<k.end)
            if k.type == "mvhd" {
                chunk.replaceSubrange((chunk.count - 4)..<chunk.count, with: u32(chapterID + 1))
            } else if k.type == "trak", !linked, isSound(data, k) {
                var t = Data()
                for c in MP4Tagger.parseBoxes(data, from: k.payloadStart, to: k.end) where c.type != "tref" {
                    t.append(data.subdata(in: c.start..<c.end))
                    if c.type == "tkhd" { t.append(box("tref", box("chap", u32(chapterID)))) }
                }
                chunk = box("trak", t)
                linked = true
            }
            payload.append(chunk)
        }
        guard linked else { throw MP4Tagger.TagError.noMoov }
        payload.append(chapterTrak)
        var newMoov = box("moov", payload)
        let delta = newMoov.count - moov.size
        if delta != 0 { MP4Tagger.patchChunkOffsets(in: &newMoov, threshold: moov.end, delta: delta) }
        let mdatOffset = data.count + delta + 8
        newMoov.replaceSubrange((newMoov.count - 4)..<newMoov.count, with: u32(mdatOffset))

        var out = Data(capacity: data.count + delta + samples.count + 8)
        out.append(data.subdata(in: 0..<moov.start))
        out.append(newMoov)
        out.append(data.subdata(in: moov.end..<data.count))
        out.append(box("mdat", samples))
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        try out.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    static func isSound(_ d: Data, _ trak: Box) -> Bool {
        for m in MP4Tagger.parseBoxes(d, from: trak.payloadStart, to: trak.end) where m.type == "mdia" {
            for h in MP4Tagger.parseBoxes(d, from: m.payloadStart, to: m.end) where h.type == "hdlr" {
                return String(bytes: d[(h.payloadStart + 8)..<(h.payloadStart + 12)], encoding: .isoLatin1) == "soun"
            }
        }
        return false
    }
}
