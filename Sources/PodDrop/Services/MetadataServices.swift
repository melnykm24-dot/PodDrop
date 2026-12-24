import Foundation

// MARK: - AcoustID

/// Пошук запису за відбитком. Потрібен безкоштовний ключ програми з acoustid.org (вставляється в Налаштуваннях).
enum AcoustID {
    struct Candidate { var recordingID: String; var score: Double; var releaseIDs: [String] }

    private struct Response: Decodable {
        struct Res: Decodable { let score: Double; let recordings: [Rec]? }
        struct Rec: Decodable { let id: String; let releases: [Rel]? }
        struct Rel: Decodable { let id: String }
        let status: String
        let results: [Res]?
    }

    struct APIError: LocalizedError {
        var message: String
        var code: Int
        var isKeyProblem: Bool { code == 4 || message.lowercased().contains("api key") || message.lowercased().contains("client") }
        var errorDescription: String? {
            isKeyProblem
            ? "AcoustID не прийняв ключ (\(message)). Потрібен ключ програми: на acoustid.org натисни «Register an application» і скопіюй ключ звідти. Ключ з твого профілю (user API key) тут не підходить."
            : "AcoustID відповів помилкою: \(message)"
        }
    }

    private struct ErrorResponse: Decodable {
        struct E: Decodable { let message: String; let code: Int? }
        let status: String
        let error: E?
    }

    struct LookupResult { var candidates: [Candidate]; var rawResults: Int; var bestScore: Double; var withoutRecordings: Int }

    static func lookup(fingerprint: String, duration: Int, key: String) async throws -> [Candidate] {
        try await lookupDetailed(fingerprint: fingerprint, duration: duration, key: key).candidates
    }

    static func lookupDetailed(fingerprint: String, duration: Int, key: String) async throws -> LookupResult {
        // Відбиток довгий, тому надсилаємо POST, як радить AcoustID.
        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "client", value: key), URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "duration", value: String(duration)), URLQueryItem(name: "fingerprint", value: fingerprint),
            URLQueryItem(name: "meta", value: "recordings releases")
        ]
        let body = Data((comps.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let data = try await HTTP.shared.post(URL(string: "https://api.acoustid.org/v2/lookup")!, form: body, minInterval: 0.34)
        if let e = try? JSONDecoder().decode(ErrorResponse.self, from: data), e.status != "ok" {
            throw APIError(message: e.error?.message ?? "невідома помилка", code: e.error?.code ?? 0)
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { throw HTTPError.badData }
        guard r.status == "ok" else { return LookupResult(candidates: [], rawResults: 0, bestScore: 0, withoutRecordings: 0) }
        var out: [Candidate] = []
        var noRec = 0
        for res in r.results ?? [] {
            let recs = res.recordings ?? []
            if recs.isEmpty { noRec += 1 }
            guard res.score >= 0.4 else { continue }
            for rec in recs {
                out.append(Candidate(recordingID: rec.id, score: res.score, releaseIDs: (rec.releases ?? []).map(\.id)))
            }
        }
        let best = (r.results ?? []).map(\.score).max() ?? 0
        return LookupResult(candidates: out.sorted { $0.score > $1.score }, rawResults: r.results?.count ?? 0, bestScore: best, withoutRecordings: noRec)
    }
}

// MARK: - MusicBrainz

enum MusicBrainz {
    static let base = "https://musicbrainz.org/ws/2/"

    struct ArtistCredit: Decodable {
        let name: String
        let joinphrase: String?
    }
    struct Genre: Decodable { let name: String; let count: Int? }
    struct ReleaseGroup: Decodable {
        let id: String
        let primaryType: String?
        let secondaryTypes: [String]?
        let genres: [Genre]?
        let firstReleaseDate: String?
        let title: String?
        enum CodingKeys: String, CodingKey { case id, genres, title; case primaryType = "primary-type"; case secondaryTypes = "secondary-types"; case firstReleaseDate = "first-release-date" }
    }
    struct Recording: Decodable {
        let id: String
        let title: String
        let length: Int?
        let artistCredit: [ArtistCredit]?
        let releases: [ReleaseStub]?
        let score: Int?
        enum CodingKeys: String, CodingKey { case id, title, length, releases, score; case artistCredit = "artist-credit" }
    }
    struct StubMedium: Decodable { let format: String?; let trackCount: Int?
        enum CodingKeys: String, CodingKey { case format; case trackCount = "track-count" } }
    struct ReleaseStub: Decodable {
        let id: String; let title: String?; let status: String?; let date: String?
        let releaseGroup: ReleaseGroup?
        let media: [StubMedium]?
        enum CodingKeys: String, CodingKey { case id, title, status, date, media; case releaseGroup = "release-group" }
    }

    /// Оцінка релізу: найвище — офіційний студійний альбом (не сингл, не збірка, не концерт, не саундтрек),
    /// стандартне видання на CD, найраніша дата.
    static func stubScore(_ s: ReleaseStub) -> Int {
        var v = 0
        let primary = s.releaseGroup?.primaryType ?? ""
        let secondary = (s.releaseGroup?.secondaryTypes ?? []).map { $0.lowercased() }
        if s.status == "Official" { v += 4 } else if s.status != nil { v -= 6 }
        switch primary {
        case "Album": v += 20
        case "EP": v += 4
        case "Single": v -= 5
        default: v -= 2
        }
        if secondary.isEmpty { v += 12 }
        for bad in ["compilation", "live", "soundtrack", "remix", "dj-mix", "mixtape/street", "demo", "interview", "spokenword", "audio drama"] where secondary.contains(bad) {
            v -= 10
        }
        let title = (s.title ?? "").lowercased()
        for w in ["deluxe", "special", "expanded", "anniversary", "edition", "remaster", "collector", "box", "bonus"] where title.contains(w) { v -= 3 }
        let formats = (s.media ?? []).compactMap { $0.format?.lowercased() }
        if formats.contains(where: { $0.contains("cd") }) { v += 2 }
        if formats.contains(where: { $0.contains("dvd") || $0.contains("blu-ray") || $0.contains("vhs") }) { v -= 8 }
        return v
    }

    /// Серед знайдених записів вибирає той, що є на оригінальному студійному альбомі.
    /// Повертає ID запису і релізи, найкращий першим.
    static func bestAlbumMatch(_ recs: [Recording], title: String, artist: String) -> (recordingID: String, releaseIDs: [String], scores: [String: Int], groupID: String?, recordingIDs: Set<String>)? {
        let tKey = title.normalizedKey, aKey = artist.normalizedKey
        func artistOK(_ r: Recording) -> Bool {
            let ra = credit(r.artistCredit).normalizedKey
            return aKey.isEmpty || ra.contains(aKey) || aKey.contains(ra)
        }
        // Спершу точний збіг назви, і лише якщо такого немає — «назва + щось» (Radio Edit тощо).
        var pool = recs.filter { $0.title.normalizedKey == tKey && artistOK($0) }
        if pool.isEmpty { pool = recs.filter { ($0.title.normalizedKey.hasPrefix(tKey) || tKey.hasPrefix($0.title.normalizedKey)) && artistOK($0) } }
        if pool.isEmpty { pool = recs.filter { ($0.score ?? 0) >= 95 } }
        var all: [(rec: String, stub: ReleaseStub, score: Int)] = []
        for r in pool { for st in r.releases ?? [] { all.append((r.id, st, stubScore(st))) } }
        guard !all.isEmpty else { return pool.first.map { ($0.id, [], [:], nil, Set(pool.map(\.id))) } }
        // Серед найкращих за типом перемагає найраніший: оригінальний «Bad» 1987, а не «Bad 25» 2012.
        func date(_ s: ReleaseStub) -> String { (s.date?.isEmpty == false) ? s.date! : "9999" }
        let top = all.map(\.score).max() ?? 0
        all.sort { a, b in
            let at = a.score >= top - 4, bt = b.score >= top - 4
            if at != bt { return at }
            if at && bt, date(a.stub) != date(b.stub) { return date(a.stub) < date(b.stub) }
            if a.score != b.score { return a.score > b.score }
            return date(a.stub) < date(b.stub)
        }
        let best = all[0]
        var ids: [String] = []
        var scores: [String: Int] = [:]
        for x in all where x.rec == best.rec && !ids.contains(x.stub.id) { ids.append(x.stub.id); scores[x.stub.id] = x.score }
        return (best.rec, ids, scores, best.stub.releaseGroup?.id, Set(pool.map(\.id)))
    }

    struct Track: Decodable {
        let position: Int
        let title: String
        let recording: Recording
        let artistCredit: [ArtistCredit]?
        enum CodingKeys: String, CodingKey { case position, title, recording; case artistCredit = "artist-credit" }
    }
    struct Medium: Decodable { let position: Int; let trackCount: Int; let tracks: [Track]?; let format: String?
        enum CodingKeys: String, CodingKey { case position, tracks, format; case trackCount = "track-count" } }
    struct Release: Decodable {
        let id: String
        let title: String
        let date: String?
        let status: String?
        let artistCredit: [ArtistCredit]?
        let releaseGroup: ReleaseGroup?
        let media: [Medium]?
        let genres: [Genre]?
        enum CodingKeys: String, CodingKey { case id, title, date, status, media, genres
            case artistCredit = "artist-credit"; case releaseGroup = "release-group" }
    }
    struct SearchResult: Decodable { let recordings: [Recording]? }

    static func credit(_ c: [ArtistCredit]?) -> String {
        (c ?? []).map { $0.name + ($0.joinphrase ?? "") }.joined()
    }

    private static var cache: [String: Release] = [:]
    private static let lock = NSLock()

    static func release(_ id: String) async throws -> Release {
        lock.lock(); let cached = cache[id]; lock.unlock()
        if let cached { return cached }
        let url = URL.build(base + "release/\(id)", ["inc": "recordings artist-credits release-groups genres media", "fmt": "json"])
        let r = try await HTTP.shared.json(Release.self, url, minInterval: 1.05)
        lock.lock(); cache[id] = r; lock.unlock()
        return r
    }

    private struct Browse: Decodable { let releases: [Release] }

    /// Як у Picard: для знайдених записів беремо ПОВНИЙ список релізів (пошук показує не всі),
    /// і вибираємо групу релізів: офіційний студійний альбом, найраніший перший випуск.
    static func bestReleaseGroup(recordingIDs: [String]) async -> String? {
        var best: (group: String, score: Int, date: String)?
        func stub(_ r: Release) -> ReleaseStub {
            ReleaseStub(id: r.id, title: r.title, status: r.status, date: r.date, releaseGroup: r.releaseGroup,
                        media: r.media?.map { StubMedium(format: $0.format, trackCount: $0.trackCount) })
        }
        for rid in recordingIDs.prefix(3) {
            // Популярні пісні є на сотнях збірок, тож спершу просимо лише офіційні альбоми, кількома сторінками.
            var list: [Release] = []
            for offset in stride(from: 0, to: 300, by: 100) {
                let url = URL.build(base + "release", ["recording": rid, "type": "album", "status": "official",
                                                       "inc": "release-groups media", "limit": "100", "offset": String(offset), "fmt": "json"])
                guard let page = try? await HTTP.shared.json(Browse.self, url, minInterval: 1.05).releases else { break }
                list += page
                if page.count < 100 { break }
            }
            if list.isEmpty {
                let url = URL.build(base + "release", ["recording": rid, "inc": "release-groups media", "limit": "100", "fmt": "json"])
                list = (try? await HTTP.shared.json(Browse.self, url, minInterval: 1.05).releases) ?? []
            }
            for r in list {
                guard let g = r.releaseGroup?.id else { continue }
                let sc = stubScore(stub(r))
                let first = r.releaseGroup?.firstReleaseDate ?? ""
                let d = !first.isEmpty ? first : ((r.date?.isEmpty == false) ? r.date! : "9999")
                if let b = best {
                    let inTier = sc >= b.score - 4, bInTier = b.score >= sc - 4
                    if inTier && bInTier { if d < b.date { best = (g, max(sc, b.score), d) } }
                    else if sc > b.score { best = (g, sc, d) }
                } else { best = (g, sc, d) }
            }
        }
        return best?.group
    }

    /// Найраніше офіційне видання альбому (групи релізів), на якому є ця пісня.
    /// Так «Smooth Criminal» дає оригінальний «Bad» 1987, а не перевидання «Bad 25».
    static func canonicalAlbumTrack(groupID: String, recordingIDs: Set<String>, title: String) async throws -> (Release, TrackTags)? {
        let url = URL.build(base + "release", ["release-group": groupID, "inc": "recordings artist-credits release-groups genres media",
                                               "status": "official", "limit": "50", "fmt": "json"])
        let list = try await HTTP.shared.json(Browse.self, url, minInterval: 1.05).releases
        func date(_ r: Release) -> String { (r.date?.isEmpty == false) ? r.date! : "9999" }
        let sorted = list.sorted { a, b in
            if date(a) != date(b) { return date(a) < date(b) }
            let ta = a.title.count, tb = b.title.count
            return ta < tb
        }
        let tKey = title.normalizedKey
        for rel in sorted {
            for medium in rel.media ?? [] {
                for track in medium.tracks ?? [] where recordingIDs.contains(track.recording.id) || track.title.normalizedKey == tKey || track.recording.title.normalizedKey == tKey {
                    if let t = tags(for: track.recording.id, in: rel) { return (rel, t) }
                }
            }
        }
        return nil
    }

    /// Запис за ID разом з усіма релізами (коли AcoustID не дав список релізів).
    static func recording(_ id: String) async throws -> Recording {
        let url = URL.build(base + "recording/\(id)", ["inc": "releases release-groups artist-credits", "fmt": "json"])
        return try await HTTP.shared.json(Recording.self, url, minInterval: 1.05)
    }

    static func searchRecording(title: String, artist: String) async throws -> [Recording] {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\"", with: "") }
        var q = "recording:\"\(esc(title))\""
        if !artist.isEmpty { q += " AND artist:\"\(esc(artist))\"" }
        let url = URL.build(base + "recording", ["query": q, "fmt": "json", "limit": "100"])
        return try await HTTP.shared.json(SearchResult.self, url, minInterval: 1.05).recordings ?? []
    }

    /// Теги з конкретного релізу для конкретного запису.
    static func tags(for recordingID: String, in release: Release) -> TrackTags? {
        for medium in release.media ?? [] {
            for track in medium.tracks ?? [] where track.recording.id == recordingID {
                var t = TrackTags()
                t.title = track.title
                t.artist = credit(track.artistCredit ?? track.recording.artistCredit)
                // Назва альбому — як у групи релізів (оригінальна), а не як на окремому виданні («BAD», «Bad (Remastered)»).
                let rgTitle = release.releaseGroup?.title ?? ""
                t.album = rgTitle.isEmpty ? release.title : rgTitle
                t.albumArtist = credit(release.artistCredit)
                t.trackNumber = track.position
                t.trackCount = medium.trackCount
                t.discNumber = medium.position
                t.discCount = release.media?.count ?? 1
                let first = release.releaseGroup?.firstReleaseDate ?? ""
                t.year = String((first.isEmpty ? (release.date ?? "") : first).prefix(4))
                let genres = (release.genres?.isEmpty == false ? release.genres : release.releaseGroup?.genres) ?? []
                if let g = genres.sorted(by: { ($0.count ?? 0) > ($1.count ?? 0) }).first { t.genre = g.name.capitalized }
                let various = t.albumArtist.lowercased() == "various artists"
                let isComp = release.releaseGroup?.secondaryTypes?.contains("Compilation") == true
                t.compilation = various || (isComp && t.albumArtist != t.artist)
                return t
            }
        }
        return nil
    }

    /// Чи «гарний» реліз: офіційний альбом, а не бутлег чи сингл.
    static func score(_ r: Release) -> Int {
        var s = 0
        if r.status == "Official" { s += 4 }
        if r.releaseGroup?.primaryType == "Album" { s += 3 }
        if r.releaseGroup?.secondaryTypes?.isEmpty ?? true { s += 1 }
        return s
    }
}

// MARK: - Обкладинки

enum CoverArt {
    /// Шукає велику обкладинку: Cover Art Archive (MusicBrainz), потім iTunes Search.
    static func find(releaseID: String?, releaseGroupID: String?, artist: String, album: String, title: String = "") async -> Data? {
        if let id = releaseID, let d = try? await HTTP.shared.data(URL(string: "https://coverartarchive.org/release/\(id)/front-1200")!), ImageUtil.pixelSize(d) != nil { return d }
        if let id = releaseGroupID, let d = try? await HTTP.shared.data(URL(string: "https://coverartarchive.org/release-group/\(id)/front-1200")!), ImageUtil.pixelSize(d) != nil { return d }
        let plainAlbum = album.replacingOccurrences(of: " - Single", with: "")
        if !album.hasSuffix(" - Single"), let d = await iTunes(artist: artist, album: plainAlbum) { return d }
        if !title.isEmpty, let d = await iTunesSong(artist: artist, title: title) { return d }
        return await iTunes(artist: artist, album: plainAlbum)
    }

    /// Обкладинка альбому, на якому є ця пісня (пошук пісні в iTunes).
    static func iTunesSong(artist: String, title: String) async -> Data? {
        struct R: Decodable { struct Item: Decodable { let artworkUrl100: String?; let trackName: String?; let artistName: String?; let collectionName: String? }; let results: [Item] }
        let clean = title.replacingOccurrences(of: #"\s*\(feat\..*\)$"#, with: "", options: .regularExpression)
        let url = URL.build("https://itunes.apple.com/search", ["term": "\(artist) \(clean)", "entity": "song", "limit": "15"])
        guard let r = try? await HTTP.shared.json(R.self, url, minInterval: 0.5) else { return nil }
        let t = clean.normalizedKey, a = artist.normalizedKey
        let matches = r.results.filter { ($0.trackName ?? "").normalizedKey.hasPrefix(t) && (($0.artistName ?? "").normalizedKey.contains(a) || a.contains(($0.artistName ?? "").normalizedKey)) }
        // Перевага звичайному альбому, а не збірці хітів чи синглу.
        let pick = matches.first { c in
            let n = (c.collectionName ?? "").lowercased()
            return !n.contains("greatest") && !n.contains("best of") && !n.contains("hits") && !n.contains("single") && !n.contains("essential")
        } ?? matches.first
        guard let art = pick?.artworkUrl100, let big = URL(string: art.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")) else { return nil }
        return try? await HTTP.shared.data(big)
    }

    static func iTunes(artist: String, album: String) async -> Data? {
        guard !album.isEmpty else { return nil }
        struct R: Decodable { struct Item: Decodable { let artworkUrl100: String?; let collectionName: String?; let artistName: String? }; let results: [Item] }
        let url = URL.build("https://itunes.apple.com/search", ["term": "\(artist) \(album)", "entity": "album", "limit": "5"])
        guard let r = try? await HTTP.shared.json(R.self, url, minInterval: 0.5) else { return nil }
        let want = album.normalizedKey
        let best = r.results.first { ($0.collectionName ?? "").normalizedKey.contains(want) || want.contains(($0.collectionName ?? "").normalizedKey) }
        guard let art = best?.artworkUrl100, let big = URL(string: art.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")) else { return nil }
        return try? await HTTP.shared.data(big)
    }
}

// MARK: - Тексти пісень

enum Lyrics {
    /// LRCLIB — відкрита база текстів, без ключа.
    static func find(artist: String, title: String, album: String, duration: Double) async -> String? {
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        struct R: Decodable { let plainLyrics: String?; let instrumental: Bool? }
        var q = ["artist_name": artist, "track_name": title]
        if !album.isEmpty { q["album_name"] = album }
        if duration > 0 { q["duration"] = String(Int(duration.rounded())) }
        if let r = try? await HTTP.shared.json(R.self, URL.build("https://lrclib.net/api/get", q), minInterval: 0.2),
           let text = r.plainLyrics, !text.trimmed.isEmpty { return text }
        // Друга спроба без альбому й тривалості.
        if let r = try? await HTTP.shared.json(R.self, URL.build("https://lrclib.net/api/get", ["artist_name": artist, "track_name": title]), minInterval: 0.2),
           let text = r.plainLyrics, !text.trimmed.isEmpty { return text }
        // Пошук: беремо варіант того ж виконавця з найближчою тривалістю.
        struct S: Decodable { let trackName: String?; let artistName: String?; let duration: Double?; let plainLyrics: String?; let instrumental: Bool? }
        let plain = title.replacingOccurrences(of: #"\s*\(feat\..*\)$"#, with: "", options: .regularExpression)
        for q in [["track_name": plain, "artist_name": artist], ["q": "\(artist) \(plain)"]] {
            guard let list = try? await HTTP.shared.json([S].self, URL.build("https://lrclib.net/api/search", q), minInterval: 0.2) else { continue }
            let a = artist.normalizedKey, t = plain.normalizedKey
            let good = list.filter { s in
                guard let l = s.plainLyrics, !l.trimmed.isEmpty else { return false }
                let sa = (s.artistName ?? "").normalizedKey, st = (s.trackName ?? "").normalizedKey
                return (sa.contains(a) || a.contains(sa)) && (st.hasPrefix(t) || t.hasPrefix(st))
            }
            let best = good.min { x, y in abs((x.duration ?? 0) - duration) < abs((y.duration ?? 0) - duration) }
            if let text = best?.plainLyrics { return text }
        }
        return nil
    }
}
