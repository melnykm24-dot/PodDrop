import Foundation
import AppKit

extension AppState {
    // MARK: - Прийом файлів

    /// Кинуті файли й папки. autoProcess — коли кинули на нотку в рядку меню: обробляємо без вікна.
    func importURLs(_ urls: [URL], autoProcess: Bool = false) {
        var newGroups: [ImportGroup] = []
        var loose: [ImportItem] = []
        var looseImages: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let files = Self.mediaFiles(in: url)
                guard !files.isEmpty else { continue }
                var g = ImportGroup(origin: .folder(url.lastPathComponent), items: files.map { ImportItem(url: $0) })
                g.droppedCover = Self.bestCoverImage(Self.imageFiles(in: url))
                newGroups.append(g)
            } else if AudioInspector.isMedia(url) {
                loose.append(ImportItem(url: url))
            } else if Self.isImage(url) {
                looseImages.append(url)
            }
        }
        if !loose.isEmpty {
            var g = ImportGroup(origin: .loose, items: loose)
            g.droppedCover = Self.bestCoverImage(looseImages)
            newGroups.append(g)
        }
        guard !newGroups.isEmpty else {
            alert = "Тут немає музики чи відео, які програма знає."
            return
        }
        groups.append(contentsOf: newGroups)
        if !autoProcess { section = .add }
        Task { await analyzeAll(autoProcess: autoProcess) }
    }

    static func mediaFiles(in folder: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for case let u as URL in e where AudioInspector.isMedia(u) { out.append(u) }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = "Додати"
        if panel.runModal() == .OK { importURLs(panel.urls) }
    }

    // MARK: - Аналіз: формат, відбиток, теги, обкладинка, текст

    func analyzeAll(autoProcess: Bool) async {
        guard !isAnalyzing else { return }
        isAnalyzing = true
        defer { isAnalyzing = false; busy = nil; progress = nil }

        let key = Pref.acoustID
        let canFingerprint = Fingerprinter.isAvailable && !key.isEmpty
        let listenAlways = Pref.d.bool(forKey: Pref.listenAlways)
        var keyRejected = false
        var fpErrorShown = false

        for gi in groups.indices {
            let pending = groups[gi].items.indices.filter { groups[gi].items[$0].status == .waiting }
            guard !pending.isEmpty else { continue }
            await readFolderName(gi)

            // 1. Формат, наявні теги, відбиток.
            for (n, ii) in pending.enumerated() {
                busy = "Розпізнаю: \(groups[gi].items[ii].url.lastPathComponent)"
                progress = Double(n) / Double(pending.count)
                groups[gi].items[ii].status = .analyzing
                var item = groups[gi].items[ii]
                let info = await AudioInspector.inspect(item.url)
                item.info = info
                item.kind = info.kind
                if !info.isSupported {
                    item.status = .problem(info.problem ?? "Непідтримуваний файл.")
                    item.include = false
                    groups[gi].items[ii] = item
                    continue
                }
                let existing = await TagReader.read(item.url)
                item.tags = TagCleaner.clean(existing.tags, kind: item.kind)
                if item.kind.isVideo {
                    if TagCleaner.parseEpisode(item.url.deletingPathExtension().lastPathComponent) != nil {
                        item.kind = .tvShow
                    }
                    fillVideoFromName(&item)
                }
                item.filledKind = item.kind
                if item.tags.album.hasSuffix(" - Single") && existing.tags.album.trimmed.isEmpty { item.tags.album = "" } // справжній альбом спершу шукаємо
                item.cover = existing.cover
                if let own = groups[gi].droppedCover {
                    // Картинка, закинута разом із файлами, — в пріоритеті (її можна замінити вручну чи з джерела).
                    item.cover = own
                    item.ownCover = true
                }
                if item.kind == .music, let fi = groups[gi].folderInfo {
                    // Назва папки — головний орієнтир для того, чого немає в тегах файлу.
                    if item.tags.album.trimmed.isEmpty, !fi.album.isEmpty { item.tags.album = fi.album }
                    if item.tags.artist.trimmed.isEmpty && item.tags.albumArtist.trimmed.isEmpty, !fi.artist.isEmpty {
                        item.tags.artist = fi.artist
                        item.tags.albumArtist = fi.artist
                    }
                    if item.tags.year.trimmed.isEmpty, !fi.year.isEmpty { item.tags.year = fi.year }
                    if !fi.editions.isEmpty { item.diag.append("Папка: \(fi.artist.isEmpty ? "?" : fi.artist) — \(fi.album), \(fi.year), \(fi.editions.joined(separator: ", ")).") }
                }
                item.fileTags = item.tags
                if item.kind == .music {
                    if !Fingerprinter.isAvailable { item.diag.append("Відбиток: модуль fpcalc не знайдено.") }
                    else if key.isEmpty { item.diag.append("Відбиток: ключ AcoustID не вказано, розпізнавання лише за назвою.") }
                    else if keyRejected { item.diag.append("Відбиток: ключ AcoustID не прийнято раніше, пропускаю.") }
                }
                let listen = listenAlways || listenOnce.contains(item.id)
                listenOnce.remove(item.id)
                if item.kind == .music, !listen { item.diag.append("Відбиток: перевірка за звуком вимкнена (кнопка «Перевірити за звуком»).") }
                if item.kind == .music, canFingerprint, !keyRejected, listen {
                    switch await Fingerprinter.fingerprint(item.url) {
                    case .failure(let e):
                        item.recognitionNote = e.localizedDescription
                        item.diag.append("Відбиток: \(e.localizedDescription)")
                        if !fpErrorShown { fpErrorShown = true; log(e.localizedDescription, error: true) }
                    case .success(let fp):
                        item.diag.append("Відбиток: готово (\(fp.duration) с, \(fp.fingerprint.count) символів).")
                        do {
                            let res = try await AcoustID.lookupDetailed(fingerprint: fp.fingerprint, duration: fp.duration, key: key)
                            if let best = res.candidates.first {
                                item.recordingID = best.recordingID
                                item.releaseCandidates = res.candidates.filter { $0.recordingID == best.recordingID }.flatMap(\.releaseIDs)
                                item.recognizedBy = "за звуком"
                                item.diag.append("AcoustID: знайдено запис (збіг \(Int(best.score * 100))%).")
                            } else {
                                let why = res.rawResults == 0 ? "у базі немає такого звуку"
                                    : (res.withoutRecordings == res.rawResults ? "звук є, але не прив'язаний до жодного запису MusicBrainz"
                                       : "найкращий збіг лише \(Int(res.bestScore * 100))%")
                                item.recognitionNote = "За звуком не впізнано: \(why)."
                                item.diag.append("AcoustID: результатів \(res.rawResults), \(why).")
                            }
                        } catch let e as AcoustID.APIError {
                            item.recognitionNote = e.localizedDescription
                            item.diag.append("AcoustID: \(e.localizedDescription)")
                            if e.isKeyProblem { keyRejected = true; fail(e.localizedDescription) }
                            else { log(e.localizedDescription, error: true) }
                        } catch {
                            item.recognitionNote = "AcoustID недоступний: \(error.localizedDescription)"
                            item.diag.append("AcoustID: немає зв'язку (\(error.localizedDescription)).")
                        }
                    }
                }
                // Назва й виконавець, за якими шукатимемо альбом.
                var searchTitle = item.tags.title
                var searchArtist = item.tags.artist
                var fpRecording: MusicBrainz.Recording?
                if let rid = item.recordingID {
                    do {
                        let rec = try await MusicBrainz.recording(rid)
                        // Звук упізнано: беремо точну назву й виконавця з бази, а не з файлу.
                        fpRecording = rec
                        searchTitle = rec.title
                        searchArtist = TagCleaner.splitFeat(MusicBrainz.credit(rec.artistCredit)).0
                        item.tags.title = rec.title
                        item.tags.artist = MusicBrainz.credit(rec.artistCredit)
                        item.diag.append("MusicBrainz: це «\(searchArtist) — \(searchTitle)».")
                    } catch {
                        item.diag.append("MusicBrainz: не вдалося прочитати запис (\(error.localizedDescription)).")
                    }
                }
                // Один і той самий запис буває на десятках релізів (сингли, збірки, концерти).
                // Шукаємо всі записи з цією назвою й виконавцем і беремо оригінальний студійний альбом.
                var found = false
                if item.kind == .music, !searchTitle.isEmpty, !searchArtist.isEmpty {
                    let variants = fpRecording == nil ? TagCleaner.searchVariants(searchTitle) : [searchTitle]
                    var lastError: String?
                    for variant in variants {
                        let recs: [MusicBrainz.Recording]
                        do { recs = try await MusicBrainz.searchRecording(title: variant, artist: searchArtist) }
                        catch { lastError = error.localizedDescription; continue }
                        guard let best = MusicBrainz.bestAlbumMatch(recs, title: variant, artist: searchArtist), !best.releaseIDs.isEmpty else { continue }
                        item.recordingID = best.recordingID
                        item.releaseCandidates = best.releaseIDs
                        item.releaseScores = best.scores
                        item.bestGroupID = best.groupID
                        item.matchedRecordingIDs = best.recordingIDs
                        if item.recognizedBy == nil { item.recognizedBy = "за назвою" }
                        item.recognitionNote = nil
                        item.diag.append("Пошук альбому за «\(searchArtist) — \(variant)»: знайдено.")
                        found = true
                        break
                    }
                    if !found { item.diag.append("Пошук альбому за назвою: нічого\(lastError.map { " (помилка: \($0))" } ?? "").") }
                } else if item.kind == .music, item.recordingID == nil {
                    item.diag.append("Пошук за назвою неможливий: немає назви або виконавця.")
                }
                // Пошук нічого не дав, але звук упізнано — беремо релізи самого запису.
                if !found, let rec = fpRecording, let best = MusicBrainz.bestAlbumMatch([rec], title: rec.title, artist: "") {
                    item.releaseCandidates = best.releaseIDs
                    item.releaseScores = best.scores
                    item.bestGroupID = best.groupID
                    item.matchedRecordingIDs = best.recordingIDs
                }
                if item.kind == .music, item.recordingID == nil, item.recognitionNote == nil {
                    item.recognitionNote = item.tags.artist.isEmpty
                        ? "Не впізнано: у назві файлу немає виконавця. Поправ теги вручну (подвійне клацання)."
                        : "Не знайдено в MusicBrainz, лишаю почищені теги з файлу."
                }
                groups[gi].items[ii] = item
            }

            // 1б. Альбом спершу: якщо більшість групи — один виконавець, то трек, який «за звуком» чи «за назвою»
            // знайшовся в іншого виконавця (вініл із шумом, схоже слово в назві), — хибний збіг.
            rejectForeignMatches(gi, pending: pending)

            // 2. Один реліз на всю групу, щоб альбом не розсипався на різні видання.
            var counts: [String: Int] = [:]
            for ii in pending { for r in Set(groups[gi].items[ii].releaseCandidates) { counts[r, default: 0] += 1 } }
            for ii in pending where groups[gi].items[ii].recordingID != nil {
                var item = groups[gi].items[ii]
                busy = "Шукаю альбом: \(item.tags.title.isEmpty ? item.url.lastPathComponent : item.tags.title)"
                var seenIDs = Set<String>()
                let unique = item.releaseCandidates.filter { seenIDs.insert($0).inserted }
                // Спершу якість (студійний альбом), потім — реліз, спільний для більшості треків папки.
                let ranked = unique.enumerated().sorted { a, b in
                    let sa = item.releaseScores[a.element] ?? 0, sb = item.releaseScores[b.element] ?? 0
                    if sa != sb { return sa > sb }
                    let ca = counts[a.element] ?? 0, cb = counts[b.element] ?? 0
                    return ca != cb ? ca > cb : a.offset < b.offset
                }.map(\.element)
                var chosen: (MusicBrainz.Release, TrackTags)?
                // Повний список релізів цих записів — точніший вибір альбому.
                let recIDs = [item.recordingID!] + item.matchedRecordingIDs.filter { $0 != item.recordingID! }.sorted()
                if let g = await MusicBrainz.bestReleaseGroup(recordingIDs: recIDs) { item.bestGroupID = g }
                if let gid = item.bestGroupID {
                    do {
                        if let c = try await MusicBrainz.canonicalAlbumTrack(groupID: gid, recordingIDs: item.matchedRecordingIDs.union([item.recordingID!]), title: item.tags.title) {
                            chosen = c
                        }
                    } catch { item.diag.append("Видання альбому: \(error.localizedDescription)") }
                }
                for rid in ranked.prefix(5) where chosen == nil {
                    guard let rel = try? await MusicBrainz.release(rid), let t = MusicBrainz.tags(for: item.recordingID!, in: rel) else { continue }
                    chosen = (rel, t)
                    break
                }
                if let c = chosen {
                    let rel = c.0, t = c.1
                    let lyrics = item.tags.lyrics
                    item.tags = t
                    if !lyrics.isEmpty { item.tags.lyrics = lyrics }
                    item.releaseID = rel.id
                    item.releaseGroupID = rel.releaseGroup?.id
                    item.diag.append("Альбом: «\(t.album)», \(t.year), трек \(t.trackNumber) з \(t.trackCount).")
                } else {
                    item.diag.append("Альбом: не вдалося прочитати жоден реліз.")
                }
                groups[gi].items[ii] = item
            }
            // 2б. Каталог Apple Music (запасний — Deezer): назви, виконавець, рік, порядок треків і дисків — як у каталозі.
            await applyCatalog(gi, pending: pending)

            // Однакове оформлення всіх тегів. Назви з MusicBrainz не чіпаємо (там уже правильний регістр, «DAMN.» лишається «DAMN.»),
            // лише шліфуємо знаки й фіти; теги з файлу ще й чистимо від сміття.
            let known = knownArtists.union(TagPolisher.knownArtists(groups[gi].items.map(\.tags)))
            for ii in pending where groups[gi].items[ii].info?.isSupported == true {
                let item = groups[gi].items[ii]
                let base = (item.releaseID == nil && item.catalog == nil) ? TagCleaner.clean(item.tags, kind: item.kind) : item.tags
                groups[gi].items[ii].tags = TagPolisher.polish(base, kind: item.kind, known: known)
            }

            // 3. Збірка різних виконавців без позначки — ставимо її самі.
            let albumItems = pending.filter { groups[gi].items[$0].kind == .music && !groups[gi].items[$0].tags.album.isEmpty }
            let byAlbum = Dictionary(grouping: albumItems) { groups[gi].items[$0].tags.album.normalizedKey }
            for (_, idx) in byAlbum where idx.count >= 3 {
                let artists = Set(idx.map { groups[gi].items[$0].tags.artist.normalizedKey })
                let albumArtists = Set(idx.map { groups[gi].items[$0].tags.albumArtist.normalizedKey })
                if artists.count >= 3 && (albumArtists == [""] || albumArtists.count > 1) {
                    for i in idx {
                        groups[gi].items[i].tags.compilation = true
                        groups[gi].items[i].tags.albumArtist = "Various Artists"
                    }
                }
            }

            // 4. Обкладинки і тексти.
            let maxSide = Pref.d.integer(forKey: Pref.coverMaxSize)
            let minSide = Pref.d.integer(forKey: Pref.minCoverSize)
            var coverCache: [String: Data] = [:]
            for ii in pending {
                var item = groups[gi].items[ii]
                guard item.info?.isSupported == true else { continue }
                busy = "Обкладинка і текст: \(item.tags.title.isEmpty ? item.url.lastPathComponent : item.tags.title)"
                let albumKey = (item.tags.albumArtist + "|" + item.tags.album).normalizedKey
                let existingSize = item.cover.flatMap { ImageUtil.pixelSize($0) }
                let tooSmall = existingSize.map { Int(min($0.width, $0.height)) < minSide } ?? true
                if Pref.d.bool(forKey: Pref.fetchCovers), tooSmall, !item.ownCover {
                    if let cached = coverCache[albumKey] {
                        item.cover = cached
                    } else if let u = item.catalogCoverURL, let d = try? await HTTP.shared.data(u), ImageUtil.pixelSize(d) != nil {
                        item.cover = d
                        coverCache[albumKey] = d
                    } else if let found = await CoverArt.find(releaseID: item.releaseID, releaseGroupID: item.releaseGroupID,
                                                               artist: item.tags.albumArtist.isEmpty ? item.tags.artist : item.tags.albumArtist,
                                                               album: item.tags.album, title: item.tags.title) {
                        let newSize = ImageUtil.pixelSize(found)
                        if (newSize?.width ?? 0) > (existingSize?.width ?? 0) { item.cover = found }
                        coverCache[albumKey] = item.cover
                    }
                }
                if let c = item.cover { item.cover = ImageUtil.normalizedCover(c, maxSide: maxSide) ?? c }
                // Тексти шукаються в самому кінці, на остаточні теги (див. finalLyrics), бо джерело ще можуть змінити.
                if Pref.d.bool(forKey: Pref.gaplessAll) { item.tags.gapless = true }
                if case .problem = item.status {} else { item.status = .ready }
                groups[gi].items[ii] = item
            }

            for ii in pending where groups[gi].items[ii].kind == .music && groups[gi].items[ii].recognizedBy == nil {
                let it = groups[gi].items[ii]
                log("Не впізнано «\(it.url.lastPathComponent)»: " + it.diag.joined(separator: " "), error: true)
            }

            // 5. Куди піде група.
            decideDestination(gi)
        }

        if autoProcess {
            let undecided = groups.flatMap(\.items).filter { $0.include && $0.needsDecision }.count
            if undecided > 0 {
                notify("PodDrop", "\(undecided) файл(и) стиснуті з втратами. Відкрий вікно, щоб вирішити, чи додавати їх.")
            }
            await processAll()
        }
    }

    func decideDestination(_ gi: Int) {
        let g = groups[gi]
        switch g.origin {
        case .folder(let name):
            // Папка з одним альбомом — це альбом. Інакше — плейлист з назвою папки.
            groups[gi].destination = g.isSingleAlbum ? .library : .playlist(name)
            groups[gi].newName = name
        case .loose:
            let many = g.items.filter(\.include).count > 1
            groups[gi].offerPlaylist = many && !g.isSingleAlbum && Pref.d.bool(forKey: Pref.askPlaylistForLoose)
            groups[gi].destination = .library
            if groups[gi].newName.isEmpty { groups[gi].newName = "Новий плейлист" }
        }
    }

    func removeGroup(_ id: UUID) { groups.removeAll { $0.id == id } }
    func clearFinishedGroups() {
        groups.removeAll { g in g.items.allSatisfy { if case .done = $0.status { return true }; return !$0.include } }
    }

    // MARK: - Обробка: конвертація, теги, «Музика», черга

    func processAll() async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false; busy = nil; progress = nil; Paths.cleanTemp() }

        // Моя збірка: назва альбому, позначка, порядок треків — ще до обробки.
        for gi in groups.indices {
            guard case .compilation(let name) = groups[gi].destination else { continue }
            let artist = Pref.d.string(forKey: Pref.compilationAlbumArtist) ?? "Різні виконавці"
            let idx = groups[gi].items.indices.filter { groups[gi].items[$0].include && groups[gi].items[$0].kind == .music }
            for (n, ii) in idx.enumerated() {
                groups[gi].items[ii].tags.album = name
                groups[gi].items[ii].tags.albumArtist = artist
                groups[gi].items[ii].tags.compilation = true
                groups[gi].items[ii].tags.trackNumber = n + 1
                groups[gi].items[ii].tags.trackCount = idx.count
                groups[gi].items[ii].tags.discNumber = 1
                groups[gi].items[ii].tags.discCount = 1
            }
        }

        // Аудіокниги з кількох файлів зшиваються в одну книгу ще до решти.
        let stitched = await stitchAudiobooks()
        let work = groups.indices.flatMap { gi in groups[gi].items.indices.map { (gi, $0) } }
            .filter { groups[$0.0].items[$0.1].include && groups[$0.0].items[$0.1].status == .ready && !groups[$0.0].items[$0.1].needsDecision }
        guard !work.isEmpty || !stitched.isEmpty else { return }

        var added = stitched.isEmpty ? 0 : 1
        for (n, (gi, ii)) in work.enumerated() {
            progress = Double(n) / Double(work.count)
            groups[gi].items[ii].status = .processing
            await finalLyrics(gi, ii)
            let item = groups[gi].items[ii]
            busy = "Обробляю \(n + 1) з \(work.count): \(item.tags.title.isEmpty ? item.url.lastPathComponent : item.tags.title)"
            do {
                let (file, tags) = try await process(item)
                var playlist: String?
                if case .playlist(let name) = groups[gi].destination { playlist = name }
                let newID = await addToCopy(file: file, tags: tags, kind: item.kind, cover: item.cover, playlist: playlist, note: item.recognizedBy)
                archive(itemID: newID, ready: file, source: item.url, sourceLossless: item.info?.isLossless ?? false,
                        tags: tags, kind: item.kind, cover: item.cover)
                if Pref.d.bool(forKey: Pref.alsoAddToMusic) {
                    do { _ = try await MusicBridge.addToLibrary(path: file.path) }
                    catch { log("«Музика» не прийняла «\(tags.title)»: \(error.localizedDescription)", error: true) }
                }
                groups[gi].items[ii].status = .done
                added += 1
            } catch {
                groups[gi].items[ii].status = .failed(error.localizedDescription)
                log("Не вдалося обробити «\(item.url.lastPathComponent)»: \(error.localizedDescription)", error: true)
            }
        }
        guard added > 0 else { return }
        log("Оброблено: \(added) файл(ів), вони в копії iPod і чекають синхронізації.")
        if iPodConnected && Pref.d.bool(forKey: Pref.autoSyncOnConnect) {
            await sync()
        } else {
            notify("PodDrop", "Готово: \(added) трек(ів). Підключи iPod — вони закинуться самі.")
        }
    }

    /// Конвертація і теги. Повертає готовий файл у ~/Music/PodDrop.
    private func process(_ item: ImportItem) async throws -> (URL, TrackTags) {
        guard let info = item.info else { throw ConversionError.failed("Файл не проаналізовано.") }
        var tags = item.tags
        if tags.title.isEmpty { tags.title = item.url.deletingPathExtension().lastPathComponent }

        // Куди класти готовий файл: ~/Music/PodDrop/Виконавець/Альбом/
        let artistDir = Paths.safeFileName(tags.albumArtist.isEmpty ? (tags.artist.isEmpty ? "Невідомий виконавець" : tags.artist) : tags.albumArtist)
        let albumDir = Paths.safeFileName(tags.album.isEmpty ? "Без альбому" : tags.album)
        let dir = Paths.processed.appendingPathComponent(artistDir).appendingPathComponent(albumDir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let prefix = tags.trackNumber > 0 ? String(format: "%02d ", tags.trackNumber) : ""
        let baseName = Paths.safeFileName(prefix + tags.title)

        let srcExt = item.url.pathExtension.lowercased()
        var outURL: URL
        let tempOut = Paths.temp.appendingPathComponent(UUID().uuidString)
        if item.kind.isVideo {
            outURL = dir.appendingPathComponent(baseName).appendingPathExtension("m4v")
            let tmp = tempOut.appendingPathExtension("m4v")
            try await VideoConverter.convert(input: item.url, output: tmp) { [weak self] p in
                Task { @MainActor in self?.progress = p }
            }
            outURL = Paths.unique(outURL)
            try FileManager.default.moveItem(at: tmp, to: outURL)
        } else {
            let wantExt = item.kind == .audiobook ? "m4b" : "m4a"
            if info.isLossless {
                let alreadyCD = info.codecName == "ALAC" && info.sampleRate == 44_100 && info.bitDepth <= 16
                let tmp = tempOut.appendingPathExtension(wantExt)
                if alreadyCD { try AudioConverter.copy(input: item.url, output: tmp) }
                else { try AudioConverter.convertToALAC(input: item.url, output: tmp) }
                outURL = Paths.unique(dir.appendingPathComponent(baseName).appendingPathExtension(wantExt))
                try FileManager.default.moveItem(at: tmp, to: outURL)
            } else {
                if ["mp3", "m4a", "aac", "m4b"].contains(srcExt) {
                    // Стиснутий файл, який iPod грає: перекодування якості не додасть, тож копіюємо як є.
                    let ext = srcExt == "mp3" ? "mp3" : (item.kind == .audiobook ? "m4b" : "m4a")
                    outURL = Paths.unique(dir.appendingPathComponent(baseName).appendingPathExtension(ext))
                    try AudioConverter.copy(input: item.url, output: outURL)
                } else {
                    // Формат, який iPod не грає (OGG, Opus, CAF тощо): перетворюємо в AAC.
                    let tmp = tempOut.appendingPathExtension("m4a")
                    try await AudioExport.toM4A(input: item.url, output: tmp)
                    outURL = Paths.unique(dir.appendingPathComponent(baseName).appendingPathExtension(wantExt))
                    try FileManager.default.moveItem(at: tmp, to: outURL)
                }
            }
        }

        let isMP4 = ["m4a", "m4b", "m4v", "mp4"].contains(outURL.pathExtension.lowercased())
        if isMP4 {
            try MP4Tagger.write(tags: tags, cover: item.cover, kind: item.kind, to: outURL)
        } else if outURL.pathExtension.lowercased() == "mp3", !tags.lyrics.trimmed.isEmpty {
            try? ID3Lyrics.set(tags.lyrics, in: outURL)
        }
        return (outURL, tags)
    }
    /// Теги за каталогом: для кожного альбому групи шукає видання в Apple Music (потім Deezer) і бере звідти
    /// назви треків, виконавців, альбом, рік, жанр, номери треків і дисків та обкладинку.
    /// Якщо ніде не знайшлося — лишаються теги з MusicBrainz або з файлу, а трек позначається «не знайдено в каталозі».
    func applyCatalog(_ gi: Int, pending: [Int]) async {
        let music = pending.filter { groups[gi].items[$0].kind == .music && groups[gi].items[$0].info?.isSupported == true }
        guard !music.isEmpty, Pref.d.object(forKey: Pref.useCatalog) as? Bool ?? true else { return }
        // Альбоми групи: виконавець альбому (або головний виконавець) + назва альбому.
        let clusters = Dictionary(grouping: music) { i -> String in
            let t = groups[gi].items[i].tags
            let who = t.albumArtist.isEmpty ? TagPolisher.splitArtist(t.artist, known: [], albumArtist: "").main : t.albumArtist
            return who.normalizedKey + "|" + Catalogs.baseAlbum(t.album)
        }
        for (_, idx) in clusters {
            let first = groups[gi].items[idx[0]].tags
            let who = first.albumArtist.isEmpty ? TagPolisher.splitArtist(first.artist, known: [], albumArtist: "").main : first.albumArtist
            busy = "Каталог Apple Music: \(first.album.isEmpty ? who : first.album)"
            let probes = idx.map { (title: groups[gi].items[$0].tags.title, duration: groups[gi].items[$0].info?.duration ?? 0) }
            guard let album = await Catalogs.findAlbum(artist: who, album: first.album, items: probes) else {
                for i in idx where groups[gi].items[i].releaseID == nil {
                    groups[gi].items[i].recognitionNote = "Не знайдено в каталозі: теги з файлу, перевір їх вручну."
                    groups[gi].items[i].diag.append("Каталог: альбому немає ні в Apple Music, ні в Deezer.")
                }
                for i in idx where groups[gi].items[i].releaseID != nil { groups[gi].items[i].catalog = "MusicBrainz" }
                continue
            }
            let matches = Catalogs.match(probes, to: album)
            for (k, i) in idx.enumerated() {
                guard let m = matches[k] else {
                    groups[gi].items[i].diag.append("Каталог: «\(album.title)» знайдено (\(album.source)), але цього треку в ньому не знайшлося.")
                    continue
                }
                let tr = album.tracks[m]
                var t = groups[gi].items[i].tags
                t.title = tr.title
                t.artist = tr.artist.isEmpty ? album.artist : tr.artist
                t.albumArtist = album.artist
                t.album = album.title
                if !album.year.isEmpty { t.year = album.year }
                if !album.genre.isEmpty { t.genre = album.genre }
                t.trackNumber = tr.number
                t.trackCount = album.trackCount(onDisc: tr.disc)
                t.discNumber = tr.disc
                t.discCount = album.discCount
                t.compilation = TagPolisher.variousArtists.contains(album.artist.normalizedKey)
                groups[gi].items[i].tags = t
                groups[gi].items[i].catalog = album.source
                groups[gi].items[i].catalogCoverURL = album.coverURL
                groups[gi].items[i].recognitionNote = nil
                if groups[gi].items[i].recognizedBy == nil { groups[gi].items[i].recognizedBy = "за каталогом" }
                groups[gi].items[i].diag.append("Каталог \(album.source): «\(album.title)», \(album.year), диск \(tr.disc), трек \(tr.number).")
            }
        }
    }
}

// MARK: - Тип файлу: фільм, серіал, подкаст, аудіокнига

extension AppState {
    /// Назва, рік, серіал, сезон і серія з назви файлу (без каталогів). Те, що не вийшло розібрати, позначається.
    func fillVideoFromName(_ item: inout ImportItem) {
        let name = item.url.deletingPathExtension().lastPathComponent
        let fileTitle = item.tags.title.trimmed
        let titleIsFileName = fileTitle.isEmpty || fileTitle.normalizedKey == name.normalizedKey
            || fileTitle.normalizedKey == TagCleaner.releaseName(name).normalizedKey
        switch item.kind {
        case .tvShow:
            if let ep = TagCleaner.parseEpisode(name) {
                if !ep.show.isEmpty { item.tags.tvShow = ep.show; item.tags.album = ep.show }
                if ep.season > 0 { item.tags.season = ep.season; item.tags.discNumber = ep.season }
                item.tags.episode = ep.episode
                item.tags.trackNumber = ep.episode
                if !ep.title.isEmpty, titleIsFileName { item.tags.title = ep.title }
                else if titleIsFileName { item.tags.title = "Серія \(ep.episode)" }
            }
            var missing: [String] = []
            if item.tags.tvShow.trimmed.isEmpty { missing.append("серіал") }
            if item.tags.season <= 0 { missing.append("сезон") }
            if item.tags.episode <= 0 { missing.append("серію") }
            item.recognitionNote = missing.isEmpty ? nil : "Не розпізнано з назви файлу: \(missing.joined(separator: ", ")). Впиши вручну (двічі клацни рядок)."
        case .video:
            let m = TagCleaner.parseMovie(name)
            if titleIsFileName, !m.title.isEmpty { item.tags.title = m.title }
            if item.tags.year.trimmed.isEmpty { item.tags.year = m.year }
            item.tags.tvShow = ""; item.tags.season = 0; item.tags.episode = 0
            item.recognitionNote = item.tags.year.isEmpty ? "Рік не розпізнано з назви файлу. Якщо треба, впиши вручну." : nil
        default:
            break
        }
    }

    /// Користувач змінив тип файлу в «Додати»: одразу заповнюємо поля для нового типу.
    func importKindChanged(group gid: UUID, item iid: UUID) async {
        guard let gi = groups.firstIndex(where: { $0.id == gid }),
              let ii = groups[gi].items.firstIndex(where: { $0.id == iid }) else { return }
        var item = groups[gi].items[ii]
        guard item.filledKind != item.kind else { return }
        item.filledKind = item.kind
        groups[gi].items[ii].filledKind = item.kind
        switch item.kind {
        case .tvShow, .video:
            fillVideoFromName(&item)
            groups[gi].items[ii] = item
        case .podcast:
            await fillPodcasts(group: gid, items: [iid])
        case .audiobook:
            item.recognitionNote = groups[gi].items.filter({ $0.include && $0.kind == .audiobook }).count > 1
                ? "Файли аудіокниги зшиються в одну книгу M4B, кожен файл стане главою." : nil
            groups[gi].items[ii] = item
        default:
            item.recognitionNote = nil
            groups[gi].items[ii] = item
        }
    }

    /// «Тип для всіх» у заголовку групи.
    func setGroupKind(_ gid: UUID, _ kind: MediaKind) async {
        guard let gi = groups.firstIndex(where: { $0.id == gid }) else { return }
        let ids = groups[gi].items.indices.filter { groups[gi].items[$0].info?.isSupported == true && groups[gi].items[$0].kind.isVideo == kind.isVideo }
        for ii in ids { groups[gi].items[ii].kind = kind }
        for ii in ids { await importKindChanged(group: gid, item: groups[gi].items[ii].id) }
    }

    /// Подкаст: шукаємо випуск в Apple Podcasts за назвою; якщо немає (наприклад, аудіо з Telegram) —
    /// назва з файлу й дата файлу, решту користувач допише сам.
    func fillPodcasts(group gid: UUID, items ids: [UUID]) async {
        for iid in ids {
            guard let gi = groups.firstIndex(where: { $0.id == gid }),
                  let ii = groups[gi].items.firstIndex(where: { $0.id == iid }) else { continue }
            var item = groups[gi].items[ii]
            guard item.kind == .podcast else { continue }
            busy = "Шукаю подкаст: \(item.url.lastPathComponent)"
            let fileName = TagCleaner.tidyPart(TagCleaner.releaseName(item.url.deletingPathExtension().lastPathComponent))
            if item.tags.title.trimmed.isEmpty { item.tags.title = fileName }
            item.tags.trackNumber = 0; item.tags.trackCount = 0; item.tags.discNumber = 0; item.tags.discCount = 0
            item.tags.compilation = false
            item.tags.lyrics = ""
            if let ep = await ApplePodcasts.findEpisode(title: item.tags.title, show: item.tags.album) {
                item.tags.title = ep.title
                item.tags.album = ep.show
                if !ep.author.isEmpty { item.tags.artist = ep.author; item.tags.albumArtist = ep.author }
                if !ep.date.isEmpty { item.tags.releaseDate = ep.date; item.tags.year = String(ep.date.prefix(4)) }
                if !ep.summary.isEmpty { item.tags.summary = ep.summary }
                if !ep.genre.isEmpty { item.tags.genre = ep.genre }
                if item.cover == nil, let u = ep.artwork, let d = try? await HTTP.shared.data(u) {
                    item.cover = ImageUtil.normalizedCover(d, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)) ?? d
                }
                item.catalog = "Apple Podcasts"
                item.recognitionNote = nil
                item.recognizedBy = "Apple Podcasts"
            } else {
                if item.tags.releaseDate.isEmpty {
                    let attrs = try? item.url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                    if let d = attrs?.creationDate ?? attrs?.contentModificationDate {
                        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
                        item.tags.releaseDate = f.string(from: d)
                        item.tags.year = String(item.tags.releaseDate.prefix(4))
                    }
                }
                if item.tags.genre.trimmed.isEmpty { item.tags.genre = "Podcast" }
                item.recognitionNote = "Немає в Apple Podcasts: назва з файлу, дата — коли файл завантажено. Назву подкасту, автора й опис допиши вручну."
            }
            groups[gi].items[ii] = item
        }
        busy = nil
    }

    /// Аудіокнига з кількох файлів групи → одна книга M4B, кожен файл стає главою.
    /// Повертає індекси файлів, які пішли в книгу (їх більше не обробляти окремо).
    func stitchAudiobooks() async -> Set<String> {
        var used = Set<String>()
        for gi in groups.indices {
            let idx = groups[gi].items.indices.filter {
                let it = groups[gi].items[$0]
                return it.include && it.kind == .audiobook && it.status == .ready && it.info?.isSupported == true
            }
            guard idx.count > 1 else { continue }
            let parts = idx.sorted { a, b in
                let x = groups[gi].items[a], y = groups[gi].items[b]
                if x.tags.discNumber != y.tags.discNumber { return x.tags.discNumber < y.tags.discNumber }
                if x.tags.trackNumber != y.tags.trackNumber, x.tags.trackNumber > 0, y.tags.trackNumber > 0 { return x.tags.trackNumber < y.tags.trackNumber }
                return x.url.lastPathComponent.localizedStandardCompare(y.url.lastPathComponent) == .orderedAscending
            }
            let first = groups[gi].items[parts[0]]
            var tags = first.tags
            let folder: String = { if case .folder(let n) = groups[gi].origin { return n }; return "" }()
            let book = [tags.album, folder, tags.title].map(\.trimmed).first { !$0.isEmpty } ?? "Аудіокнига"
            tags.title = book
            tags.album = book
            let author = [tags.albumArtist, tags.artist].map(\.trimmed).first { !$0.isEmpty } ?? ""
            tags.artist = author
            tags.albumArtist = author
            tags.narrator = parts.map { groups[gi].items[$0].tags.narrator.trimmed }.first { !$0.isEmpty } ?? tags.narrator
            tags.trackNumber = 1; tags.trackCount = 1; tags.discNumber = 1; tags.discCount = 1
            tags.lyrics = ""
            tags.compilation = false
            if tags.genre.trimmed.isEmpty { tags.genre = "Audiobook" }
            let cover = parts.compactMap { groups[gi].items[$0].cover }.first

            for ii in parts { groups[gi].items[ii].status = .processing }
            busy = "Зшиваю аудіокнигу «\(book)» з \(parts.count) файлів…"
            do {
                let dir = Paths.processed.appendingPathComponent(Paths.safeFileName(author.isEmpty ? "Невідомий автор" : author))
                    .appendingPathComponent(Paths.safeFileName(book))
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let out = Paths.unique(dir.appendingPathComponent(Paths.safeFileName(book)).appendingPathExtension("m4b"))
                let input = parts.enumerated().map { n, ii -> (url: URL, title: String) in
                    let it = groups[gi].items[ii]
                    let t = it.tags.title.trimmed
                    let fallback = TagCleaner.tidyPart(TagCleaner.releaseName(it.url.deletingPathExtension().lastPathComponent))
                    return (it.url, t.isEmpty || t == book ? (fallback.isEmpty ? "Глава \(n + 1)" : fallback) : t)
                }
                let result = try await AudioExport.stitch(input, output: out)
                try MP4Tagger.write(tags: tags, cover: cover, kind: .audiobook, to: out)
                try MP4Chapters.add(result.chapters, duration: result.duration, to: out)
                let bookID = await addToCopy(file: out, tags: tags, kind: .audiobook, cover: cover, playlist: nil, note: "аудіокнига з \(parts.count) файлів")
                archive(itemID: bookID, ready: out, source: nil, sourceLossless: false, tags: tags, kind: .audiobook, cover: cover)
                for ii in parts { groups[gi].items[ii].status = .done; used.insert(groups[gi].items[ii].id.uuidString) }
                log("Аудіокнигу «\(book)» зшито: \(parts.count) глав.")
            } catch {
                for ii in parts { groups[gi].items[ii].status = .failed(error.localizedDescription) }
                log("Не вдалося зшити аудіокнигу «\(book)»: \(error.localizedDescription)", error: true)
            }
        }
        busy = nil
        return used
    }
}

// MARK: - Хибні збіги в альбомі

extension AppState {
    static func mainArtist(_ s: String) -> String {
        TagPolisher.splitArtist(TagCleaner.splitFeat(s).0, known: [], albumArtist: "").main.trimmed
    }

    /// Виконавець групи: за тегами файлів (виконавець альбому, виконавець), назвою папки й тим, що знайшлося.
    /// Повертає ім'я, якщо за нього щонайменше половина треків групи.
    func groupArtist(_ gi: Int, pending: [Int]) -> String? {
        let music = pending.filter { groups[gi].items[$0].kind == .music }
        guard music.count >= 3 else { return nil }
        var votes: [String: (name: String, n: Int)] = [:]
        func vote(_ name: String, _ w: Int) {
            let m = Self.mainArtist(name)
            guard !m.isEmpty else { return }
            // Псевдоніми (Ye / Kanye West) рахуються разом.
            let key = votes.keys.first { Catalogs.artistMatches(votes[$0]!.name, m) } ?? m.normalizedKey
            votes[key] = (votes[key]?.name ?? m, (votes[key]?.n ?? 0) + w)
        }
        for ii in music {
            let it = groups[gi].items[ii]
            var names = Set<String>()
            if let f = it.fileTags {
                for n in [f.albumArtist, f.artist] where !n.trimmed.isEmpty { names.insert(Self.mainArtist(n).normalizedKey) }
                if let a = [f.albumArtist, f.artist].first(where: { !$0.trimmed.isEmpty }) { vote(a, 2) }
            }
            if !it.tags.artist.isEmpty, !names.contains(Self.mainArtist(it.tags.artist).normalizedKey) { vote(it.tags.artist, 1) }
        }
        if case .folder(let name) = groups[gi].origin, let dash = name.range(of: " - ") {
            vote(String(name[..<dash.lowerBound]), 2)
        }
        let sorted = votes.values.sorted { $0.n > $1.n }
        guard let best = sorted.first else { return nil }
        let second = sorted.dropFirst().first?.n ?? 0
        // Явна більшість: щонайменше половина треків і вдвічі більше голосів, ніж у наступного.
        return best.n >= max(3, (music.count + 1) / 2) && best.n >= 2 * second ? best.name : nil
    }

    func rejectForeignMatches(_ gi: Int, pending: [Int]) {
        guard let artist = groupArtist(gi, pending: pending) else { return }
        for ii in pending where groups[gi].items[ii].kind == .music && groups[gi].items[ii].recordingID != nil {
            var it = groups[gi].items[ii]
            let found = Self.mainArtist(it.tags.artist)
            guard !found.isEmpty, !Catalogs.artistMatches(found, artist),
                  !(it.tags.artist.normalizedKey.contains(artist.normalizedKey)) else { continue }
            let wrong = "\(it.tags.artist) — \(it.tags.title)"
            it.diag.append("Відкинуто збіг «\(wrong)» (\(it.recognizedBy ?? "?")): в альбомі виконавець «\(artist)».")
            it.tags = it.fileTags ?? it.tags
            if Self.mainArtist(it.tags.artist).isEmpty || !Catalogs.artistMatches(Self.mainArtist(it.tags.artist), artist) {
                if it.tags.albumArtist.trimmed.isEmpty { it.tags.albumArtist = artist }
                if it.tags.artist.trimmed.isEmpty { it.tags.artist = artist }
            }
            it.recordingID = nil
            it.releaseCandidates = []
            it.releaseScores = [:]
            it.bestGroupID = nil
            it.matchedRecordingIDs = []
            it.recognizedBy = nil
            it.recognitionNote = "Розпізнало як «\(wrong)», але це не з цього альбому. Лишаю теги з файлу, назву звірю з каталогом альбому; перевір цей трек."
            groups[gi].items[ii] = it
        }
    }
}

// MARK: - Назва папки й перевірка за звуком

extension AppState {
    /// Розбирає назву папки групи. Якщо виконавця не відокремлено « - », пробує відокремити за тегами файлів, потім за каталогом Apple.
    func readFolderName(_ gi: Int) async {
        guard groups[gi].folderInfo == nil, case .folder(let name) = groups[gi].origin else { return }
        var fi = TagCleaner.parseFolder(name)
        if fi.artist.isEmpty, !fi.album.isEmpty {
            busy = "Читаю назву папки: \(name)"
            // Виконавець із тегів першого файлу, якщо назва папки з нього починається.
            var fromTags: String?
            for it in groups[gi].items.prefix(3) {
                let t = await TagReader.read(it.url).tags
                let a = [t.albumArtist, t.artist].map(\.trimmed).first { !$0.isEmpty } ?? ""
                if !a.isEmpty, fi.album.normalizedKey.hasPrefix(a.normalizedKey) { fromTags = a; break }
            }
            if let a = fromTags, let r = fi.album.range(of: a, options: [.caseInsensitive, .diacriticInsensitive]) {
                fi.artist = a
                fi.album = TagCleaner.tidyPart(String(fi.album[r.upperBound...]))
            } else if Pref.d.object(forKey: Pref.useCatalog) as? Bool ?? true, let split = await Catalogs.splitArtistAlbum(fi.album) {
                fi.artist = split.artist
                fi.album = split.album
            }
        }
        groups[gi].folderInfo = fi
    }

    /// Кнопка «Перевірити за звуком»: заново розпізнає вибрані треки (або всю групу) за відбитком звуку.
    func verifyBySound(group gid: UUID, items ids: [UUID]? = nil) async {
        guard let gi = groups.firstIndex(where: { $0.id == gid }) else { return }
        guard Fingerprinter.isAvailable, !Pref.acoustID.isEmpty else {
            alert = "Для перевірки за звуком потрібен ключ AcoustID у Налаштуваннях."
            return
        }
        for ii in groups[gi].items.indices where groups[gi].items[ii].kind == .music && (ids == nil || ids!.contains(groups[gi].items[ii].id)) {
            switch groups[gi].items[ii].status {
            case .done, .processing: continue
            default: break
            }
            listenOnce.insert(groups[gi].items[ii].id)
            groups[gi].items[ii].status = .waiting
        }
        await analyzeAll(autoProcess: false)
    }
}

// MARK: - Тексти на остаточні теги

extension AppState {
    static func lyricsKey(_ t: TrackTags) -> String {
        let title = t.title.replacingOccurrences(of: #"\s*\((feat|ft)\.?[^)]*\)"#, with: "", options: [.regularExpression, .caseInsensitive])
        return Self.mainArtist(t.artist).normalizedKey + "|" + title.normalizedKey
    }

    /// Останній крок перед записом: текст для остаточних виконавця й назви. Якщо джерело змінило пісню,
    /// старий знайдений текст замінюється; текст, який користувач вписав сам, лишається.
    func finalLyrics(_ gi: Int, _ ii: Int) async {
        var item = groups[gi].items[ii]
        guard item.kind == .music, Pref.d.bool(forKey: Pref.fetchLyrics) else { return }
        let key = Self.lyricsKey(item.tags)
        let hasText = !item.tags.lyrics.trimmed.isEmpty
        let autoForOther = item.lyricsAutoKey != nil && item.lyricsAutoKey != key
        guard !hasText || autoForOther else { return }
        busy = "Шукаю текст: \(item.tags.title)"
        let title = item.tags.title.replacingOccurrences(of: #"\s*\((feat|ft)\.?[^)]*\)"#, with: "", options: [.regularExpression, .caseInsensitive])
        var text = await Lyrics.find(artist: item.tags.artist, title: title, album: item.tags.album, duration: item.info?.duration ?? 0)
        if text == nil, !item.tags.albumArtist.isEmpty, item.tags.albumArtist != item.tags.artist {
            text = await Lyrics.find(artist: item.tags.albumArtist, title: title, album: item.tags.album, duration: item.info?.duration ?? 0)
        }
        if let text {
            item.tags.lyrics = text
            item.lyricsAutoKey = key
        } else if autoForOther {
            item.tags.lyrics = ""      // старий текст був від іншої пісні
            item.lyricsAutoKey = nil
        }
        groups[gi].items[ii] = item
    }
}

// MARK: - Картинка, закинута разом із піснями

extension AppState {
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "tif", "tiff", "bmp", "gif"]
    static func isImage(_ u: URL) -> Bool { imageExtensions.contains(u.pathExtension.lowercased()) }

    static func imageFiles(in folder: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for case let u as URL in e where isImage(u) { out.append(u) }
        return out
    }

    /// Найкраща обкладинка серед картинок: названа cover / front / folder, інакше найбільша.
    static func bestCoverImage(_ urls: [URL]) -> Data? {
        guard !urls.isEmpty else { return nil }
        func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        let named = urls.filter { $0.deletingPathExtension().lastPathComponent.range(of: #"(?i)^(cover|front|folder|albumart|обкладинка|обложка)"#, options: .regularExpression) != nil }
        let pick = (named.isEmpty ? urls : named).max { size($0) < size($1) }
        guard let u = pick, let d = try? Data(contentsOf: u), ImageUtil.pixelSize(d) != nil else { return nil }
        return ImageUtil.normalizedCover(d, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)) ?? d
    }
}
