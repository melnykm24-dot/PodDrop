import XCTest
import AVFoundation
@testable import PodDrop

/// Архів: шлях, теги у FLAC і MP3, FLAC у повній роздільності.
final class ArchiveTests: XCTestCase {
    func tmp() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("arch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testRelativePath() {
        var t = TrackTags(); t.title = "Hells Bells"; t.artist = "AC/DC"; t.albumArtist = "AC/DC"; t.album = "Back in Black"
        t.year = "1980"; t.trackNumber = 1
        XCTAssertEqual(Archive.relative(t, kind: .music, ext: "m4a"), "AC-DC/1980 - Back in Black/01 Hells Bells.m4a".replacingOccurrences(of: "AC-DC", with: Paths.safeFileName("AC/DC")))
    }

    func testHiResWAVBecomesFLACWithTags() async throws {
        let d = try tmp()
        let wav = d.appendingPathComponent("rip.wav")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 96_000, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false]
        let f = try AVAudioFile(forWriting: wav, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 96_000)!
        buf.frameLength = 96_000
        for c in 0..<2 { for i in 0..<96_000 { buf.floatChannelData![c][i] = Float(sin(Double(i) * 0.01)) * 0.3 } }
        try f.write(from: buf)
        let flac = d.appendingPathComponent("rip.flac")
        try FLACTagger.encode(input: wav, output: flac)
        var t = TrackTags(); t.title = "Back in Black"; t.artist = "AC/DC"; t.album = "Back in Black"; t.lyrics = "Back in black"
        try FLACTagger.write(tags: t, cover: LosslessAndCoverTests.jpeg(300), to: flac)
        let back = try AVAudioFile(forReading: flac)
        XCTAssertEqual(back.fileFormat.sampleRate, 96_000, "роздільність лишається")
        XCTAssertEqual(back.length, 96_000)
        let tags = TagReader.readFLAC(flac).tags
        XCTAssertEqual(tags.title, "Back in Black")
        XCTAssertEqual(tags.lyrics, "Back in black")
    }

    func testMP3Tags() throws {
        let url = try tmp().appendingPathComponent("song.mp3")
        var mp3 = Data()
        let frame = Data([0xFF, 0xFB, 0x90, 0x64]) + Data(count: 413)
        for _ in 0..<20 { mp3.append(frame) }
        try mp3.write(to: url)
        var t = TrackTags(); t.title = "Пісня"; t.artist = "Виконавець"; t.trackNumber = 2; t.trackCount = 10
        try ID3Tags.write(tags: t, cover: LosslessAndCoverTests.jpeg(100), to: url)
        let out = try Data(contentsOf: url)
        XCTAssertEqual(out.prefix(3), Data("ID3".utf8))
        XCTAssertNotNil(out.range(of: "Пісня".data(using: .utf16LittleEndian)!))
        XCTAssertNotNil(out.range(of: Data("APIC".utf8)))
        XCTAssertEqual(out.suffix(mp3.count), mp3, "звук не змінився")
    }
}
