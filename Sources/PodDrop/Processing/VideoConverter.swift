import Foundation
import AVFoundation
import CoreGraphics

/// Перетворює відео у формат, який грає iPod Classic:
/// H.264 Baseline, до 640×480, до 30 кадрів/с, ~1,5 Мбіт/с, звук AAC 128 кбіт/с, контейнер .m4v.
enum VideoConverter {
    static func convert(input: URL, output: URL, progress: ((Double) -> Void)? = nil) async throws {
        let asset = AVURLAsset(url: input)
        let duration = try await asset.load(.duration)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ConversionError.cannotCreate("У файлі немає відео.")
        }
        let aTracks = try await asset.loadTracks(withMediaType: .audio)
        let natural = try await vTrack.load(.naturalSize)
        let transform = try await vTrack.load(.preferredTransform)
        let fps = try await vTrack.load(.nominalFrameRate)

        let oriented = CGRect(origin: .zero, size: natural).applying(transform).size
        let w = abs(oriented.width), h = abs(oriented.height)
        let scale = min(640 / w, 480 / h, 1)
        func even(_ v: CGFloat) -> CGFloat { CGFloat(Int(v) / 2 * 2) }
        let render = CGSize(width: even(w * scale), height: even(h * scale))

        let comp = AVMutableVideoComposition()
        comp.renderSize = render
        comp.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(max(fps.rounded(), 1), 30)))
        let instr = AVMutableVideoCompositionInstruction()
        instr.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: vTrack)
        // Повертаємо кадр як треба, зсуваємо в нуль і масштабуємо.
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        let fix = transform.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        layer.setTransform(fix.concatenating(CGAffineTransform(scaleX: scale, y: scale)), at: .zero)
        instr.layerInstructions = [layer]
        comp.instructions = [instr]

        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderVideoCompositionOutput(videoTracks: [vTrack], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        vOut.videoComposition = comp
        reader.add(vOut)

        var aOut: AVAssetReaderAudioMixOutput?
        if !aTracks.isEmpty {
            let o = AVAssetReaderAudioMixOutput(audioTracks: aTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ])
            reader.add(o)
            aOut = o
        }

        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .m4v)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: render.width,
            AVVideoHeightKey: render.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_500_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264Baseline30,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        vIn.expectsMediaDataInRealTime = false
        writer.add(vIn)
        var aIn: AVAssetWriterInput?
        if aOut != nil {
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000
            ])
            i.expectsMediaDataInRealTime = false
            writer.add(i)
            aIn = i
        }

        guard reader.startReading() else { throw ConversionError.failed(reader.error?.localizedDescription ?? "Не вдалося прочитати відео.") }
        guard writer.startWriting() else { throw ConversionError.failed(writer.error?.localizedDescription ?? "Не вдалося записати відео.") }
        writer.startSession(atSourceTime: .zero)

        let total = max(duration.seconds, 1)
        let group = DispatchGroup()

        func pump(_ input: AVAssetWriterInput, _ output: AVAssetReaderOutput, label: String, reportProgress: Bool) {
            group.enter()
            let q = DispatchQueue(label: "PodDrop.video.\(label)")
            input.requestMediaDataWhenReady(on: q) {
                while input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer() else {
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                    if reportProgress {
                        let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                        progress?(min(t / total, 1))
                    }
                    if !input.append(sample) {
                        reader.cancelReading()
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }
        }
        pump(vIn, vOut, label: "v", reportProgress: true)
        if let aIn, let aOut { pump(aIn, aOut, label: "a", reportProgress: false) }

        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global()) { c.resume() }
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw ConversionError.failed(reader.error?.localizedDescription ?? "Помилка читання відео.")
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw ConversionError.failed(writer.error?.localizedDescription ?? "Помилка запису відео.")
        }
    }
}
