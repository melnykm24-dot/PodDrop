import XCTest
import AVFoundation
import AppKit
@testable import PodDrop

/// FLAC у CD-якості має ставати ALAC біт у біт; обкладинка з FLAC має доходити до файлу і читатися macOS.
final class LosslessAndCoverTests: XCTestCase {
    func tmpDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// 16-бітний стерео-FLAC з випадковими семплами, записаний цілими числами (без округлень float).
    func makeIntFlac(_ url: URL, seconds: Double) throws -> [Int16] {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100.0,
                                       AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = AVAudioFrameCount(44_100 * seconds)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
        buf.frameLength = frames
        let p = buf.int16ChannelData![0]
        var samples: [Int16] = []
        samples.reserveCapacity(Int(frames) * 2)
        for i in 0..<(Int(frames) * 2) {
            let v = Int16.random(in: -12_000...12_000)
            p[i] = v
            samples.append(v)
        }
        try file.write(from: buf)
        return samples
    }

    func readInt16(_ url: URL) throws -> [Int16] {
        let f = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
        try f.read(into: buf)
        return Array(UnsafeBufferPointer(start: buf.int16ChannelData![0], count: Int(buf.frameLength) * Int(f.processingFormat.channelCount)))
    }

    func testCDFlacIsBitExact() throws {
        let d = try tmpDir()
        let src = d.appendingPathComponent("cd.flac")
        let original: [Int16]
        do { original = try makeIntFlac(src, seconds: 3) } catch { throw XCTSkip("FLAC не створюється: \(error)") }
        let fromFlac = try readInt16(src)
        XCTAssertEqual(fromFlac.count, original.count, "FLAC прочитався не повністю")
        let out = d.appendingPathComponent("out.m4a")
        try AudioConverter.convertToALAC(input: src, output: out)
        let alac = try readInt16(out)
        XCTAssertEqual(alac.count, fromFlac.count, "кількість семплів змінилась")
        let diffs = zip(alac, fromFlac).filter { $0 != $1 }.count
        XCTAssertEqual(diffs, 0, "ALAC має бути біт у біт як FLAC, а відрізняється \(diffs) семплів")
        // І після запису тегів аудіо не змінюється.
        var t = TrackTags(); t.title = "Біт у біт"; t.artist = "Тест"
        try MP4Tagger.write(tags: t, cover: Self.jpeg(600), kind: .music, to: out)
        XCTAssertEqual(try readInt16(out), alac, "запис тегів зіпсував звук")
    }

    // MARK: - Обкладинки

    static func jpeg(_ side: Int, progressive: Bool = false) -> Data {
        let img = NSImage(size: NSSize(width: side, height: side))
        img.lockFocus()
        NSColor.systemOrange.setFill(); NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSColor.black.setFill(); NSRect(x: side / 4, y: side / 4, width: side / 2, height: side / 2).fill()
        img.unlockFocus()
        let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
        var props: [NSBitmapImageRep.PropertyKey: Any] = [.compressionFactor: 0.9]
        if progressive { props[.progressive] = true }
        return rep.representation(using: .jpeg, properties: props)!
    }

    /// Вставляє блок PICTURE у FLAC (як це роблять Mp3tag, foobar тощо).
    static func addPicture(to url: URL, jpeg: Data) throws {
        var d = try Data(contentsOf: url)
        guard d.prefix(4) == Data("fLaC".utf8) else { throw XCTSkip("не FLAC") }
        // Шукаємо останній блок метаданих і знімаємо з нього прапорець «останній».
        var pos = 4
        var last = false
        while !last {
            let header = d[pos]
            last = header & 0x80 != 0
            let len = Int(d[pos + 1]) << 16 | Int(d[pos + 2]) << 8 | Int(d[pos + 3])
            if last { d[pos] = header & 0x7F }
            pos += 4 + len
        }
        var pic = Data()
        func u32(_ v: Int) { pic.append(contentsOf: [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }
        let mime = Data("image/jpeg".utf8)
        u32(3); u32(mime.count); pic.append(mime); u32(0)
        u32(600); u32(600); u32(24); u32(0)
        u32(jpeg.count); pic.append(jpeg)
        let n = pic.count
        var block = Data([UInt8(0x86), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
        block.append(pic)
        d.insert(contentsOf: block, at: pos)
        try d.write(to: url)
    }

    func artwork(of url: URL) async throws -> Data? {
        let asset = AVURLAsset(url: url)
        for fmt in try await asset.load(.availableMetadataFormats) {
            for item in try await asset.loadMetadata(for: fmt) where item.commonKey == .commonKeyArtwork {
                if let d = try await item.load(.dataValue) { return d }
            }
        }
        return nil
    }

    func testFlacCoverReachesALAC() async throws {
        let d = try tmpDir()
        let src = d.appendingPathComponent("with-cover.flac")
        do { _ = try makeIntFlac(src, seconds: 2) } catch { throw XCTSkip("FLAC не створюється: \(error)") }
        let jpg = Self.jpeg(800, progressive: true)
        try Self.addPicture(to: src, jpeg: jpg)
        XCTAssertNoThrow(try AVAudioFile(forReading: src), "FLAC з обкладинкою має читатися")

        let read = await TagReader.read(src)
        XCTAssertNotNil(read.cover, "обкладинку з FLAC не прочитано")
        XCTAssertEqual(read.cover?.count, jpg.count)

        // Як у програмі: нормалізуємо, конвертуємо, пишемо теги.
        let cover = ImageUtil.normalizedCover(read.cover!, maxSide: 600)
        XCTAssertNotNil(cover)
        XCTAssertNotNil(ImageUtil.pixelSize(cover!))
        let out = d.appendingPathComponent("out.m4a")
        try AudioConverter.convertToALAC(input: src, output: out)
        var t = TrackTags(); t.title = "Обкладинка"; t.artist = "Тест"; t.album = "Альбом"
        try MP4Tagger.write(tags: t, cover: cover, kind: .music, to: out)
        let art = try await artwork(of: out)
        XCTAssertNotNil(art, "macOS не бачить обкладинку в готовому файлі")
        XCTAssertNotNil(art.flatMap { NSImage(data: $0) }, "обкладинка в файлі не відкривається як картинка")
        XCTAssertEqual(art, cover, "у файлі не та обкладинка")
        // Повторний запис тегів не дублює і не губить обкладинку.
        try MP4Tagger.write(tags: t, cover: cover, kind: .music, to: out)
        let art2 = try await artwork(of: out)
        XCTAssertEqual(art2, cover)
    }
}
