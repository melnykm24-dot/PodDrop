import XCTest
import AVFoundation
@testable import PodDrop

/// Тексти дописуються в готовий файл (як на iPod), решта тегів лишається.
final class LyricsWriterTests: XCTestCase {
    func tmp() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("lyr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func makeM4A(_ url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16]
        let f = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let fmt = f.processingFormat
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44_100)!
        buf.frameLength = 44_100
        for c in 0..<Int(fmt.channelCount) { for i in 0..<44_100 { buf.floatChannelData![c][i] = Float(sin(Double(i) * 0.05)) * 0.3 } }
        try f.write(from: buf)
    }

    func testM4ALyricsKeepOtherTags() async throws {
        let url = try tmp().appendingPathComponent("song.m4a")
        try makeM4A(url)
        var t = TrackTags(); t.title = "Song"; t.artist = "Kanye West"; t.album = "BULLY"; t.trackNumber = 3
        try MP4Tagger.write(tags: t, cover: LosslessAndCoverTests.jpeg(300), kind: .music, to: url)
        try MP4Tagger.setLyrics("Перший рядок\nДругий рядок", in: url)
        let back = await TagReader.read(url)
        XCTAssertEqual(back.tags.lyrics, "Перший рядок\nДругий рядок")
        XCTAssertEqual(back.tags.title, "Song")
        XCTAssertEqual(back.tags.artist, "Kanye West")
        XCTAssertEqual(back.tags.trackNumber, 3)
        XCTAssertNotNil(back.cover, "обкладинка має лишитися")
        // Звук не зіпсовано.
        let f = try AVAudioFile(forReading: url)
        XCTAssertEqual(f.length, 44_100)
        // Повторний запис замінює, а не дублює.
        try MP4Tagger.setLyrics("Новий текст", in: url)
        let again = await TagReader.read(url)
        XCTAssertEqual(again.tags.lyrics, "Новий текст")
    }

    func testMP3LyricsUSLT() async throws {
        let dir = try tmp()
        let url = dir.appendingPathComponent("song.mp3")
        // Найпростіший MP3: тег ID3v2.3 з назвою + кілька порожніх кадрів MPEG.
        var title = Data([3]) + Data("Song".utf8)       // кодування 3 = UTF-8
        var tit2 = Data("TIT2".utf8) + ID3Lyrics.be32Bytes(title.count) + Data([0, 0]) + title
        title = Data()
        var mp3 = Data("ID3".utf8) + Data([3, 0, 0]) + ID3Lyrics.syncsafeBytes(tit2.count) + tit2
        tit2 = Data()
        let frame = Data([0xFF, 0xFB, 0x90, 0x64]) + Data(count: 413)
        for _ in 0..<40 { mp3.append(frame) }
        let audio = mp3.suffix(from: 10 + 14)
        try mp3.write(to: url)
        try ID3Lyrics.set("Текст пісні", in: url)
        let out = try Data(contentsOf: url)
        XCTAssertEqual(out.prefix(3), Data("ID3".utf8))
        XCTAssertTrue(out.range(of: Data("TIT2".utf8)) != nil, "назва лишилася")
        XCTAssertTrue(out.range(of: Data("USLT".utf8)) != nil, "текст доданий")
        XCTAssertTrue(out.range(of: "Текст пісні".data(using: .utf16LittleEndian)!) != nil)
        XCTAssertEqual(out.suffix(audio.count), audio, "звук не змінився")
        // Повторно — лише один USLT.
        try ID3Lyrics.set("Інший", in: url)
        let out2 = try Data(contentsOf: url)
        var count = 0, from = out2.startIndex
        while let r = out2.range(of: Data("USLT".utf8), in: from..<out2.endIndex) { count += 1; from = r.upperBound }
        XCTAssertEqual(count, 1)
    }

    func testIPodPath() {
        let u = LyricsWriter.fileOnIPod(":iPod_Control:Music:F07:ABCD.m4a", mount: URL(fileURLWithPath: "/Volumes/IPOD"))
        XCTAssertEqual(u.path, "/Volumes/IPOD/iPod_Control/Music/F07/ABCD.m4a")
    }

    func testPlural() {
        XCTAssertEqual(Fmt.plural(1, "сезон", "сезони", "сезонів"), "сезон")
        XCTAssertEqual(Fmt.plural(3, "сезон", "сезони", "сезонів"), "сезони")
        XCTAssertEqual(Fmt.plural(11, "сезон", "сезони", "сезонів"), "сезонів")
        XCTAssertEqual(Fmt.plural(22, "серія", "серії", "серій"), "серії")
    }
}
