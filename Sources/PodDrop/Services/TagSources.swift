import Foundation

/// Джерела тегів (як у Mp3tag): шукаємо видання альбому в кількох базах і даємо вибрати, яким заповнити теги.

struct CandidateTrack: Hashable {
    var title: String
    var artist: String
    var number: Int
    var disc: Int
    var duration: Double
}

struct ReleaseCandidate: Identifiable, Hashable {
    enum Source: String { case musicBrainz = "MusicBrainz", iTunes = "Apple Music", discogs = "Discogs" }
    var id: String { source.rawValue + ":" + sourceID }
    var source: Source
    var sourceID: String
    var album: String
    var artist: String
    var year: String
    var type: String
    var trackCount: Int
    var coverURL: URL?
    var bigCoverURL: URL?
    var genre: String = ""
    var isCompilation = false
    var score: Int = 0          // наскільки схоже на оригінальний студійний альбом
}

/// Трек, якому шукаємо теги (з вікна імпорту або з редактора).
struct TagTarget: Identifiable {
    var id: String
    var tags: TrackTags
    var duration: Double
}

enum TagSources {
    static var discogsToken: String { Pref.d.string(forKey: Pref.discogsToken)?.trimmed ?? "" }

    // MARK: - Пошук

    static func search(artist: String, album: String, title: String) async -> [ReleaseCandidate] {
        async let mb = searchMusicBrainz(artist: artist, album: album, title: title)
        async let it = searchITunes(artist: artist, album: album, title: title)
        async let dc = searchDiscogs(artist: artist, album: album, title: title)
        let all = await mb + it + dc
        // Найкращі першими: оригінальні студійні альбоми, далі за роком.
        return all.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            let ya = a.year.isEmpty ? "9999" : a.year, yb = b.year.isEmpty ? "9999" : b.year
            return ya < yb
        }
    }

    static func searchMusicBrainz(artist: String, album: String, title: String) async -> [ReleaseCandidate] {
        struct R: Decodable {
            struct Rel: Decodable {
                let id: String; let title: String; let date: String?; let status: String?
                let artistCredit: [MusicBrainz.ArtistCredit]?
                let releaseGroup: MusicBrainz.ReleaseGroup?
                let trackCount: Int?
                let media: [MusicBrainz.StubMedium]?
                enum CodingKeys: String, CodingKey { case id, title, date, status, media
                    case artistCredit = "artist-credit"; case releaseGroup = "release-group"; case trackCount = "track-count" }
            }
            let releases: [Rel]?
        }
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\"", with: "") }
        var queries: [String] = []
        if !album.trimmed.isEmpty {
            var q = "release:\"\(esc(album))\""
            if !artist.trimmed.isEmpty { q += " AND artist:\"\(esc(artist))\"" }
            queries.append(q)
        }
        var out: [ReleaseCandidate] = []
        for q in queries {
            let url = URL.build(MusicBrainz.base + "release", ["query": q, "fmt": "json", "limit": "25"])
            guard let r = try? await HTTP.shared.json(R.self, url, minInterval: 1.05) else { continue }
            for rel in r.releases ?? [] {
                out.append(mbCandidate(id: rel.id, title: rel.title, date: rel.date, status: rel.status, credit: rel.artistCredit,
                                       group: rel.releaseGroup, trackCount: rel.trackCount ?? rel.media?.reduce(0) { $0 + ($1.trackCount ?? 0) } ?? 0,
                                       media: rel.media))
            }
        }
        // Немає альбому — шукаємо за піснею і беремо релізи, на яких вона є.
        if out.isEmpty, !title.trimmed.isEmpty, !artist.trimmed.isEmpty,
           let recs = try? await MusicBrainz.searchRecording(title: title, artist: artist) {
            let tKey = title.normalizedKey
            for rec in recs where rec.title.normalizedKey == tKey {
                for st in rec.releases ?? [] where !out.contains(where: { $0.sourceID == st.id }) {
                    out.append(mbCandidate(id: st.id, title: st.title ?? "", date: st.date, status: st.status, credit: rec.artistCredit,
                                           group: st.releaseGroup, trackCount: st.media?.reduce(0) { $0 + ($1.trackCount ?? 0) } ?? 0, media: st.media))
                }
            }
        }
        return Array(out.prefix(40))
    }

    static func mbCandidate(id: String, title: String, date: String?, status: String?, credit: [MusicBrainz.ArtistCredit]?,
                            group: MusicBrainz.ReleaseGroup?, trackCount: Int, media: [MusicBrainz.StubMedium]?) -> ReleaseCandidate {
        let stub = MusicBrainz.ReleaseStub(id: id, title: title, status: status, date: date, releaseGroup: group, media: media)
        var type = group?.primaryType ?? ""
        if let sec = group?.secondaryTypes, !sec.isEmpty { type += (type.isEmpty ? "" : ", ") + sec.joined(separator: ", ") }
        let formats = (media ?? []).compactMap(\.format)
        if !formats.isEmpty { type += " · " + Array(Set(formats)).sorted().joined(separator: "+") }
        let artistName = MusicBrainz.credit(credit)
        return ReleaseCandidate(source: .musicBrainz, sourceID: id, album: title, artist: artistName, year: String((date ?? "").prefix(4)),
                                type: type, trackCount: trackCount,
                                coverURL: URL(string: "https://coverartarchive.org/release/\(id)/front-250"),
                                bigCoverURL: URL(string: "https://coverartarchive.org/release/\(id)/front-1200"),
                                isCompilation: artistName.lowercased() == "various artists",
                                score: MusicBrainz.stubScore(stub))
    }

    static func searchITunes(artist: String, album: String, title: String) async -> [ReleaseCandidate] {
        struct R: Decodable {
            struct I: Decodable {
                let collectionId: Int?; let collectionName: String?; let artistName: String?; let releaseDate: String?
                let trackCount: Int?; let artworkUrl100: String?; let primaryGenreName: String?; let collectionType: String?
            }
            let results: [I]
        }
        // Ім'я, псевдоніми (Ye ↔ Kanye West), далі назва альбому без виконавця і без позначок видання.
        let what = album.isEmpty ? title : album
        var terms = Catalogs.aliases(of: artist).map { [$0, what].filter { !$0.trimmed.isEmpty }.joined(separator: " ") }
        let plain = Catalogs.Apple.baseAlbumText(what)
        if !plain.isEmpty { terms.append(plain); terms += Catalogs.aliases(of: artist).map { "\($0) \(plain)" } }
        var results: [R.I] = []
        var seen = Set<Int>()
        for term in terms where results.count < 5 && !term.trimmed.isEmpty {
            let url = URL.build("https://itunes.apple.com/search", ["term": term, "entity": "album", "limit": "25"])
            guard let r = try? await HTTP.shared.json(R.self, url, minInterval: 0.5) else { continue }
            for i in r.results where i.collectionId.map({ seen.insert($0).inserted }) ?? false {
                if artist.isEmpty || Catalogs.artistMatches(i.artistName ?? "", artist) || plain.isEmpty
                    || Catalogs.baseAlbum(i.collectionName ?? "") == Catalogs.baseAlbum(what) { results.append(i) }
            }
        }
        return results.compactMap { i in
            guard let id = i.collectionId, let name = i.collectionName else { return nil }
            let art = i.artworkUrl100
            let lower = name.lowercased()
            var score = 30   // Apple Music — головне джерело (як просив Ð²Ð»Ð°ÑÐ½Ð¸Ðº)
            if lower.contains("single") || lower.hasSuffix(" - ep") { score -= 20 }
            if lower.contains("deluxe") || lower.contains("remaster") || lower.contains("edition") { score -= 3 }
            if lower.contains("greatest") || lower.contains("best of") || lower.contains("hits") { score -= 10 }
            return ReleaseCandidate(source: .iTunes, sourceID: String(id), album: name, artist: i.artistName ?? "",
                                    year: String((i.releaseDate ?? "").prefix(4)), type: i.collectionType ?? "Album",
                                    trackCount: i.trackCount ?? 0,
                                    coverURL: art.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "250x250bb")) },
                                    bigCoverURL: art.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")) },
                                    genre: i.primaryGenreName ?? "", score: score)
        }
    }

    static func searchDiscogs(artist: String, album: String, title: String) async -> [ReleaseCandidate] {
        let token = discogsToken
        guard !token.isEmpty else { return [] }
        struct R: Decodable {
            struct I: Decodable { let id: Int; let title: String?; let year: String?; let thumb: String?; let cover_image: String?; let format: [String]?; let genre: [String]?; let style: [String]? }
            let results: [I]
        }
        var q = ["type": "release", "per_page": "15", "token": token]
        if !artist.isEmpty { q["artist"] = artist }
        if !album.isEmpty { q["release_title"] = album } else if !title.isEmpty { q["track"] = title }
        guard let r = try? await HTTP.shared.json(R.self, URL.build("https://api.discogs.com/database/search", q), minInterval: 1.1) else { return [] }
        return r.results.map { i in
            let parts = (i.title ?? "").components(separatedBy: " - ")
            let a = parts.count > 1 ? parts[0] : artist
            let al = parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : (i.title ?? "")
            let fmt = (i.format ?? []).joined(separator: ", ")
            var score = 14
            if fmt.contains("Album") { score += 6 }
            if fmt.contains("Compilation") || fmt.contains("Single") || fmt.contains("Unofficial") { score -= 12 }
            return ReleaseCandidate(source: .discogs, sourceID: String(i.id), album: al, artist: a, year: i.year ?? "", type: fmt,
                                    trackCount: 0, coverURL: (i.thumb).flatMap(URL.init(string:)),
                                    bigCoverURL: (i.cover_image).flatMap(URL.init(string:)), genre: i.genre?.first ?? "", score: score)
        }
    }

    // MARK: - Треки вибраного видання

    static func tracks(for c: ReleaseCandidate) async throws -> [CandidateTrack] {
        switch c.source {
        case .musicBrainz:
            let rel = try await MusicBrainz.release(c.sourceID)
            var out: [CandidateTrack] = []
            for m in rel.media ?? [] {
                for t in m.tracks ?? [] {
                    out.append(CandidateTrack(title: t.title, artist: MusicBrainz.credit(t.artistCredit ?? t.recording.artistCredit),
                                              number: t.position, disc: m.position, duration: Double(t.recording.length ?? 0) / 1000))
                }
            }
            return out
        case .iTunes:
            struct R: Decodable { struct I: Decodable { let wrapperType: String?; let trackName: String?; let artistName: String?; let trackNumber: Int?; let discNumber: Int?; let trackTimeMillis: Int? }; let results: [I] }
            let r = try await HTTP.shared.json(R.self, URL.build("https://itunes.apple.com/lookup", ["id": c.sourceID, "entity": "song"]), minInterval: 0.5)
            return r.results.filter { $0.wrapperType == "track" }.map {
                CandidateTrack(title: $0.trackName ?? "", artist: $0.artistName ?? "", number: $0.trackNumber ?? 0,
                               disc: $0.discNumber ?? 1, duration: Double($0.trackTimeMillis ?? 0) / 1000)
            }
        case .discogs:
            struct R: Decodable { struct T: Decodable { let position: String?; let title: String?; let duration: String?; let type_: String? }; let tracklist: [T] }
            let r = try await HTTP.shared.json(R.self, URL.build("https://api.discogs.com/releases/\(c.sourceID)", ["token": discogsToken]), minInterval: 1.1)
            var n = 0
            return r.tracklist.filter { ($0.type_ ?? "track") == "track" }.map { t in
                n += 1
                let parts = (t.duration ?? "").split(separator: ":").compactMap { Double($0) }
                let dur = parts.count == 2 ? parts[0] * 60 + parts[1] : 0
                let pos = t.position ?? ""
                let disc = pos.contains("-") ? Int(pos.split(separator: "-")[0]) ?? 1 : 1
                return CandidateTrack(title: t.title ?? "", artist: c.artist, number: n, disc: disc, duration: dur)
            }
        }
    }

    /// Зіставляє треки користувача з треками видання: за назвою, потім за тривалістю, потім за номером.
    static func match(_ targets: [TagTarget], to tracks: [CandidateTrack]) -> [String: CandidateTrack] {
        var result: [String: CandidateTrack] = [:]
        var used = Set<Int>()
        for t in targets {
            let key = t.tags.title.normalizedKey
            if let i = tracks.indices.first(where: { !used.contains($0) && !key.isEmpty && tracks[$0].title.normalizedKey == key }) {
                result[t.id] = tracks[i]; used.insert(i)
            }
        }
        for t in targets where result[t.id] == nil {
            let key = t.tags.title.normalizedKey
            if let i = tracks.indices.first(where: { !used.contains($0) && !key.isEmpty &&
                (tracks[$0].title.normalizedKey.hasPrefix(key) || key.hasPrefix(tracks[$0].title.normalizedKey)) }) {
                result[t.id] = tracks[i]; used.insert(i)
            }
        }
        for t in targets where result[t.id] == nil && t.duration > 0 {
            let best = tracks.indices.filter { !used.contains($0) && tracks[$0].duration > 0 }
                .min { abs(tracks[$0].duration - t.duration) < abs(tracks[$1].duration - t.duration) }
            if let i = best, abs(tracks[i].duration - t.duration) <= 4 { result[t.id] = tracks[i]; used.insert(i) }
        }
        for t in targets where result[t.id] == nil && t.tags.trackNumber > 0 {
            if let i = tracks.indices.first(where: { !used.contains($0) && tracks[$0].number == t.tags.trackNumber && (t.tags.discNumber == 0 || tracks[$0].disc == t.tags.discNumber) }) {
                result[t.id] = tracks[i]; used.insert(i)
            }
        }
        return result
    }

    /// Нові теги для треку з вибраного видання.
    static func apply(_ c: ReleaseCandidate, track: CandidateTrack, all: [CandidateTrack], to old: TrackTags) -> TrackTags {
        var t = old
        t.title = track.title
        t.artist = track.artist.isEmpty ? c.artist : track.artist
        t.album = c.album
        t.albumArtist = c.artist
        t.year = c.year
        if !c.genre.isEmpty { t.genre = c.genre }
        t.trackNumber = track.number
        t.trackCount = all.filter { $0.disc == track.disc }.count
        t.discNumber = track.disc
        t.discCount = Set(all.map(\.disc)).count
        t.compilation = c.isCompilation
        return TagPolisher.polish(t, kind: .music)
    }
}
