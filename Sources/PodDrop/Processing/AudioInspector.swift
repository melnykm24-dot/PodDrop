import Foundation
import AVFoundation

/// Що за файл нам кинули і чи годиться він для «CD-якості».
struct AudioInfo {
    var url: URL
    var kind: MediaKind
    var isLossless: Bool
    var sampleRate: Double
    var bitDepth: Int
    var channels: Int
    var duration: Double
    var estimatedBitrateKbps: Int
    var codecName: String
    var isSupported: Bool
    var problem: String?

    /// Попередження про якість, якщо файл стиснутий з втратами.
    var qualityWarning: String? {
        guard kind == .music || kind == .audiobook || kind == .podcast else { return nil }
        if isLossless { return nil }
        if estimatedBitrateKbps > 0 && estimatedBitrateKbps < 192 {
            return "Стиснутий файл \(codecName), лише \(estimatedBitrateKbps) кбіт/с. Звучатиме гірше за CD."
        }
        return "Файл \(codecName) уже стиснутий з втратами (\(estimatedBitrateKbps) кбіт/с). Справжньої CD-якості з нього не буде."
    }
}

enum AudioInspector {
    static let audioExtensions: Set<String> = ["flac", "wav", "wave", "aif", "aiff", "aifc", "caf", "m4a", "alac", "mp3", "aac", "m4b", "ogg", "opus", "wma", "ape", "wv", "dsf", "dff"]
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "mkv", "avi", "wmv", "webm", "mpg", "mpeg", "3gp"]
    static let losslessExtensions: Set<String> = ["flac", "wav", "wave", "aif", "aiff", "aifc", "alac", "ape", "wv", "dsf", "dff"]

    static func isMedia(_ url: URL) -> Bool {
        let e = url.pathExtension.lowercased()
        return audioExtensions.contains(e) || videoExtensions.contains(e)
    }

    static func inspect(_ url: URL) async -> AudioInfo {
        let ext = url.pathExtension.lowercased()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0

        if videoExtensions.contains(ext) {
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            let supported = !tracks.isEmpty
            return AudioInfo(url: url, kind: .video, isLossless: false, sampleRate: 0, bitDepth: 0, channels: 0,
                             duration: duration, estimatedBitrateKbps: duration > 0 ? Int(Double(size) * 8 / duration / 1000) : 0,
                             codecName: ext.uppercased(), isSupported: supported,
                             problem: supported ? nil : "macOS не вміє відкрити цей відеоформат (\(ext.uppercased())). Перегорни його в MP4 і кинь ще раз.")
        }

        if ["ape", "wv", "dsf", "dff", "wma"].contains(ext) {
            return AudioInfo(url: url, kind: .music, isLossless: losslessExtensions.contains(ext), sampleRate: 0, bitDepth: 0, channels: 0,
                             duration: 0, estimatedBitrateKbps: 0, codecName: ext.uppercased(), isSupported: false,
                             problem: "Формат \(ext.uppercased()) macOS не читає. Перегорни його у FLAC і кинь ще раз.")
        }

        do {
            let file = try AVAudioFile(forReading: url)
            let fmt = file.fileFormat
            let sd = fmt.streamDescription.pointee
            let duration = Double(file.length) / fmt.sampleRate
            let formatID = sd.mFormatID
            let lossless: Bool
            let codec: String
            switch formatID {
            case kAudioFormatLinearPCM: lossless = true; codec = ext == "wav" || ext == "wave" ? "WAV" : "AIFF/PCM"
            case kAudioFormatAppleLossless: lossless = true; codec = "ALAC"
            case kAudioFormatFLAC: lossless = true; codec = "FLAC"
            case kAudioFormatMPEGLayer3: lossless = false; codec = "MP3"
            case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: lossless = false; codec = "AAC"
            case kAudioFormatOpus: lossless = false; codec = "Opus"
            default: lossless = losslessExtensions.contains(ext); codec = ext.uppercased()
            }
            var depth = Int(sd.mBitsPerChannel)
            if depth == 0 {
                // У стиснутих lossless-форматах глибина лежить у прапорцях.
                switch sd.mFormatFlags {
                case 1: depth = 16   // kAppleLosslessFormatFlag_16BitSourceData
                case 2: depth = 20
                case 3: depth = 24
                case 4: depth = 32
                default: depth = lossless ? 16 : 0
                }
            }
            let kbps = duration > 0 ? Int(Double(size) * 8 / duration / 1000) : 0
            let kind: MediaKind = ext == "m4b" ? .audiobook : .music
            return AudioInfo(url: url, kind: kind, isLossless: lossless, sampleRate: fmt.sampleRate, bitDepth: depth,
                             channels: Int(fmt.channelCount), duration: duration, estimatedBitrateKbps: kbps,
                             codecName: codec, isSupported: true, problem: nil)
        } catch {
            return AudioInfo(url: url, kind: .music, isLossless: false, sampleRate: 0, bitDepth: 0, channels: 0, duration: 0,
                             estimatedBitrateKbps: 0, codecName: ext.uppercased(), isSupported: false,
                             problem: "Не вдалося відкрити файл: \(error.localizedDescription)")
        }
    }
}
