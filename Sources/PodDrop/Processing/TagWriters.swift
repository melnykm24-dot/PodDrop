import Foundation
import AVFoundation

/// Теги у FLAC (Vorbis comment + PICTURE), не чіпаючи звуку.
enum FLACTagger {
    enum Failure: Error, LocalizedError {
        case notFLAC
        var errorDescription: String? { "це не FLAC" }
    }

    static func le32(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]) }
    static func be32(_ v: Int) -> Data { Data([UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }
    static func block(_ type: UInt8, _ body: Data, last: Bool) -> Data {
        var d = Data([type | (last ? 0x80 : 0)])
        d.append(contentsOf: [UInt8((body.count >> 16) & 0xFF), UInt8((body.count >> 8) & 0xFF), UInt8(body.count & 0xFF)])
        d.append(body)
        return d
    }

    static func comments(_ t: TrackTags, kind: MediaKind) -> [String] {
        var c: [(String, String)] = [("TITLE", t.title), ("ARTIST", t.artist), ("ALBUM", t.album), ("ALBUMARTIST", t.albumArtist),
                                     ("DATE", t.releaseDate.count == 10 ? t.releaseDate : t.year), ("GENRE", t.genre), ("LYRICS", t.lyrics),
                                     ("COMPOSER", t.narrator), ("DESCRIPTION", t.summary)]
        if t.trackNumber > 0 { c.append(("TRACKNUMBER", String(t.trackNumber))) }
        if t.trackCount > 0 { c.append(("TRACKTOTAL", String(t.trackCount))) }
        if t.discNumber > 0 { c.append(("DISCNUMBER", String(t.discNumber))) }
        if t.discCount > 0 { c.append(("DISCTOTAL", String(t.discCount))) }
        if t.compilation { c.append(("COMPILATION", "1")) }
        return c.filter { !$0.1.trimmed.isEmpty }.map { "\($0.0)=\($0.1)" }
    }

    static func write(tags: TrackTags, cover: Data?, kind: MediaKind = .music, to url: URL) throws {
        let data = try Data(contentsOf: url)
        guard data.count > 8, data.prefix(4) == Data("fLaC".utf8) else { throw Failure.notFLAC }
        var pos = 4
        var keep: [(UInt8, Data)] = []
        var last = false
        while !last, pos + 4 <= data.count {
            let h = data[pos]
            last = h & 0x80 != 0
            let type = h & 0x7F
            let len = Int(data[pos + 1]) << 16 | Int(data[pos + 2]) << 8 | Int(data[pos + 3])
            guard pos + 4 + len <= data.count else { throw Failure.notFLAC }
            let body = data.subdata(in: (pos + 4)..<(pos + 4 + len))
            if type != 1 && type != 4 && type != 6 { keep.append((type, body)) }
            pos += 4 + len
        }
        var vc = Data()
        let vendor = Data("PodDrop".utf8)
        vc.append(le32(vendor.count)); vc.append(vendor)
        let cs = comments(tags, kind: kind)
        vc.append(le32(cs.count))
        for s in cs { let d = Data(s.utf8); vc.append(le32(d.count)); vc.append(d) }
        keep.append((4, vc))
        if let cover, !cover.isEmpty {
            let isPNG = cover.starts(with: [0x89, 0x50, 0x4E, 0x47])
            let mime = Data((isPNG ? "image/png" : "image/jpeg").utf8)
            let size = ImageUtil.pixelSize(cover)
            var p = be32(3) + be32(mime.count) + mime + be32(0)
            p += be32(Int(size?.width ?? 0)) + be32(Int(size?.height ?? 0)) + be32(24) + be32(0)
            p += be32(cover.count) + cover
            if p.count < 0xFFFFFF { keep.append((6, p)) }
        }
        keep.append((1, Data(count: 4096)))
        var out = Data("fLaC".utf8)
        for (i, b) in keep.enumerated() { out.append(block(b.0, b.1, last: i == keep.count - 1)) }
        out.append(data.subdata(in: pos..<data.count))
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        try out.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    /// WAV/AIFF/ALAC без втрат → FLAC у повній роздільності (24/96 лишається 24/96).
    static func encode(input: URL, output: URL) throws {
        let src = try AVAudioFile(forReading: input)
        let sd = src.fileFormat.streamDescription.pointee
        let bits = max(16, min(Int(AudioConverter.sourceBits(src)), 24))
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatFLAC,
            AVSampleRateKey: sd.mSampleRate,
            AVNumberOfChannelsKey: src.fileFormat.channelCount,
            AVEncoderBitDepthHintKey: bits
        ]
        try? FileManager.default.removeItem(at: output)
        let dst = try AVAudioFile(forWriting: output, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk: AVAudioFrameCount = 65_536
        guard let buf = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: chunk) else { throw FLACTagger.Failure.notFLAC }
        while src.framePosition < src.length {
            let left = AVAudioFrameCount(min(Int64(chunk), src.length - src.framePosition))
            try src.read(into: buf, frameCount: left)
            if buf.frameLength == 0 { break }
            try dst.write(from: buf)
        }
    }
}

/// Мінімальний запис ID3v2 у MP3: назва, виконавці, альбом, рік, номери, жанр, текст, обкладинка. Решта кадрів лишається.
enum ID3Tags {
    static func write(tags t: TrackTags, cover: Data?, to url: URL) throws {
        let data = try Data(contentsOf: url)
        var version: UInt8 = 3
        var frames = Data()
        var audioStart = 0
        let ours: Set<String> = ["TIT2", "TPE1", "TPE2", "TALB", "TYER", "TDRC", "TRCK", "TPOS", "TCON", "TCMP", "USLT", "APIC", "TCOM", "COMM"]
        if data.count >= 10, data.prefix(3) == Data("ID3".utf8) {
            version = data[3]
            let flags = data[5]
            guard version == 3 || version == 4, flags & 0xC0 == 0 else { throw LyricsWriter.Failure.badID3 }
            let size = ID3Lyrics.syncsafe(data, 6)
            audioStart = 10 + size + (flags & 0x10 != 0 ? 10 : 0)
            guard audioStart <= data.count else { throw LyricsWriter.Failure.badID3 }
            var pos = 10
            let end = 10 + size
            while pos + 10 <= end {
                let idData = data.subdata(in: pos..<(pos + 4))
                if idData.first == 0 { break }
                let fsize = version == 4 ? ID3Lyrics.syncsafe(data, pos + 4) : Int(ID3Lyrics.be32(data, pos + 4))
                guard fsize >= 0, pos + 10 + fsize <= end else { throw LyricsWriter.Failure.badID3 }
                let id = String(bytes: idData, encoding: .isoLatin1) ?? ""
                if !ours.contains(id) { frames.append(data.subdata(in: pos..<(pos + 10 + fsize))) }
                pos += 10 + fsize
            }
        }
        func frame(_ id: String, _ body: Data) {
            frames.append(Data(id.utf8))
            frames.append(version == 4 ? ID3Lyrics.syncsafeBytes(body.count) : ID3Lyrics.be32Bytes(body.count))
            frames.append(contentsOf: [0, 0])
            frames.append(body)
        }
        func text(_ id: String, _ s: String) {
            let v = s.trimmed
            guard !v.isEmpty else { return }
            var b = Data([1, 0xFF, 0xFE])
            b.append(v.data(using: .utf16LittleEndian)!)
            frame(id, b)
        }
        text("TIT2", t.title); text("TPE1", t.artist); text("TPE2", t.albumArtist); text("TALB", t.album)
        text(version == 4 ? "TDRC" : "TYER", version == 4 && t.releaseDate.count == 10 ? t.releaseDate : String(t.year.prefix(4)))
        if t.trackNumber > 0 { text("TRCK", t.trackCount > 0 ? "\(t.trackNumber)/\(t.trackCount)" : "\(t.trackNumber)") }
        if t.discNumber > 0 { text("TPOS", t.discCount > 0 ? "\(t.discNumber)/\(t.discCount)" : "\(t.discNumber)") }
        text("TCON", t.genre); text("TCOM", t.narrator)
        if t.compilation { text("TCMP", "1") }
        if !t.lyrics.trimmed.isEmpty {
            var b = Data([1]) + Data("eng".utf8)
            b.append(contentsOf: [0xFF, 0xFE, 0, 0, 0xFF, 0xFE])
            b.append(t.lyrics.trimmed.data(using: .utf16LittleEndian)!)
            frame("USLT", b)
        }
        if let cover, !cover.isEmpty {
            let isPNG = cover.starts(with: [0x89, 0x50, 0x4E, 0x47])
            var b = Data([0]) + Data((isPNG ? "image/png" : "image/jpeg").utf8) + Data([0, 3, 0])
            b.append(cover)
            frame("APIC", b)
        }
        var out = Data("ID3".utf8)
        out.append(contentsOf: [version, 0, 0])
        out.append(ID3Lyrics.syncsafeBytes(frames.count + 2048))
        out.append(frames)
        out.append(Data(count: 2048))
        out.append(data.subdata(in: audioStart..<data.count))
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        try out.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }
}

/// Теги в будь-якому підтримуваному файлі (для архівних копій).
enum AnyTagger {
    static func write(tags: TrackTags, cover: Data?, kind: MediaKind, to url: URL) throws {
        switch url.pathExtension.lowercased() {
        case "m4a", "m4b", "m4v", "mp4": try MP4Tagger.write(tags: tags, cover: cover, kind: kind, to: url)
        case "mp3": try ID3Tags.write(tags: tags, cover: cover, to: url)
        case "flac": try FLACTagger.write(tags: tags, cover: cover, kind: kind, to: url)
        default: break
        }
    }
}
