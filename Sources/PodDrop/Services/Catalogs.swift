import Foundation

/// Альбом із каталогу (Apple Music чи Deezer): дані видання і список треків у правильному порядку.
struct CatalogAlbum {
    struct Track {
        var title: String
        var artist: String
        var number: Int
        var disc: Int
        var duration: Double   // секунди
    }
    var source: String          // «Apple Music», «Deezer»
    var title: String
    var artist: String
    var year: String
    var genre: String
    var trackCount: Int
    var discCount: Int
    var coverURL: URL?
    var tracks: [Track]

    func trackCount(onDisc d: Int) -> Int { tracks.filter { $0.disc == d }.count }
}

/// Пошук альбому в каталогах. Головне джерело — Apple Music (як просив Ð²Ð»Ð°ÑÐ½Ð¸Ðº: «все за каталогом Apple»),
/// запасне — Deezer. Обидва безкоштовні й без ключа.
enum Catalogs {
    /// «AC/DC Back in Black» без роздільника: шукаємо в Apple альбом, у якого виконавець і назва разом дають цей текст.
    static func splitArtistAlbum(_ text: String) async -> (artist: String, album: String)? {
        struct R: Decodable { let results: [I] }
        struct I: Decodable { let artistName: String?; let collectionName: String? }
        let want = text.normalizedKey
        guard want.count >= 4 else { return nil }
        for country in ["us", "ua"] {
            let u = URL.build("https://itunes.apple.com/search", ["term": text, "entity": "album", "limit": "25", "country": country])
            guard let r = try? await HTTP.shared.json(R.self, u, minInterval: 0.4) else { continue }
            for x in r.results {
                let a = x.artistName ?? "", c = x.collectionName ?? ""
                let ak = a.normalizedKey, ck = baseAlbum(c).normalizedKey
                guard !ak.isEmpty, !ck.isEmpty, want.contains(ak), want.contains(ck) else { continue }
                // Назва альбому — те, що в тексті після виконавця (зберігаємо написання з папки).
                let rest = text.range(of: a, options: [.caseInsensitive, .diacriticInsensitive]).map { String(text[$0.upperBound...]) } ?? c
                let album = TagCleaner.tidyPart(rest).isEmpty ? c : TagCleaner.tidyPart(rest)
                return (a, album)
            }
        }
        return nil
    }

    /// Дві назви — про одне (без регістру, знаків і артиклів; одна може містити іншу).
    static func similar(_ a: String, _ b: String) -> Bool {
        let x = a.normalizedKey, y = b.normalizedKey
        guard !x.isEmpty, !y.isEmpty else { return false }
        return x == y || x.contains(y) || y.contains(x)
    }

    /// Найкращий альбом для групи треків: збіг виконавця й назви, а при кількох виданнях —
    /// те, де найбільше треків цієї групи збігається за назвою і тривалістю.
    static func findAlbum(artist: String, album: String, items: [(title: String, duration: Double)]) async -> CatalogAlbum? {
        if let a = await Apple.findAlbum(artist: artist, album: album, items: items) { return a }
        if let d = await Deezer.findAlbum(artist: artist, album: album, items: items) { return d }
        return nil
    }

    // MARK: - Зіставлення

    static func baseTitle(_ s: String) -> String {
        var x = s.replacingOccurrences(of: #"(?i)\s*[\(\[]\s*(feat\.?|ft\.?|featuring|with)\s[^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        x = x.replacingOccurrences(of: #"(?i)\s+(feat\.?|ft\.?|featuring)\s.*$"#, with: "", options: .regularExpression)
        return x.normalizedKey
    }

    /// Номер треку каталогу для кожного файлу (або nil). Спершу назва, потім тривалість.
    static func match(_ items: [(title: String, duration: Double)], to album: CatalogAlbum) -> [Int?] {
        var used = Set<Int>()
        var out: [Int?] = Array(repeating: nil, count: items.count)
        // 1. Назва збігається (без фітів) і тривалість близька.
        for (i, it) in items.enumerated() {
            let t = baseTitle(it.title)
            guard !t.isEmpty else { continue }
            let cands = album.tracks.indices.filter { !used.contains($0) && baseTitle(album.tracks[$0].title) == t }
            let best = cands.min { abs(album.tracks[$0].duration - it.duration) < abs(album.tracks[$1].duration - it.duration) }
            if let b = best, it.duration <= 0 || album.tracks[b].duration <= 0 || abs(album.tracks[b].duration - it.duration) < 15 {
                out[i] = b; used.insert(b)
            }
        }
        // 2. Назва починається однаково (скорочені назви файлів).
        for (i, it) in items.enumerated() where out[i] == nil {
            let t = baseTitle(it.title)
            guard t.count >= 4 else { continue }
            if let b = album.tracks.indices.first(where: { !used.contains($0) && {
                let c = baseTitle(album.tracks[$0].title)
                return c.hasPrefix(t) || t.hasPrefix(c)
            }($0) && abs(album.tracks[$0].duration - it.duration) < 6 }) {
                out[i] = b; used.insert(b)
            }
        }
        // 3. Лише тривалість (±2 с), якщо назва зовсім інша (наприклад, «Track 03»).
        for (i, it) in items.enumerated() where out[i] == nil && it.duration > 0 {
            let cands = album.tracks.indices.filter { !used.contains($0) && abs(album.tracks[$0].duration - it.duration) < 2 }
            if cands.count == 1 { out[i] = cands[0]; used.insert(cands[0]) }
        }
        return out
    }

    /// Оцінка видання: скільки файлів групи на ньому знайшлося, і наскільки збігається кількість треків.
    static func score(_ album: CatalogAlbum, items: [(title: String, duration: Double)], wantAlbum: String) -> Int {
        let matched = match(items, to: album).compactMap { $0 }.count
        var s = matched * 100
        if album.title.normalizedKey == wantAlbum.normalizedKey { s += 60 }
        else if baseAlbum(album.title) == baseAlbum(wantAlbum) { s += 30 }
        if album.tracks.count == items.count { s += 25 }
        s -= abs(album.tracks.count - items.count)
        return s
    }

    /// Назва альбому без позначок видання: «Bully (Deluxe)» → «bully».
    static func baseAlbum(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?i)\s*[\(\[][^\)\]]*(deluxe|edition|version|remaster|expanded|bonus|anniversary)[^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+-\s+(single|ep|deluxe.*|.*edition|remaster.*)$"#, with: "", options: .regularExpression)
            .normalizedKey
    }

    static let aliasGroups: [[String]] = [["Kanye West", "Ye"], ["JAY-Z", "Shawn Carter"], ["The Carters", "Beyoncé & JAY-Z"], ["Тіна Кароль", "Tina Karol"], ["Океан Ельзи", "Okean Elzy"]]

    /// Ім'я та його відомі псевдоніми (для пошуку в каталогах).
    static func aliases(of name: String) -> [String] {
        let k = name.normalizedKey
        if let g = aliasGroups.first(where: { $0.contains { $0.normalizedKey == k } }) {
            return [name] + g.filter { $0.normalizedKey != k }
        }
        return [name]
    }

    static func artistMatches(_ a: String, _ b: String) -> Bool {
        let x = a.normalizedKey, y = b.normalizedKey
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x == y || x.hasPrefix(y) || y.hasPrefix(x) { return true }
        // Відомі псевдоніми: Ye = Kanye West.
        return aliasGroups.contains { g in g.contains { $0.normalizedKey == x } && g.contains { $0.normalizedKey == y } }
    }

    // MARK: - Apple Music (iTunes Search API)

    enum Apple {
        struct Item: Decodable {
            let wrapperType: String?
            let kind: String?
            let collectionId: Int?
            let collectionName: String?
            let collectionCensoredName: String?
            let artistName: String?
            let collectionArtistName: String?
            let trackName: String?
            let trackNumber: Int?
            let trackCount: Int?
            let discNumber: Int?
            let discCount: Int?
            let trackTimeMillis: Int?
            let releaseDate: String?
            let primaryGenreName: String?
            let artworkUrl100: String?
            let collectionType: String?
        }
        struct R: Decodable { let results: [Item] }

        static func findAlbum(artist: String, album: String, items: [(title: String, duration: Double)]) async -> CatalogAlbum? {
            guard !artist.isEmpty || !album.isEmpty else { return nil }
            var collections: [Item] = []
            // Пошук альбомів у Apple не завжди показує нові видання (BULLY 2026 знаходиться лише через пісні),
            // тому шукаємо і альбоми, і пісні, а альбоми беремо з пісень.
            func keep(_ c: Item) -> Bool {
                guard c.collectionId != nil else { return false }
                let ca = c.collectionArtistName ?? c.artistName ?? ""
                return artist.isEmpty || Catalogs.artistMatches(ca, artist)
                    || Catalogs.artistMatches(TagPolisher.splitArtist(ca, known: [], albumArtist: "").main, artist)
            }
            for country in ["us", "ua"] {
                var terms = Catalogs.aliases(of: artist).map { [$0, baseAlbumText(album)].filter { !$0.isEmpty }.joined(separator: " ") }
                if let first = items.first(where: { !$0.title.isEmpty }) {
                    terms += Catalogs.aliases(of: artist).map { "\($0) \(Catalogs.Apple.plainTitle(first.title))" }
                }
                if !album.isEmpty { terms.append(baseAlbumText(album)) }
                var seenTerms = Set<String>()
                for term in terms where !term.trimmed.isEmpty && seenTerms.insert(term.normalizedKey).inserted {
                    for entity in ["album", "song"] {
                        let url = URL.build("https://itunes.apple.com/search", ["term": term, "entity": entity, "limit": "50", "country": country])
                        if let r = try? await HTTP.shared.json(R.self, url, minInterval: 0.4) { collections += r.results.filter(keep) }
                    }
                    if collections.contains(where: { Catalogs.baseAlbum($0.collectionName ?? "") == Catalogs.baseAlbum(album) }) { break }
                }
                if !collections.isEmpty { break }
            }
            var seen = Set<Int>()
            let ids = collections.compactMap(\.collectionId).filter { seen.insert($0).inserted }
            // Альбоми з тією ж назвою (будь-яке видання) — першими; не більше 6 запитів.
            let want = Catalogs.baseAlbum(album)
            let ordered = ids.sorted { a, b in
                let na = collections.first { $0.collectionId == a }?.collectionName ?? ""
                let nb = collections.first { $0.collectionId == b }?.collectionName ?? ""
                return (Catalogs.baseAlbum(na) == want ? 0 : 1, na.count) < (Catalogs.baseAlbum(nb) == want ? 0 : 1, nb.count)
            }
            var best: (CatalogAlbum, Int)?
            for id in ordered.prefix(8) {
                guard let a = await lookup(id) else { continue }
                let s = Catalogs.score(a, items: items, wantAlbum: album)
                if s > (best?.1 ?? Int.min) { best = (a, s) }
            }
            // Потрібен хоч один збіг треку або точна назва альбому, інакше це не той альбом.
            guard let b = best, b.1 >= 100 || (!album.isEmpty && Catalogs.baseAlbum(b.0.title) == want) else { return nil }
            return b.0
        }

        static func plainTitle(_ s: String) -> String {
            s.replacingOccurrences(of: #"(?i)\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression).trimmed
        }

        static func baseAlbumText(_ s: String) -> String {
            s.replacingOccurrences(of: #"(?i)\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)\s+-\s+(single|ep)$"#, with: "", options: .regularExpression).trimmed
        }

        static func lookup(_ id: Int) async -> CatalogAlbum? {
            for country in ["us", "ua"] {
                let url = URL.build("https://itunes.apple.com/lookup", ["id": String(id), "entity": "song", "limit": "200", "country": country])
                guard let r = try? await HTTP.shared.json(R.self, url, minInterval: 0.4),
                      let c = r.results.first(where: { $0.wrapperType == "collection" }) else { continue }
                let tracks = r.results.filter { $0.wrapperType == "track" && ($0.kind ?? "song") == "song" }
                    .map { CatalogAlbum.Track(title: $0.trackName ?? "", artist: $0.artistName ?? "", number: $0.trackNumber ?? 0,
                                              disc: max($0.discNumber ?? 1, 1), duration: Double($0.trackTimeMillis ?? 0) / 1000) }
                    .sorted { ($0.disc, $0.number) < ($1.disc, $1.number) }
                guard !tracks.isEmpty else { continue }
                let art = c.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "1400x1400bb")) }
                return CatalogAlbum(source: "Apple Music", title: c.collectionName ?? "", artist: c.artistName ?? "",
                                    year: String((c.releaseDate ?? "").prefix(4)), genre: c.primaryGenreName ?? "",
                                    trackCount: c.trackCount ?? tracks.count, discCount: tracks.map(\.disc).max() ?? 1,
                                    coverURL: art, tracks: tracks)
            }
            return nil
        }
    }

    // MARK: - Deezer (запасний каталог)

    enum Deezer {
        struct Search: Decodable { struct A: Decodable { let id: Int; let title: String; let artist: Artist? }; let data: [A]? }
        struct Artist: Decodable { let name: String }
        struct Album: Decodable {
            let title: String
            let artist: Artist?
            let release_date: String?
            let cover_xl: String?
            let nb_tracks: Int?
            let genres: Genres?
            struct Genres: Decodable { let data: [G]?; struct G: Decodable { let name: String } }
        }
        struct Tracks: Decodable {
            struct T: Decodable { let title: String; let duration: Int?; let track_position: Int?; let disk_number: Int?; let artist: Artist?; let contributors: [Artist]? }
            let data: [T]?
            let next: String?
        }

        static func findAlbum(artist: String, album: String, items: [(title: String, duration: Double)]) async -> CatalogAlbum? {
            guard !album.isEmpty else { return nil }
            let q = "artist:\"\(artist)\" album:\"\(Apple.baseAlbumText(album))\""
            guard let r = try? await HTTP.shared.json(Search.self, URL.build("https://api.deezer.com/search/album", ["q": q, "limit": "10"]), minInterval: 0.3),
                  let list = r.data else { return nil }
            var best: (CatalogAlbum, Int)?
            for a in list.prefix(4) where artist.isEmpty || Catalogs.artistMatches(a.artist?.name ?? "", artist) {
                guard let full = await fetchAlbum(a.id) else { continue }
                let s = Catalogs.score(full, items: items, wantAlbum: album)
                if s > (best?.1 ?? Int.min) { best = (full, s) }
            }
            guard let b = best, b.1 >= 100 || Catalogs.baseAlbum(b.0.title) == Catalogs.baseAlbum(album) else { return nil }
            return b.0
        }

        static func fetchAlbum(_ id: Int) async -> CatalogAlbum? {
            guard let a = try? await HTTP.shared.json(Album.self, URL(string: "https://api.deezer.com/album/\(id)")!, minInterval: 0.3) else { return nil }
            var tracks: [CatalogAlbum.Track] = []
            var next: URL? = URL(string: "https://api.deezer.com/album/\(id)/tracks?limit=100")
            while let u = next, tracks.count < 300 {
                guard let t = try? await HTTP.shared.json(Tracks.self, u, minInterval: 0.3) else { break }
                for x in t.data ?? [] {
                    let names = (x.contributors?.map(\.name) ?? []).filter { !$0.isEmpty }
                    let artistText = names.count > 1 ? TagPolisher.guestsText(names) : (x.artist?.name ?? "")
                    tracks.append(.init(title: x.title, artist: artistText, number: x.track_position ?? 0, disc: max(x.disk_number ?? 1, 1), duration: Double(x.duration ?? 0)))
                }
                next = t.next.flatMap(URL.init(string:))
            }
            guard !tracks.isEmpty else { return nil }
            tracks.sort { ($0.disc, $0.number) < ($1.disc, $1.number) }
            return CatalogAlbum(source: "Deezer", title: a.title, artist: a.artist?.name ?? "", year: String((a.release_date ?? "").prefix(4)),
                                genre: a.genres?.data?.first?.name ?? "", trackCount: a.nb_tracks ?? tracks.count,
                                discCount: tracks.map(\.disc).max() ?? 1, coverURL: a.cover_xl.flatMap(URL.init(string:)), tracks: tracks)
        }
    }
}

/// Пошук випуску подкасту в Apple Podcasts (iTunes Search API, без ключа).
enum ApplePodcasts {
    struct Episode { var title: String; var show: String; var author: String; var date: String; var summary: String; var genre: String; var artwork: URL? }

    private struct R: Decodable { let results: [E] }
    private struct E: Decodable {
        let trackName: String?
        let collectionName: String?
        let artistName: String?
        let releaseDate: String?
        let description: String?
        let shortDescription: String?
        let artworkUrl600: String?
        let artworkUrl160: String?
        let genres: [G]?
        let primaryGenreName: String?
    }
    private struct G: Decodable {
        let name: String?
        init(from decoder: Decoder) throws {
            // У випусках жанри приходять як об'єкти {name, id}, у шоу — як рядки.
            if let c = try? decoder.singleValueContainer(), let s = try? c.decode(String.self) { name = s; return }
            let k = try decoder.container(keyedBy: CodingKeys.self)
            name = try k.decodeIfPresent(String.self, forKey: .name)
        }
        enum CodingKeys: String, CodingKey { case name }
    }

    static func findEpisode(title: String, show: String) async -> Episode? {
        let t = title.trimmed
        guard t.count >= 3 else { return nil }
        let want = t.normalizedKey
        let terms = show.trimmed.isEmpty ? [t] : ["\(show) \(t)", t]
        for term in terms {
            for country in ["ua", "us"] {
                let u = URL.build("https://itunes.apple.com/search", ["media": "podcast", "entity": "podcastEpisode", "limit": "25", "country": country, "term": term])
                guard let r = try? await HTTP.shared.json(R.self, u, minInterval: 0.4) else { continue }
                let best = r.results.first { e in
                    let n = (e.trackName ?? "").normalizedKey
                    guard !n.isEmpty else { return false }
                    let showOK = show.trimmed.isEmpty || Catalogs.similar((e.collectionName ?? ""), show)
                    return showOK && (n == want || (min(n.count, want.count) >= 8 && (n.contains(want) || want.contains(n))))
                }
                if let e = best { return episode(e) }
            }
        }
        return nil
    }

    private static func episode(_ e: E) -> Episode {
        let date = String((e.releaseDate ?? "").prefix(10))
        var text = e.description ?? e.shortDescription ?? ""
        text = text.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").trimmed
        let art = (e.artworkUrl600 ?? e.artworkUrl160).flatMap { URL(string: $0.replacingOccurrences(of: "160x160", with: "600x600")) }
        return Episode(title: e.trackName ?? "", show: e.collectionName ?? "", author: e.artistName ?? "", date: date,
                       summary: text, genre: e.genres?.compactMap(\.name).first(where: { $0 != "Podcasts" }) ?? e.primaryGenreName ?? "", artwork: art)
    }
}
