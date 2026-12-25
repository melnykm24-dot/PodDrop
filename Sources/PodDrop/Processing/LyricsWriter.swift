import Foundation

/// Вшиває текст пісні в уже готовий файл (у тому числі просто на iPod),
/// не чіпаючи решти тегів: MP4/M4A — атом ©lyr, MP3 — кадр ID3 USLT.
enum LyricsWriter {
    enum Failure: Error, LocalizedError {
        case unsupported(String), badID3
        var errorDescription: String? {
            switch self {
            case .unsupported(let e): return "формат .\(e) не підтримує тексти"
            case .badID3: return "незвичний тег ID3 у файлі"
            }
        }
    }

    static func write(_ lyrics: String, to url: URL) throws {
        switch url.pathExtension.lowercased() {
        case "m4a", "m4b", "m4p", "mp4", "m4v", "aac", "alac": try MP4Tagger.setLyrics(lyrics, in: url)
        case "mp3": try ID3Lyrics.set(lyrics, in: url)
        default: throw Failure.unsupported(url.pathExtension)
        }
    }

    /// Файл трека на змонтованому iPod за шляхом із бази (":iPod_Control:Music:F00:ABCD.mp3").
    static func fileOnIPod(_ ipodPath: String, mount: URL) -> URL {
        let rel = ipodPath.split(separator: ":").joined(separator: "/")
        return mount.appendingPathComponent(rel)
    }
}

/// Мінімальна правка ID3v2.3/2.4: прибирає старі USLT і додає новий.
enum ID3Lyrics {
    static func set(_ lyrics: String, in url: URL) throws {
        let data = try Data(contentsOf: url)
        var version: UInt8 = 3
        var frames = Data()
        var audioStart = 0
        if data.count >= 10, data.prefix(3) == Data("ID3".utf8) {
            version = data[3]
            let flags = data[5]
            guard version == 3 || version == 4, flags & 0x80 == 0 /* unsync */, flags & 0x40 == 0 /* ext header */ else {
                throw LyricsWriter.Failure.badID3
            }
            let size = syncsafe(data, 6)
            audioStart = 10 + size + (flags & 0x10 != 0 ? 10 : 0)
            guard audioStart <= data.count else { throw LyricsWriter.Failure.badID3 }
            var pos = 10
            let end = 10 + size
            while pos + 10 <= end {
                let id = data.subdata(in: pos..<(pos + 4))
                if id.first == 0 { break }   // далі — заповнення
                let fsize = version == 4 ? syncsafe(data, pos + 4) : Int(be32(data, pos + 4))
                guard fsize >= 0, pos + 10 + fsize <= end else { throw LyricsWriter.Failure.badID3 }
                if id != Data("USLT".utf8) { frames.append(data.subdata(in: pos..<(pos + 10 + fsize))) }
                pos += 10 + fsize
            }
        }
        let text = lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            // Кодування 1 = UTF-16 з BOM, мова «eng», порожній опис.
            var body = Data([1]) + Data("eng".utf8)
            body.append(contentsOf: [0xFF, 0xFE, 0x00, 0x00])   // BOM + порожній опис
            body.append(contentsOf: [0xFF, 0xFE])
            body.append(text.data(using: .utf16LittleEndian)!)
            var f = Data("USLT".utf8)
            f.append(version == 4 ? syncsafeBytes(body.count) : be32Bytes(body.count))
            f.append(contentsOf: [0, 0])
            f.append(body)
            frames.append(f)
        }
        let padding = 1024
        var out = Data("ID3".utf8)
        out.append(contentsOf: [version, 0, 0])
        out.append(syncsafeBytes(frames.count + padding))
        out.append(frames)
        out.append(Data(count: padding))
        out.append(data.subdata(in: audioStart..<data.count))

        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        do {
            try out.write(to: tmp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    static func syncsafe(_ d: Data, _ o: Int) -> Int {
        (Int(d[o]) & 0x7F) << 21 | (Int(d[o + 1]) & 0x7F) << 14 | (Int(d[o + 2]) & 0x7F) << 7 | (Int(d[o + 3]) & 0x7F)
    }
    static func be32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[o]) << 24 | UInt32(d[o + 1]) << 16 | UInt32(d[o + 2]) << 8 | UInt32(d[o + 3])
    }
    static func syncsafeBytes(_ n: Int) -> Data {
        Data([UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)])
    }
    static func be32Bytes(_ n: Int) -> Data {
        Data([UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
    }
}
