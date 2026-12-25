import Foundation

/// Автоматична шліфовка тегів, щоб на iPod усе було однаково і списки не множились:
/// - знаки: однакові апострофи, лапки, дефіси, пробіли, без невидимих символів;
/// - фіти: «Kanye West feat. X», «Kanye West & X», «Kanye West x X» → виконавець «Kanye West», назва «… (feat. X)»;
/// - однакове написання виконавців, альбомів і жанрів по всій бібліотеці (KANYE WEST / Kanye West → одне).
enum TagPolisher {
    // MARK: - Знаки

    static func normalizeChars(_ s: String) -> String {
        if s.isEmpty { return s }
        var out = String.UnicodeScalarView()
        for u in s.precomposedStringWithCanonicalMapping.unicodeScalars {
            switch u.value {
            case 0x2010, 0x2011, 0x2012, 0x2212, 0x00AD:          // різні дефіси, мінус, м'який перенос
                if u.value != 0x00AD { out.append("-") }
            case 0x2018, 0x2019, 0x201B, 0x02BC, 0x2032, 0x0060, 0x00B4: // ’ ‘ ‛ ʼ ′ ` ´
                out.append("'")
            case 0x201C, 0x201D, 0x201F, 0x2033:                  // “ ” ‟ ″ (а «» — як є, це українські лапки)
                out.append("\"")
            case 0x2026:
                out.append(contentsOf: "...".unicodeScalars)
            case 0x00A0, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: // нерозривні та «тонкі» пробіли
                out.append(" ")
            case 0x200B...0x200D, 0x2060, 0xFEFF, 0x200E, 0x200F:  // невидимі символи
                continue
            case 0x00...0x1F, 0x7F:                                // керівні
                out.append(" ")
            default:
                out.append(u)
            }
        }
        var x = String(out)
        x = x.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        x = x.replacingOccurrences(of: #"\(\s+"#, with: "(", options: .regularExpression)
        x = x.replacingOccurrences(of: #"\s+\)"#, with: ")", options: .regularExpression)
        x = x.replacingOccurrences(of: #"\[\s+"#, with: "[", options: .regularExpression)
        x = x.replacingOccurrences(of: #"\s+\]"#, with: "]", options: .regularExpression)
        x = x.replacingOccurrences(of: #"\s*\(\s*\)|\s*\[\s*\]"#, with: "", options: .regularExpression)
        x = x.replacingOccurrences(of: #"\s+([,;:!?])"#, with: "$1", options: .regularExpression)
        return x.trimmed
    }

    // MARK: - Фіти

    /// Завжди означають гостя: feat., ft., featuring.
    static let strongFeat = #"(?i)\s*[\(\[]?\s*(?:feat\.?|ft\.?|featuring)\s+"#
    /// Роздільники гостей. Правило Ð²Ð»Ð°ÑÐ½Ð¸Ðº: у виконавці лишається тільки головний, усі гості йдуть у назву «(feat. …)».
    static let weakSeparators = [" & ", " x ", " X ", " × ", " with ", " With ", " vs. ", " vs ", " Vs. ", ", ", " + ", "; ", ";", " / "]

    /// Відомі гурти й дуети, у назві яких є «&», «,» чи «and» — їх не ділимо.
    static let bandNames: Set<String> = [
        "simon & garfunkel", "earth, wind & fire", "crosby, stills, nash & young", "crosby, stills & nash",
        "hall & oates", "daryl hall & john oates", "brooks & dunn", "florence + the machine", "mumford & sons",
        "belle & sebastian", "sly & the family stone", "kc & the sunshine band", "echo & the bunnymen",
        "years & years", "chase & status", "macklemore & ryan lewis", "peter, paul & mary", "emerson, lake & palmer",
        "blood, sweat & tears", "sam & dave", "ike & tina turner", "captain & tennille", "the mamas & the papas",
        "kool & the gang", "jan & dean", "eric b. & rakim", "dj jazzy jeff & the fresh prince", "salt-n-pepa",
        "outkast", "run-dmc", "black eyed peas", "jay & silent bob", "dan + shay", "sonny & cher", "ashford & simpson",
        "marina and the diamonds", "of monsters and men", "angus & julia stone", "matt and kim", "she & him",
        "tegan and sara", "booker t. & the m.g.'s", "bell biv devoe", "c+c music factory", "air supply",
        "ac/dc", "the rolling stones", "guns n' roses", "dj snake", "nik & jay", "mike + the mechanics",
        "pentatonix", "hollywood undead", "boney m.", "modern talking", "ottawan", "time & space"
    ].reduce(into: Set<String>()) { $0.insert($1.normalizedKey) }

    static func looksLikeBand(_ a: String) -> Bool {
        if bandNames.contains(a.normalizedKey) { return true }
        // «Bob Marley & The Wailers», «Tom Petty and the Heartbreakers», «Florence + The Machine».
        return a.range(of: #"(?i)\s(?:&|and|\+)\s+the\s"#, options: .regularExpression) != nil
    }

    /// Ділить виконавця на головного і гостей.
    /// known — окремі виконавці без роздільників. Дует на весь альбом (виконавець = виконавець альбому) лишається дуетом.
    static func splitArtist(_ artist: String, known: Set<String>, albumArtist: String) -> (main: String, guests: [String]) {
        let a = artist.trimmed
        if a.isEmpty { return (a, []) }
        // 1. feat./ft./featuring — завжди.
        if let r = a.range(of: strongFeat, options: .regularExpression) {
            let main = String(a[..<r.lowerBound]).trimmed
            var rest = String(a[r.upperBound...]).trimmed
            rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "()[] "))
            if !main.isEmpty, !rest.isEmpty { return (main, splitGuests(rest)) }
        }
        // 2. Дует чи гурт на весь альбом, відомий гурт — не ділимо.
        if !albumArtist.isEmpty, a.normalizedKey == albumArtist.normalizedKey { return (a, []) }
        if known.contains(a.normalizedKey) || looksLikeBand(a) { return (a, []) }
        // 3. Інакше перший роздільник: «Ye & Travis Scott», «Ye, Ty Dolla $ign», «Ye x Ty», «Ye; Ty» → Ye + гості.
        var first: Range<String.Index>?
        for sep in weakSeparators {
            if let r = a.range(of: sep), first == nil || r.lowerBound < first!.lowerBound { first = r }
        }
        if let r = first {
            let main = String(a[..<r.lowerBound]).trimmed
            let rest = String(a[r.upperBound...]).trimmed
            if !main.isEmpty, !rest.isEmpty { return (main, splitGuests(rest)) }
        }
        // 4. «and» — лише коли головний відомий окремо («Simon and Garfunkel» не чіпаємо).
        if let r = a.range(of: " and ") {
            let main = String(a[..<r.lowerBound]).trimmed
            let rest = String(a[r.upperBound...]).trimmed
            if known.contains(main.normalizedKey), !rest.isEmpty { return (main, splitGuests(rest)) }
        }
        return (a, [])
    }

    /// Усі учасники: «A feat. B & C», «A, B x C» → [A, B, C].
    static func allParts(_ a: String) -> [String] {
        var x = a.replacingOccurrences(of: strongFeat, with: " & ", options: .regularExpression)
        x = x.replacingOccurrences(of: #"[\(\)\[\]]"#, with: " ", options: .regularExpression)
        x = x.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        var parts = [x]
        for sep in [" & ", ", ", " x ", " X ", " × ", " and ", " + ", "; ", ";", " / ", " with ", " With ", " vs. ", " vs "] {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        return parts.map { $0.trimmed }.filter { !$0.isEmpty }
    }

    static func splitGuests(_ s: String) -> [String] {
        var parts = [s]
        for sep in [" & ", ", ", " x ", " X ", " × ", " and ", " + ", "; ", ";", " / "] {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        return parts.map { $0.trimmed }.filter { !$0.isEmpty }
    }

    static func guestsText(_ g: [String]) -> String {
        switch g.count {
        case 0: return ""
        case 1: return g[0]
        default: return g.dropLast().joined(separator: ", ") + " & " + g.last!
        }
    }

    /// «(ft. X)», «[feat X]», « feat. X» у назві → « (feat. X)».
    static func normalizeTitleFeat(_ s: String) -> String {
        var x = s.replacingOccurrences(of: #"(?i)[\(\[]\s*(?:feat\.?|ft\.?|featuring)\s+([^\)\]]+)[\)\]]"#, with: "(feat. $1)", options: .regularExpression)
        if !x.contains("(feat.") {
            x = x.replacingOccurrences(of: #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+(.+)$"#, with: " (feat. $1)", options: .regularExpression)
        }
        return x
    }

    // MARK: - Один трек

    static let variousArtists: Set<String> = ["variousartists", "різнівиконавці", "variousartist", "va", "сборник", "разныеисполнители"]

    /// Шліфує теги одного треку. known — відомі окремі виконавці з усієї бібліотеки (нормалізовані).
    static func polish(_ t: TrackTags, kind: MediaKind, known: Set<String> = []) -> TrackTags {
        var r = t
        r.title = normalizeChars(t.title)
        r.artist = normalizeChars(t.artist)
        r.album = normalizeChars(t.album)
        r.albumArtist = normalizeChars(t.albumArtist)
        r.genre = normalizeChars(t.genre)
        r.tvShow = normalizeChars(t.tvShow)
        r.year = String(t.year.filter(\.isNumber).prefix(4))
        guard kind == .music || kind == .musicVideo else { return r }

        // Фіти з виконавця — у назву.
        var knownSet = known
        if !r.albumArtist.isEmpty, !variousArtists.contains(r.albumArtist.normalizedKey) {
            knownSet.insert(splitArtist(r.albumArtist, known: [], albumArtist: "").main.normalizedKey)
        }
        // Правило Ð²Ð»Ð°ÑÐ½Ð¸Ðº: у виконавці — тільки виконавець альбому, якщо він серед учасників треку
        // («Kanye West & Ty Dolla $ign», «Ty Dolla $ign & Kanye West» на альбомі Kanye West → Kanye West + гість).
        var split = splitArtist(r.artist, known: knownSet, albumArtist: r.albumArtist)
        if !r.albumArtist.isEmpty, !variousArtists.contains(r.albumArtist.normalizedKey),
           r.artist.normalizedKey != r.albumArtist.normalizedKey, !bandNames.contains(r.artist.normalizedKey) {
            let parts = allParts(r.artist)
            if parts.count > 1, let k = parts.firstIndex(where: { Catalogs.artistMatches($0, r.albumArtist) }) {
                var guests = parts; guests.remove(at: k)
                split = (r.albumArtist, guests)
            }
        }
        if !split.guests.isEmpty {
            r.artist = split.main
            let lower = r.title.lowercased()
            let already = lower.contains("feat.") || lower.contains("feat ") || lower.contains("ft.") || lower.contains("featuring")
            if !already, !r.title.isEmpty { r.title += " (feat. \(guestsText(split.guests)))" }
        }
        r.title = normalizeTitleFeat(r.title)
        // Виконавець альбому без гостей (але дует на весь альбом лишається дуетом).
        if !r.albumArtist.isEmpty {
            r.albumArtist = splitArtist(r.albumArtist, known: [], albumArtist: r.albumArtist).main
        }
        if variousArtists.contains(r.albumArtist.normalizedKey) { r.compilation = true }
        if r.albumArtist.isEmpty && !r.compilation { r.albumArtist = r.artist }
        return r
    }

    // MARK: - Уся бібліотека

    struct Change: Identifiable, Hashable {
        var id: String { itemID + field }
        var itemID: String
        var field: String
        var old: String
        var new: String
    }

    /// Окремі виконавці без жодних роздільників (на них спирається «and»). Виконавці з «&», «,» тощо сюди НЕ потрапляють,
    /// інакше «Ye & Travis Scott» сам себе «підтверджував» би як окремий виконавець.
    static func knownArtists(_ all: [TrackTags]) -> Set<String> {
        var s = Set<String>()
        for t in all {
            for name in [t.artist, t.albumArtist] where !name.isEmpty {
                let n = normalizeChars(name)
                let hasSep = n.range(of: strongFeat, options: .regularExpression) != nil
                    || weakSeparators.contains { n.contains($0) } || n.contains(" and ")
                if !hasSep { s.insert(n.normalizedKey) }
            }
        }
        s.subtract(variousArtists)
        return s
    }

    /// Найкраще написання з кількох варіантів: найчастіше, а при рівності — не ВЕЛИКИМИ, з діакритикою, довше.
    static func canonical(_ variants: [String: Int]) -> String? {
        variants.max { a, b in
            if a.value != b.value { return a.value < b.value }
            let aCaps = a.key == a.key.uppercased() && a.key != a.key.lowercased()
            let bCaps = b.key == b.key.uppercased() && b.key != b.key.lowercased()
            if aCaps != bCaps { return aCaps }
            let aDia = a.key != a.key.folding(options: .diacriticInsensitive, locale: nil)
            let bDia = b.key != b.key.folding(options: .diacriticInsensitive, locale: nil)
            if aDia != bDia { return !aDia }
            return a.key.count < b.key.count
        }?.key
    }

    /// Шліфує всю бібліотеку разом: кожен трек + однакове написання. Повертає нові теги лише для змінених.
    static func polishLibrary(_ items: [(id: String, tags: TrackTags, kind: MediaKind)]) -> [String: TrackTags] {
        let known = knownArtists(items.filter { $0.kind == .music }.map(\.tags))
        var polished = items.map { ($0.id, polish($0.tags, kind: $0.kind, known: known), $0.kind) }

        // Однакове написання: виконавець, виконавець альбому, жанр — по всій бібліотеці; альбом — у межах виконавця альбому.
        func unify(_ get: (TrackTags) -> String, _ set: (inout TrackTags, String) -> Void, scope: (TrackTags) -> String = { _ in "" }) {
            var variants: [String: [String: Int]] = [:]
            for (_, t, _) in polished {
                let v = get(t)
                guard !v.isEmpty else { continue }
                variants[scope(t) + "|" + v.normalizedKey, default: [:]][v, default: 0] += 1
            }
            var best: [String: String] = [:]
            for (k, vs) in variants where vs.count > 1 { if let c = canonical(vs) { best[k] = c } }
            guard !best.isEmpty else { return }
            for i in polished.indices {
                let v = get(polished[i].1)
                guard !v.isEmpty, let c = best[scope(polished[i].1) + "|" + v.normalizedKey], c != v else { continue }
                set(&polished[i].1, c)
            }
        }
        unify({ $0.artist }, { $0.artist = $1 })
        unify({ $0.albumArtist }, { $0.albumArtist = $1 })
        unify({ $0.genre }, { $0.genre = $1 })
        unify({ $0.album }, { $0.album = $1 }, scope: { $0.albumArtist.normalizedKey })

        var out: [String: TrackTags] = [:]
        for (i, p) in polished.enumerated() where p.1 != items[i].tags { out[p.0] = p.1 }
        return out
    }

    /// Список змін для показу (що саме виправлено).
    static func changes(from old: [String: TrackTags], to new: [String: TrackTags]) -> [Change] {
        var out: [Change] = []
        for (id, n) in new {
            guard let o = old[id] else { continue }
            let fields: [(String, String, String)] = [
                ("Назва", o.title, n.title), ("Виконавець", o.artist, n.artist), ("Альбом", o.album, n.album),
                ("Виконавець альбому", o.albumArtist, n.albumArtist), ("Жанр", o.genre, n.genre)
            ]
            for (f, a, b) in fields where a != b { out.append(Change(itemID: id, field: f, old: a, new: b)) }
        }
        return out.sorted { ($0.old, $0.field) < ($1.old, $1.field) }
    }
}
