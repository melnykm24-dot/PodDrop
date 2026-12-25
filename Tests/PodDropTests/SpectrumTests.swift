import XCTest
import AVFoundation
import Accelerate
@testable import PodDrop

/// Перевіряє, що конвертація FLAC → ALAC зберігає весь спектр (20 Гц – 20 кГц) і стерео.
/// Ð²Ð»Ð°ÑÐ½Ð¸Ðº чув «глухий» звук: цей тест ловить зрізані частоти, змішування в моно і зміну гучності.
final class SpectrumTests: XCTestCase {
    /// Стерео-шум: лівий і правий канали різні (рожево-білий шум), щоб помітити злиття в моно.
    func makeNoise(_ url: URL, sampleRate: Double, bits: Int, seconds: Double, flac: Bool) throws {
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
        var rng = SystemRandomNumberGenerator()
        for ch in 0..<2 {
            let p = buf.floatChannelData![ch]
            for i in 0..<Int(frames) { p[i] = Float.random(in: -0.25...0.25, using: &rng) }
        }
        try file.write(from: buf)
    }

    struct Analysis {
        var bands: [Double]      // енергія в дБ по смугах
        var sideToMid: Double    // дБ: різниця L-R відносно L+R (у моно — дуже мало)
        var rms: Double
    }

    static let edges: [Double] = [50, 200, 1_000, 4_000, 8_000, 12_000, 16_000, 18_000, 20_000]

    func analyze(_ url: URL, maxSeconds: Double = 6) throws -> Analysis {
        let f = try AVAudioFile(forReading: url)
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: f.processingFormat.sampleRate, channels: 2, interleaved: false)!
        let n = AVAudioFrameCount(min(Double(f.length), f.processingFormat.sampleRate * maxSeconds))
        let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n)!
        try f.read(into: buf, frameCount: n)
        XCTAssertEqual(f.processingFormat.channelCount, 2, "має лишитися стерео")
        _ = fmt
        let sr = f.processingFormat.sampleRate
        let L = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
        let R = Array(UnsafeBufferPointer(start: buf.floatChannelData![min(1, Int(f.processingFormat.channelCount) - 1)], count: Int(buf.frameLength)))
        let mid = zip(L, R).map { ($0 + $1) / 2 }
        let side = zip(L, R).map { ($0 - $1) / 2 }
        func energy(_ x: [Float]) -> Double { Double(x.reduce(0) { $0 + $1 * $1 }) / Double(max(x.count, 1)) }
        let sideToMid = 10 * log10(max(energy(side), 1e-20) / max(energy(mid), 1e-20))

        // Welch: середній спектр по вікнах 8192 з вікном Ганна.
        let N = 8192
        let log2n = vDSP_Length(13)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { throw XCTSkip("FFT недоступний") }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: N)
        vDSP_hann_window(&window, vDSP_Length(N), Int32(vDSP_HANN_NORM))
        var power = [Double](repeating: 0, count: N / 2)
        var windows = 0
        var start = 0
        while start + N <= mid.count {
            var seg = Array(mid[start..<(start + N)])
            vDSP_vmul(seg, 1, window, 1, &seg, 1, vDSP_Length(N))
            var re = [Float](repeating: 0, count: N / 2), im = [Float](repeating: 0, count: N / 2)
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    seg.withUnsafeBufferPointer { sp in
                        sp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: N / 2) { cp in
                            vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(N / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    for k in 1..<(N / 2) { power[k] += Double(rp[k] * rp[k] + ip[k] * ip[k]) }
                }
            }
            windows += 1
            start += N / 2
        }
        let binHz = sr / Double(N)
        var bands: [Double] = []
        for b in 0..<(Self.edges.count - 1) {
            let lo = Int(Self.edges[b] / binHz), hi = min(Int(Self.edges[b + 1] / binHz), N / 2 - 1)
            var s = 0.0
            for k in max(lo, 1)...max(hi, max(lo, 1)) { s += power[k] }
            bands.append(10 * log10(max(s / Double(max(hi - lo, 1)) / Double(max(windows, 1)), 1e-30)))
        }
        return Analysis(bands: bands, sideToMid: sideToMid, rms: sqrt(energy(mid)))
    }

    func check(sampleRate: Double, bits: Int, flac: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = dir.appendingPathComponent(flac ? "noise.flac" : "noise.wav")
        do { try makeNoise(src, sampleRate: sampleRate, bits: bits, seconds: 6, flac: flac) }
        catch { throw XCTSkip("Не вдалося створити тестовий файл: \(error)") }
        let info = await AudioInspector.inspect(src)
        XCTAssertTrue(info.isLossless, "FLAC/WAV має визначатися як файл без втрат")
        let out = dir.appendingPathComponent("out.m4a")
        try AudioConverter.convertToALAC(input: src, output: out)
        let outInfo = await AudioInspector.inspect(out)
        XCTAssertEqual(outInfo.codecName, "ALAC")
        XCTAssertEqual(outInfo.sampleRate, 44_100)
        XCTAssertEqual(outInfo.bitDepth, 16)

        let a = try analyze(src), b = try analyze(out)
        print("Спектр \(Int(sampleRate)) Гц / \(bits) біт: до \(a.bands.map { Int($0) }), після \(b.bands.map { Int($0) }), стерео до \(Int(a.sideToMid)) дБ, після \(Int(b.sideToMid)) дБ")
        // Білий шум займає всю смугу до sr/2; після переходу на 44,1 кГц частина вище 22 кГц зникає,
        // тож рівень на смугу чесно падає на 10·log10(44100/sr). Решта має збігатися.
        let expectedShift = 10 * log10(44_100 / sampleRate)
        for i in 0..<a.bands.count {
            let lo = Self.edges[i], hi = Self.edges[i + 1]
            // Найвища смуга 18–20 кГц може трохи просісти від фільтра 44,1 кГц, але не більше ніж на 3 дБ.
            let tol = hi > 19_000 ? 1.5 : 0.75
            XCTAssertEqual(b.bands[i], a.bands[i] + expectedShift, accuracy: tol, "смуга \(Int(lo))–\(Int(hi)) Гц змінилась")
        }
        XCTAssertEqual(b.sideToMid, a.sideToMid, accuracy: 1.0, "стерео-картина змінилась (злиття в моно?)")
        XCTAssertEqual(20 * log10(b.rms / a.rms), expectedShift, accuracy: 0.5, "гучність змінилась")
    }

    func testCDFlac() async throws { try await checkAsync(44_100, 16, true) }
    func testHiResFlac96() async throws { try await checkAsync(96_000, 24, true) }
    func testFlac48() async throws { try await checkAsync(48_000, 24, true) }
    func testHiResWav() async throws { try await checkAsync(88_200, 24, false) }

    func checkAsync(_ sr: Double, _ bits: Int, _ flac: Bool) async throws { try await check(sampleRate: sr, bits: bits, flac: flac) }
}
