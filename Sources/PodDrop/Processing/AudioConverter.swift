import Foundation
import AVFoundation

enum ConversionError: LocalizedError {
    case cannotCreate(String)
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .cannotCreate(let s), .failed(let s): return s
        }
    }
}

/// Перетворює будь-який звук, який читає macOS, на ALAC 16 біт / 44,1 кГц (CD-якість).
/// 24-бітні та hi-res файли зменшуються до CD з дизерингом, бо iPod Classic вище все одно не грає.
enum AudioConverter {
    static func convertToALAC(input: URL, output: URL, progress: ((Double) -> Void)? = nil) throws {
        let inFile = try AVAudioFile(forReading: input)
        let srcFormat = inFile.processingFormat
        let channels = AVAudioChannelCount(min(max(Int(srcFormat.channelCount), 1), 2))

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleLossless,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitDepthHintKey: 16
        ]
        try? FileManager.default.removeItem(at: output)
        let outFile: AVAudioFile
        do {
            outFile = try AVAudioFile(forWriting: output, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        } catch {
            throw ConversionError.cannotCreate("Не вдалося створити ALAC-файл: \(error.localizedDescription)")
        }
        let dstFormat = outFile.processingFormat

        guard let converter = AVAudioConverter(from: srcFormat, to: dstFormat) else {
            throw ConversionError.cannotCreate("macOS не може перетворити цей звук.")
        }
        converter.dither = true
        converter.downmix = srcFormat.channelCount > 2
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue

        let inCapacity: AVAudioFrameCount = 32_768
        let ratio = dstFormat.sampleRate / srcFormat.sampleRate
        let outCapacity = AVAudioFrameCount(Double(inCapacity) * ratio) + 1024
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: inCapacity),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outCapacity) else {
            throw ConversionError.cannotCreate("Забракло пам'яті для конвертації.")
        }

        let total = max(Double(inFile.length), 1)
        var readError: Error?
        var reachedEnd = false

        while true {
            outBuffer.frameLength = 0
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                if reachedEnd {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                // AVAudioFile кидає помилку (Foundation._GenericObjCError 0), якщо читати після кінця файлу,
                // тому кінець перевіряємо самі і не просимо більше, ніж лишилось.
                let remaining = inFile.length - inFile.framePosition
                if remaining <= 0 {
                    reachedEnd = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    inBuffer.frameLength = 0
                    try inFile.read(into: inBuffer, frameCount: AVAudioFrameCount(min(Int64(inCapacity), remaining)))
                } catch {
                    // У FLAC довжина буває оцінена неточно: помилка в останній секунді — це просто кінець файлу.
                    let nearEnd = inFile.length - inFile.framePosition <= Int64(srcFormat.sampleRate)
                    if !nearEnd { readError = error }
                    outStatus.pointee = .endOfStream
                    reachedEnd = true
                    return nil
                }
                if inBuffer.frameLength == 0 {
                    reachedEnd = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                outStatus.pointee = .haveData
                return inBuffer
            }
            if let convError { throw ConversionError.failed("Помилка конвертації: \(convError.localizedDescription)") }
            if let readError { throw ConversionError.failed("Помилка читання: \(readError.localizedDescription)") }
            if outBuffer.frameLength > 0 {
                try outFile.write(from: outBuffer)
            }
            progress?(min(Double(inFile.framePosition) / total, 1))
            if status == .endOfStream || status == .error { break }
            if status == .inputRanDry && reachedEnd { break }
        }
    }

    /// Копія як є (для стиснутих файлів, які Paul усе одно вирішив залишити, і для ALAC, що вже в CD-якості).
    static func copy(input: URL, output: URL) throws {
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.copyItem(at: input, to: output)
    }
}
