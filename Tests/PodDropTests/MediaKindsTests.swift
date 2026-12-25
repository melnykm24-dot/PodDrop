import XCTest
import AVFoundation
@testable import PodDrop

/// Аудіокниги з главами, перетворення форматів, дати подкастів.
final class MediaKindsTests: XCTestCase {
    func tmp() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func makeWAV(_ url: URL, seconds: Double = 1) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        let f = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let n = AVAudioFrameCount(44_100 * seconds)
        let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n)!
        buf.frameLength = n
        for c in 0..<2 { for i in 0..<Int(n) { buf.floatChannelData![c][i] = Float(sin(Double(i) * 0.03)) * 0.3 } }
        try f.write(from: buf)
    }

    func testAudiobookStitchWithChapters() async throws {
        let d = try tmp()
        var parts: [(url: URL, title: String)] = []
        for n in 1...3 {
            let u = d.appendingPathComponent("part\(n).wav")
            try makeWAV(u, seconds: 1)
            parts.append((u, "Глава \(n)"))
        }
        let out = d.appendingPathComponent("Книга.m4b")
        let r = try await AudioExport.stitch(parts, output: out)
        XCTAssertEqual(r.chapters.count, 3)
        XCTAssertEqual(r.duration, 3, accuracy: 0.2)
        var t = TrackTags(); t.title = "Книга"; t.album = "Книга"; t.artist = "Автор"; t.narrator = "Читець"
        try MP4Tagger.write(tags: t, cover: nil, kind: .audiobook, to: out)
        try MP4Chapters.add(r.chapters, duration: r.duration, to: out)

        let asset = AVURLAsset(url: out)
        let dur = try await asset.load(.duration).seconds
        XCTAssertEqual(dur, 3, accuracy: 0.2, "звук цілий після додавання глав")
        let groups = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["uk", "en", "und"])
        XCTAssertEqual(groups.count, 3, "три глави видно")
        let first = try await groups.first?.items.first?.load(.stringValue)
        XCTAssertEqual(first, "Глава 1")
        XCTAssertEqual(groups[1].timeRange.start.seconds, 1, accuracy: 0.1)
        let back = await TagReader.read(out)
        XCTAssertEqual(back.tags.title, "Книга")
    }

    func testUnsupportedFormatBecomesAAC() async throws {
        let d = try tmp()
        let src = d.appendingPathComponent("voice.caf")
        // CAF з AAC — формат, який iPod сам не відкриє.
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1]
        let f = try AVAudioFile(forWriting: src, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 44_100)!
        buf.frameLength = 44_100
        for i in 0..<44_100 { buf.floatChannelData![0][i] = Float(sin(Double(i) * 0.05)) * 0.3 }
        try f.write(from: buf)
        let out = d.appendingPathComponent("voice.m4a")
        try await AudioExport.toM4A(input: src, output: out)
        let back = try AVAudioFile(forReading: out)
        XCTAssertEqual(back.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(Double(back.length) / back.fileFormat.sampleRate, 1, accuracy: 0.1)
    }

    func testReleaseDateRoundTrip() {
        let e = PodSync.releaseEpoch("2026-12-25")
        XCTAssertNotNil(e)
        XCTAssertEqual(PodSync.releaseString(e!), "2026-12-25")
        var t = TrackTags()
        TagField.releaseDate.set(&t, "2026-03-28")
        XCTAssertEqual(t.year, "2026")
        let fields = PodSync.tagFields(t, kind: .podcast)
        XCTAssertTrue(fields.contains { $0.0 == "released" })
        XCTAssertTrue(fields.contains { $0.0 == "media" && $0.1 == "podcast" })
    }
}
