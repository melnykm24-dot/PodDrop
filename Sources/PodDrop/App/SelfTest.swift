import Foundation
import AVFoundation
import AppKit
import CoreVideo

/// Самоперевірка зібраної програми: `PodDrop.app/Contents/MacOS/PodDrop --selftest [папка]`.
/// Проганяє весь шлях на несправжньому iPod: конвертація, теги, обкладинки, автоперевірка, синхронізація
/// (додати, змінити, видалити, плейлисти, фільм, серіал, подкаст, книга), копія бази і відновлення.
/// Так GitHub перевіряє кожну збірку ще до того, як вона потрапить до Ð²Ð»Ð°ÑÐ½Ð¸Ðº.
@MainActor
enum SelfTest {
    static var failures: [String] = []
    static var isRunning = false

    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest") else { return }
        let dir = args.count > i + 1 ? URL(fileURLWithPath: args[i + 1]) : FileManager.default.temporaryDirectory.appendingPathComponent("poddrop-selftest")
        Task { @MainActor in
            let ok = await run(in: dir)
            print(ok ? "САМОПЕРЕВІРКА: УСЕ ГАРАЗД" : "САМОПЕРЕВІРКА: ПОМИЛКИ (\(failures.count))")
            fflush(stdout)
            exit(ok ? 0 : 1)
        }
        dispatchMain()
    }

    static func check(_ ok: Bool, _ what: String) {
        print((ok ? "✓ " : "✗ ") + what)
        fflush(stdout)
        if !ok { failures.append(what) }
    }

    // MARK: - Тестові файли

    static func makeFlac(_ url: URL, sampleRate: Double, bits: Int, seconds: Double) throws -> [Int16] {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: bits]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = AVAudioFrameCount(sampleRate * seconds)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
        buf.frameLength = frames
        let p = buf.int16ChannelData![0]
        var samples: [Int16] = []
        for i in 0..<(Int(frames) * 2) {
            // Тон + шум: є і низи, і верхи до 20 кГц.
            let t = Double(i / 2) / sampleRate
            let v = sin(2 * .pi * 440 * t) * 6000 + Double.random(in: -4000...4000)
            p[i] = Int16(max(-32000, min(32000, v)))
            samples.append(p[i])
        }
        try file.write(from: buf)
        return samples
    }

    static func makeAAC(_ url: URL, seconds: Double) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(44_100 * seconds)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
        buf.frameLength = frames
        for ch in 0..<2 { for i in 0..<Int(frames) { buf.floatChannelData![ch][i] = Float(sin(Double(i) * 2 * .pi * 330 / 44_100) * 0.3) } }
        try file.write(from: buf)
    }

    static func jpeg(_ side: Int, color: NSColor) -> Data {
        let img = NSImage(size: NSSize(width: side, height: side))
        img.lockFocus()
        color.setFill(); NSRect(x: 0, y: 0, width: side, height: side).fill()
        img.unlockFocus()
        let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!
    }

    /// Коротке відео 1280×720 (H.264), як звичайний фільм з інтернету.
    static func makeVideo(_ url: URL, seconds: Int = 2) async throws {
        try? FileManager.default.removeItem(at: url)
        let w = 1280, h = 720, fps = 25
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ConversionError.failed("відео") }
        writer.startSession(atSourceTime: .zero)
        for f in 0..<(seconds * fps) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32ARGB, nil, &pb)
            guard let pb else { continue }
            CVPixelBufferLockBaseAddress(pb, [])
            let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            let bpr = CVPixelBufferGetBytesPerRow(pb)
            for y in 0..<h { for x in 0..<w { let o = y * bpr + x * 4; base[o] = 255; base[o + 1] = UInt8((x + f * 8) % 256); base[o + 2] = UInt8(y % 256); base[o + 3] = 128 } }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? ConversionError.failed("відео") }
    }

    static func readInt16(_ url: URL) throws -> [Int16] {
        let f = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
        try f.read(into: buf)
        return Array(UnsafeBufferPointer(start: buf.int16ChannelData![0], count: Int(buf.frameLength) * Int(f.processingFormat.channelCount)))
    }

    static func artwork(of url: URL) async -> Data? {
        let asset = AVURLAsset(url: url)
        guard let formats = try? await asset.load(.availableMetadataFormats) else { return nil }
        for fmt in formats {
            for item in (try? await asset.loadMetadata(for: fmt)) ?? [] where item.commonKey == .commonKeyArtwork {
                if let d = try? await item.load(.dataValue) { return d }
            }
        }
        return nil
    }

    // MARK: - Перевірка

    static func run(in root: URL) async -> Bool {
        failures = []
        isRunning = true
        defer { isRunning = false }
        let fm = FileManager.default
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let src = root.appendingPathComponent("src", isDirectory: true)
        let ipod = root.appendingPathComponent("FAKE IPOD", isDirectory: true)
        try? fm.createDirectory(at: src, withIntermediateDirectories: true)
        print("PodDrop \(AppState.versionString), самоперевірка в \(root.path)")

        // 1. Помічник для запису на iPod.
        check(PodSync.isAvailable, "помічник podsync є в програмі (\(PodSync.helperURL?.path ?? "—"))")
        guard PodSync.isAvailable else { return false }
        do { try await PodSync.initFakeIPod(at: ipod) } catch { check(false, "створити несправжній iPod: \(error.localizedDescription)"); return false }
        check(true, "несправжній iPod Classic 160 ГБ створено")

        // 2. Звук: CD-FLAC біт у біт, hi-res FLAC → 16/44,1.
        let cd = src.appendingPathComponent("01 Kanye West & Rick Ross - Тестова пісня (Official Video).flac")
        let hires = src.appendingPathComponent("hires.flac")
        let aac = src.appendingPathComponent("lossy.m4a")
        let cdALAC = root.appendingPathComponent("cd.m4a"), hiALAC = root.appendingPathComponent("hires.m4a")
        do {
            _ = try makeFlac(cd, sampleRate: 44_100, bits: 16, seconds: 3)
            _ = try makeFlac(hires, sampleRate: 96_000, bits: 24, seconds: 3)
            try makeAAC(aac, seconds: 3)
            try AudioConverter.convertToALAC(input: cd, output: cdALAC)
            try AudioConverter.convertToALAC(input: hires, output: hiALAC)
            let a = try readInt16(cd), b = try readInt16(cdALAC)
            check(a.count == b.count && a == b, "CD-FLAC → ALAC біт у біт (\(a.count) семплів)")
            let hi = await AudioInspector.inspect(hiALAC)
            check(hi.codecName == "ALAC" && hi.sampleRate == 44_100 && hi.bitDepth == 16, "hi-res FLAC → ALAC 16 біт / 44,1 кГц")
            check(abs(hi.duration - 3) < 0.05, "тривалість після зміни частоти збереглась (\(String(format: "%.3f", hi.duration)) с)")
        } catch { check(false, "конвертація звуку: \(error.localizedDescription)") }

        // 3. Чистка й автоперевірка тегів.
        var t = TagCleaner.clean({ var x = TrackTags(); x.title = "Kanye West & Rick Ross - Тестова пісня (Official Video)"; return x }(), kind: .music)
        t.album = "Тестовий альбом"
        t.albumArtist = "Kanye West"
        t = TagPolisher.polish(t, kind: .music, known: ["kanyewest"])
        check(t.artist == "Kanye West" && t.title == "Тестова пісня (feat. Rick Ross)", "фіт перенесено з виконавця в назву: «\(t.artist)» — «\(t.title)»")
        let simon = TagPolisher.polish({ var x = TrackTags(); x.title = "The Boxer"; x.artist = "Simon & Garfunkel"; return x }(), kind: .music)
        check(simon.artist == "Simon & Garfunkel", "назву дуету не розірвано (Simon & Garfunkel)")
        check(TagPolisher.normalizeChars("Jay\u{2010}Z  \u{201C}Hi\u{201D}\u{2019}s\u{2026}") == "Jay-Z \"Hi\"'s...", "знаки вирівняно (дефіси, лапки, апострофи, три крапки)")
        let lib = TagPolisher.polishLibrary([
            ("1", { var x = TrackTags(); x.title = "A"; x.artist = "Kanye West"; x.albumArtist = "Kanye West"; x.album = "X"; return x }(), .music),
            ("2", { var x = TrackTags(); x.title = "B"; x.artist = "KANYE WEST"; x.albumArtist = "Kanye West"; x.album = "X"; return x }(), .music),
            ("3", { var x = TrackTags(); x.title = "C"; x.artist = "Kanye West feat. Jay-Z"; x.albumArtist = "Kanye West"; x.album = "X"; return x }(), .music)
        ])
        check(lib["2"]?.artist == "Kanye West" && lib["3"]?.artist == "Kanye West" && lib["3"]?.title == "C (feat. Jay-Z)",
              "однакове написання виконавця по бібліотеці (один Kanye West замість трьох)")
        let ep = TagCleaner.parseEpisode("The.Office.S02E05.Halloween.720p.WEB-DL")
        check(ep?.show == "The Office" && ep?.season == 2 && ep?.episode == 5 && ep?.title == "Halloween", "серію розпізнано з назви файлу (S02E05)")

        // 4. Теги й обкладинка у файлі.
        let cover = jpeg(600, color: .systemRed)
        do {
            try MP4Tagger.write(tags: t, cover: cover, kind: .music, to: cdALAC)
            let art = await artwork(of: cdALAC)
            check(art != nil && NSImage(data: art!) != nil, "обкладинка вшита у файл і читається macOS")
            check((try? readInt16(cdALAC)) == (try? readInt16(cd)), "запис тегів не змінив звук")
        } catch { check(false, "запис тегів: \(error.localizedDescription)") }

        // 5. Відео.
        let movieSrc = src.appendingPathComponent("movie.mp4"), movie = root.appendingPathComponent("movie.m4v")
        do {
            try await makeVideo(movieSrc)
            try await VideoConverter.convert(input: movieSrc, output: movie)
            let asset = AVURLAsset(url: movie)
            let track = try await asset.loadTracks(withMediaType: .video).first
            let size = try await track?.load(.naturalSize) ?? .zero
            check(size.width <= 640 && size.height <= 480 && size.width > 0, "відео перетворено для iPod Classic (\(Int(size.width))×\(Int(size.height)))")
            var mt = TrackTags(); mt.title = "Тестовий фільм"
            try MP4Tagger.write(tags: mt, cover: nil, kind: .video, to: movie)
        } catch { check(false, "відео: \(error.localizedDescription)") }

        // 6. Копія iPod і синхронізація через AppState — так само, як у програмі.
        let state = AppState.shared
        Pref.d.set(false, forKey: Pref.autoDeleteAfterVerify)
        Pref.d.set(false, forKey: Pref.autoSyncOnConnect)
        state.copy = IPodCopy()
        state.iPodMount = ipod
        await state.readIPod()
        check(state.deviceError == nil, "iPod прочитано\(state.deviceError.map { ": \($0)" } ?? "")")
        check(state.copy.device?.checksum == "hash58", "iPod Classic потребує підпису hash58 — помічник його знає")

        let songID = await state.addToCopy(file: cdALAC, tags: t, kind: .music, cover: cover, playlist: "Тестовий плейлист", note: nil)
        var hiTags = TrackTags(); hiTags.title = "Hi-Res"; hiTags.artist = "Океан Ельзи"; hiTags.album = "Тестовий альбом"; hiTags.albumArtist = "Kanye West"; hiTags.trackNumber = 2
        let hiID = await state.addToCopy(file: hiALAC, tags: hiTags, kind: .music, cover: cover, playlist: "Тестовий плейлист", note: nil)
        var mt = TrackTags(); mt.title = "Тестовий фільм"
        let movieID = await state.addToCopy(file: movie, tags: mt, kind: .video, cover: nil, playlist: nil, note: nil)
        var tv = TrackTags(); tv.title = "Halloween"; tv.tvShow = "The Office"; tv.season = 2; tv.episode = 5; tv.album = "The Office"
        let tvFile = root.appendingPathComponent("episode.m4v")
        try? fm.copyItem(at: movie, to: tvFile)
        _ = await state.addToCopy(file: tvFile, tags: tv, kind: .tvShow, cover: nil, playlist: nil, note: nil)
        var pod = TrackTags(); pod.title = "Подкаст 1"; pod.album = "Тестовий подкаст"
        let podFile = root.appendingPathComponent("podcast.m4a"); try? fm.copyItem(at: aac, to: podFile)
        _ = await state.addToCopy(file: podFile, tags: pod, kind: .podcast, cover: nil, playlist: nil, note: nil)
        var book = TrackTags(); book.title = "Розділ 1"; book.album = "Тестова книга"
        let bookFile = root.appendingPathComponent("book.m4b"); try? fm.copyItem(at: aac, to: bookFile)
        _ = await state.addToCopy(file: bookFile, tags: book, kind: .audiobook, cover: nil, playlist: nil, note: nil)
        check(state.copy.pending.count == 6, "у копії 6 нових об'єктів чекають синхронізації")

        await state.sync()
        check(!state.copy.hasPendingChanges, "синхронізація пройшла, змін не лишилось\(state.alert.map { " (\($0))" } ?? "")")
        state.alert = nil
        let info = try? await PodSync.info(mount: ipod)
        check(info?.tracks.count == 6, "на iPod 6 об'єктів (\(info?.tracks.count ?? -1))")
        if let info {
            let byTitle = Dictionary(info.tracks.map { ($0.title, $0) }, uniquingKeysWith: { a, _ in a })
            check(byTitle["Тестова пісня (feat. Rick Ross)"]?.artist == "Kanye West", "кирилиця й фіти дійшли до iPod")
            check(byTitle["Тестова пісня (feat. Rick Ross)"]?.filetype.contains("Lossless") == true, "пісня лежить на iPod як ALAC")
            check(byTitle["Тестова пісня (feat. Rick Ross)"]?.hasArtwork == 1 && byTitle["Hi-Res"]?.hasArtwork == 1, "обкладинки записано в базу обкладинок iPod")
            check(byTitle["Тестова пісня (feat. Rick Ross)"]?.artworkID == byTitle["Hi-Res"]?.artworkID, "одна обкладинка на альбом (без дублікатів)")
            check(byTitle["Тестовий фільм"]?.media == "movie", "фільм — у «Фільмах», не серед пісень")
            check(byTitle["Halloween"]?.media == "tvshow" && byTitle["Halloween"]?.season == 2 && byTitle["Halloween"]?.episode == 5, "серія — у «ТВ-шоу» з сезоном і серією")
            check(byTitle["Подкаст 1"]?.media == "podcast" && byTitle["Подкаст 1"]?.remember == 1, "подкаст — у «Подкастах», пам'ятає місце")
            check(byTitle["Розділ 1"]?.media == "audiobook" && byTitle["Розділ 1"]?.remember == 1, "аудіокнига — в «Аудіокнигах», пам'ятає місце")
            check(byTitle["Тестова пісня (feat. Rick Ross)"]?.gapless == 1, "позначка «без пауз» стоїть")
            check(info.playlists.contains { $0.name == "Тестовий плейлист" && $0.tracks.count == 2 }, "плейлист створено з двома піснями")
            // Файл на iPod — той самий ALAC, біт у біт.
            if let p = byTitle["Тестова пісня (feat. Rick Ross)"]?.path {
                let onIPod = ipod.appendingPathComponent(p.split(separator: ":").joined(separator: "/"))
                let same = (try? Data(contentsOf: onIPod)) == (try? Data(contentsOf: cdALAC))
                check(same, "файл на iPod байт у байт такий, як підготовлений (жодного перекодування)")
            }
        }
        let afterFirst = state.backups.first
        check(afterFirst != nil, "перед записом зроблено копію бази iPod")

        // 7. Обкладинки з iPod для показу.
        let coverPath = state.copy.items.first { $0.tags.title == "Hi-Res" }?.coverFile
        check(coverPath.map { fm.fileExists(atPath: $0) } ?? false, "обкладинка є в копії на Маку")
        if let map = try? await PodSync.exportCovers(mount: ipod, into: root.appendingPathComponent("covers"), size: 120),
           let first = map.values.first, let img = NSImage(contentsOfFile: first),
           let rep = img.representations.first as? NSBitmapImageRep ?? NSBitmapImageRep(data: img.tiffRepresentation!),
           let c = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2) {
            check(c.redComponent > 0.6 && c.greenComponent < 0.45, "обкладинка читається назад з iPod правильного кольору")
        } else { check(false, "обкладинка читається назад з iPod") }

        // 8. Правки: теги, видалення, плейлисти, збірка — і знову синхронізація.
        let newIDs = Dictionary(state.copy.items.map { ($0.tags.title, $0.id) }, uniquingKeysWith: { a, _ in a })
        if let s = newIDs["Hi-Res"] { state.editTags([s], label: "тест") { $0.title = "Hi\u{2010}Res \u{201C}2\u{201D}"; $0.artist = "KANYE WEST" } }
        if let m = newIDs["Тестовий фільм"] { state.deleteItems([m]) }
        if let p = state.copy.playlists.first { state.renamePlaylist(p.id, to: "Перейменований") }
        let comp = ["Тестова пісня (feat. Rick Ross)", "Hi-Res \"2\""].compactMap { title in state.copy.items.first { $0.tags.title == title }?.id }
        state.makeCompilation(comp, name: "Моя збірка")
        check(state.copy.items.first { $0.tags.title == "Hi-Res \"2\"" } != nil, "автоперевірка знаків при ручній правці")
        await state.sync()
        state.alert = nil
        let info2 = try? await PodSync.info(mount: ipod)
        check(info2?.tracks.count == 5, "фільм видалено з iPod (лишилось \(info2?.tracks.count ?? -1))")
        check(info2?.tracks.contains { $0.album == "Моя збірка" && $0.compilation == 1 } == true, "збірка на iPod з позначкою «Збірка»")
        check(info2?.playlists.contains { $0.name == "Перейменований" } == true, "плейлист перейменовано")
        let movieFileGone = !(info?.tracks.first { $0.title == "Тестовий фільм" }.map { fm.fileExists(atPath: ipod.appendingPathComponent($0.path.split(separator: ":").joined(separator: "/")).path) } ?? true)
        check(movieFileGone, "файл видаленого фільму прибрано з iPod (місце звільнилось)")
        check(state.undoStack.count > 0, "кожну правку можна скасувати")
        _ = movieID; _ = songID; _ = hiID

        // 9. Дублікати не копіюються вдруге.
        _ = await state.addToCopy(file: cdALAC, tags: state.copy.items.first { $0.tags.title.hasPrefix("Тестова пісня") }!.tags, kind: .music, cover: nil, playlist: nil, note: nil)
        await state.sync()
        state.alert = nil
        let info3 = try? await PodSync.info(mount: ipod)
        check(info3?.tracks.count == 5, "дублікат не скопійовано вдруге")

        // 10. Копія бази повертає попередній стан.
        if let b = afterFirst {
            do {
                try await PodSync.restore(mount: ipod, backup: b)
                let back = try await PodSync.info(mount: ipod)
                check(back.tracks.isEmpty, "базу повернуто з копії (стан до першої синхронізації)")
            } catch { check(false, "відновлення з копії: \(error.localizedDescription)") }
        }
        // Після відновлення файли лишились без запису — їх знаходить «Прибрати зайві файли».
        if let o = try? await PodSync.orphans(mount: ipod, remove: true) {
            check(!o.files.isEmpty, "зайві файли на iPod знайдено й прибрано (\(o.files.count))")
        } else { check(false, "пошук зайвих файлів") }

        // 11. iPod без ідентифікатора: зрозуміла помилка замість зіпсованої бази.
        let noGuid = root.appendingPathComponent("NO GUID", isDirectory: true)
        try? await PodSync.initFakeIPod(at: noGuid)
        try? "ModelNumStr: xC293\n".write(to: noGuid.appendingPathComponent("iPod_Control/Device/SysInfo"), atomically: true, encoding: .utf8)
        var plan = PodSync.Plan()
        plan.add("add:x", [("file", cdALAC.path), ("title", "x")])
        do { _ = try await PodSync.apply(mount: noGuid, plan: plan); check(false, "без FirewireGuid запис має зупинитись") }
        catch { check(error.localizedDescription.contains("FirewireGuid"), "без ідентифікатора iPod запис зупиняється з поясненням") }

        state.iPodMount = nil
        state.copy = IPodCopy()
        state.saveCopy()
        return failures.isEmpty
    }
}
