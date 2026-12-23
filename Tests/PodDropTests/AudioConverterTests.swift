import XCTest
import AVFoundation
@testable import PodDrop

/// Перевіряє конвертацію в ALAC 16/44,1 на згенерованих файлах (WAV 24/96, FLAC, звичайний CD-WAV).
final class AudioConverterTests: XCTestCase {
    func makeTone(_ url: URL, sampleRate: Double, bits: Int, seconds: Double, flac: Bool = false) throws {
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2]
        if flac {
            settings[AVFormatIDKey] = kAudioFormatFLAC
            settings[AVEncoderBitDepthHintKey] = bits
        } else {
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = bits
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = false
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(sampleRate * seconds)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
        buf.frameLength = frames
        for ch in 0..<2 {
            let p = buf.floatChannelData![ch]
            for i in 0..<Int(frames) { p[i] = Float(sin(Double(i) * 2 * .pi * 440 / sampleRate) * 0.3) }
        }
        try file.write(from: buf)
    }

    func convert(sampleRate: Double, bits: Int, seconds: Double, flac: Bool = false) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = dir.appendingPathComponent(flac ? "in.flac" : "in.wav")
        do { try makeTone(src, sampleRate: sampleRate, bits: bits, seconds: seconds, flac: flac) }
        catch { throw XCTSkip("Не вдалося створити тестовий файл: \(error)") }
        let out = dir.appendingPathComponent("out.m4a")
        try AudioConverter.convertToALAC(input: src, output: out)
        let res = try AVAudioFile(forReading: out)
        XCTAssertEqual(res.fileFormat.sampleRate, 44_100)
        let dur = Double(res.length) / res.fileFormat.sampleRate
        XCTAssertEqual(dur, seconds, accuracy: 0.05, "тривалість після конвертації")
        // Теги пишуться в той самий файл.
        var t = TrackTags(); t.title = "Test"; t.artist = "Artist"; t.album = "Album"; t.trackNumber = 1
        try MP4Tagger.write(tags: t, cover: nil, kind: .music, to: out)
        XCTAssertNoThrow(try AVAudioFile(forReading: out))
    }

    func testHiResWavToCD() throws { try convert(sampleRate: 96_000, bits: 24, seconds: 3.3) }
    func testCDWav() throws { try convert(sampleRate: 44_100, bits: 16, seconds: 2.7) }
    func testFlac() throws { try convert(sampleRate: 44_100, bits: 16, seconds: 4.1, flac: true) }
    func testHiResFlac() throws { try convert(sampleRate: 48_000, bits: 24, seconds: 3.05, flac: true) }
}
