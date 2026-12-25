import Foundation

/// Чистить теги до стандартного «альбомного» вигляду, як на CD:
/// «Michael Jackson - Smooth Criminal (Official Video) [h_D3VFfhvs4].mp3»
///   → виконавець «Michael Jackson», назва «Smooth Criminal».
enum TagCleaner {
    /// Слова в дужках, які лишаються: це частина справжньої назви.
    static let keepWords = ["feat", "ft.", "remix", "mix", "live", "acoustic", "version", "edit", "demo", "instrumental",
                            "cover", "unplugged", "reprise", "interlude", "intro", "outro", "part", "pt.", "vol", "mono", "stereo",
                            "extended", "original", "dub", "radio", "single", "album", "bonus", "medley", "with ", "prod",
                            "наживо", "версія", "версия", "ремікс", "ремикс"]

    /// Сміття без дужок у кінці назви.
    static let junkTail = #"(?i)[\s\-–—|:]*(official\s+(music\s+)?(video|audio|lyric(s)?\s+video|visuali[sz]er)|music\s+video|lyric(s)?\s+video|lyrics|with\s+lyrics|hd|hq|4k|8k|1080p|720p|480p|\d{2,3}\s*kbps|full\s+hd|remaster(ed)?(\s+\d{4})?|\d{4}\s+remaster(ed)?|official|audio|video|clip|кліп|клип|премьера|прем'єра)\s*$"#

    static let domain = #"(?i)\b(www\.)?[a-z0-9-]+\.(com|net|org|ru|ua|fm|me|io|cc|to|info|biz|top|su|club|pro|online|site|xyz|tv)\b"#

    /// Повністю чистить трек: назва, виконавець, альбом, виконавець альбому, жанр, рік.
    static func clean(_ t: TrackTags, kind: MediaKind) -> TrackTags {
        var r = t
        var artist = cleanArtist(t.artist)
        var title = cleanTitle(t.title)

        // «Виконавець - Назва» всередині назви (типово для файлів з YouTube).
        if let parts = splitArtistTitle(title),
           artist.isEmpty || artist.normalizedKey == parts.0.normalizedKey || looksLikeUploader(t.artist) {
            artist = cleanArtist(parts.0)
            title = cleanTitle(parts.1)
        }

        // «feat.» належить назві, як в iTunes: «Song (feat. X)», виконавець — лише головний.
        let (mainArtist, featured) = splitFeat(artist)
        artist = mainArtist
        if let f = featured, !title.lowercased().contains("feat.") {
            title += " (feat. \(f))"
        }
        title = normalizeFeatInTitle(title)

        r.artist = looksLikeAcronym(artist) ? artist : fixCase(artist)
        r.title = fixCase(title)
        r.album = fixCase(cleanTitle(t.album))
        let aa = cleanArtist(splitFeat(t.albumArtist).0)
        r.albumArtist = looksLikeAcronym(aa) ? aa : fixCase(aa)
        r.genre = t.genre.trimmed.isEmpty ? "" : fixCase(t.genre.trimmed)
        r.year = String(t.year.filter(\.isNumber).prefix(4))
        if kind == .music {
            if r.albumArtist.isEmpty && !r.compilation { r.albumArtist = r.artist }
            // Без альбому iPod покаже «Невідомий альбом». Як в iTunes: «Назва - Single».
            if r.album.isEmpty && !r.title.isEmpty { r.album = "\(r.title.replacingOccurrences(of: #"\s*\(feat\..*\)$"#, with: "", options: .regularExpression)) - Single" }
            if r.trackNumber == 0 && r.album.hasSuffix(" - Single") { r.trackNumber = 1; r.trackCount = 1 }
        }
        return r
    }

    static func cleanTitle(_ s: String) -> String {
        var x = basic(s)
        // Номер треку на початку: «01 », «01. », «01 - », «1-».
        x = x.replacingOccurrences(of: #"^\d{1,3}\s*[\.\-–_)]\s*|^\d{2}\s+"#, with: "", options: .regularExpression)
        x = stripTrailingBrackets(x)
        x = stripTrailingCapsLabel(x)
        // Повторюємо: після зняття дужок може відкритися ще сміття.
        for _ in 0..<3 {
            let before = x
            x = x.replacingOccurrences(of: junkTail, with: "", options: .regularExpression)
            x = stripTrailingBrackets(x)
            x = stripTrailingCapsLabel(x)
            x = tidy(x)
            if x == before { break }
        }
        return x
    }

    static func cleanArtist(_ s: String) -> String {
        var x = basic(s)
        x = x.replacingOccurrences(of: #"(?i)\s*-\s*topic$"#, with: "", options: .regularExpression)
        x = x.replacingOccurrences(of: #"(?i)vevo$"#, with: "", options: .regularExpression)
        x = x.replacingOccurrences(of: #"(?i)\s*(official)?\s*(channel|music)?$"#, with: "", options: [.regularExpression])
        x = stripTrailingBrackets(x)
        // «MichaelJackson» після VEVO → «Michael Jackson».
        if !x.contains(" "), x.count > 6 {
            x = x.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression)
        }
        return tidy(x)
    }

    /// Пробіли, підкреслення, сайти, порожні дужки.
    static func basic(_ s: String) -> String {
        var x = s.replacingOccurrences(of: "_", with: " ")
        x = x.replacingOccurrences(of: "%20", with: " ")
        x = x.replacingOccurrences(of: domain, with: "", options: .regularExpression)
        x = x.replacingOccurrences(of: #"[\u{200B}\u{FEFF}]"#, with: "", options: .regularExpression)
        x = x.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"").replacingOccurrences(of: "’", with: "'")
        return tidy(x)
    }

    static func tidy(_ s: String) -> String {
        var x = s.replacingOccurrences(of: #"\(\s*\)|\[\s*\]|\{\s*\}"#, with: "", options: .regularExpression)
        x = x.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        x = x.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|:_~")))
        return x
    }

    /// Знімає дужки в кінці, якщо в них немає справжньої частини назви (remix, live, feat. тощо).
    static func stripTrailingBrackets(_ s: String) -> String {
        var x = s.trimmed
        let pattern = #"\s*[\(\[\{]([^\(\)\[\]\{\}]*)[\)\]\}]\s*$"#
        while let r = x.range(of: pattern, options: .regularExpression) {
            let inner = x[r].trimmingCharacters(in: CharacterSet(charactersIn: " ()[]{}")).lowercased()
            let keep = keepWords.contains { inner.contains($0) } && !inner.contains("official")
            if keep { break }
            x.removeSubrange(r)
            x = x.trimmed
        }
        // Дужки посередині з явним сміттям: «(Official Video)», «[HD]», ID з YouTube.
        x = x.replacingOccurrences(of: #"(?i)\s*[\(\[][^\)\]]*(official|video|lyric|audio|visuali[sz]er|\bhd\b|\bhq\b|4k|1080p|kbps|кліп|клип)[^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        x = x.replacingOccurrences(of: #"\s*\[[A-Za-z0-9_-]{11}\]"#, with: "", options: .regularExpression)
        return x.trimmed
    }

    /// «Smooth Criminal - THIS IS IT» / «Smooth Criminal THIS IS IT» → «Smooth Criminal».
    /// Хвіст ВЕЛИКИМИ літерами (назва фільму, джерело, підпис) знімаємо, якщо основна назва написана звичайно.
    static func stripTrailingCapsLabel(_ s: String) -> String {
        func isCapsWord(_ w: Substring) -> Bool {
            let letters = w.unicodeScalars.filter { CharacterSet.letters.contains($0) }
            guard letters.count >= 2 else { return false }
            let str = String(String.UnicodeScalarView(letters))
            return str == str.uppercased() && str != str.lowercased()
        }
        func hasLower(_ t: String) -> Bool { t.unicodeScalars.contains { CharacterSet.lowercaseLetters.contains($0) } }
        // 1) Окремий сегмент після « - », « | », « / », « : ».
        for sep in [" - ", " – ", " — ", " | ", " / ", ": "] {
            if let r = s.range(of: sep, options: .backwards) {
                let head = String(s[..<r.lowerBound]).trimmed, tail = s[r.upperBound...]
                let words = tail.split(separator: " ")
                if !head.isEmpty, hasLower(head), !words.isEmpty, words.allSatisfy({ isCapsWord($0) || $0.allSatisfy(\.isNumber) }) {
                    return head
                }
            }
        }
        // 2) Два і більше слів ВЕЛИКИМИ в кінці без роздільника.
        var words = s.split(separator: " ")
        var run = 0
        while run < words.count, isCapsWord(words[words.count - 1 - run]) { run += 1 }
        if run >= 2, run < words.count {
            words.removeLast(run)
            let head = words.joined(separator: " ")
            if hasLower(head) { return head }
        }
        return s
    }

    /// Варіанти назви для пошуку: повна, без хвоста після « - », без слів ВЕЛИКИМИ, перші слова.
    static func searchVariants(_ title: String) -> [String] {
        var out: [String] = [title]
        func add(_ s: String) { let t = tidy(s); if !t.isEmpty, !out.contains(t) { out.append(t) } }
        for sep in [" - ", " – ", " — ", " | ", " / ", ": "] {
            if let r = title.range(of: sep) { add(String(title[..<r.lowerBound])) }
        }
        add(stripTrailingCapsLabel(title))
        add(title.replacingOccurrences(of: #"\s*\(feat\..*\)$"#, with: "", options: .regularExpression))
        let words = title.split(separator: " ")
        if words.count > 3 { add(words.prefix(3).joined(separator: " ")) }
        if words.count > 2 { add(words.prefix(2).joined(separator: " ")) }
        return out
    }

    static func splitArtistTitle(_ s: String) -> (String, String)? {
        for sep in [" - ", " – ", " — ", " -- ", " | "] {
            if let r = s.range(of: sep) {
                let a = String(s[..<r.lowerBound]).trimmed, t = String(s[r.upperBound...]).trimmed
                if !a.isEmpty && !t.isEmpty { return (a, t) }
            }
        }
        return nil
    }

    static func looksLikeUploader(_ artist: String) -> Bool {
        let a = artist.lowercased()
        return a.hasSuffix("vevo") || a.hasSuffix(" - topic") || a.contains("official") || a.contains("records") || a.contains("music")
    }

    /// «Kanye West feat. Lupe Fiasco» → («Kanye West», «Lupe Fiasco»).
    static func splitFeat(_ s: String) -> (String, String?) {
        let pattern = #"(?i)\s+(?:feat\.?|ft\.?|featuring|при уч\.?)\s+"#
        guard let r = s.range(of: pattern, options: .regularExpression) else { return (s, nil) }
        let main = String(s[..<r.lowerBound]).trimmed
        var feat = String(s[r.upperBound...]).trimmed
        feat = feat.trimmingCharacters(in: CharacterSet(charactersIn: "()[] "))
        return (main, feat.isEmpty ? nil : feat)
    }

    /// Будь-які «ft», «Feat», «featuring» у назві → «(feat. X)».
    static func normalizeFeatInTitle(_ s: String) -> String {
        var x = s.replacingOccurrences(of: #"(?i)[\(\[]\s*(?:feat\.?|ft\.?|featuring)\s+([^\)\]]+)[\)\]]"#, with: "(feat. $1)", options: .regularExpression)
        if !x.contains("(feat.") {
            x = x.replacingOccurrences(of: #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+(.+)$"#, with: " (feat. $1)", options: .regularExpression)
        }
        return tidy(x)
    }

    /// ABBA, MGMT, HAIM, AC/DC: одне коротке слово великими — це назва, а не «крик».
    static func looksLikeAcronym(_ s: String) -> Bool {
        let t = s.trimmed
        return !t.contains(" ") && t.count <= 6 && t == t.uppercased()
    }

    /// ВЕЛИКІ або маленькі літери → «Як У Назві Альбому». Змішаний регістр не чіпаємо (AC/DC, iPod).
    static func fixCase(_ s: String) -> String {
        let letters = s.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard letters.count >= 3 else { return s }
        let str = String(String.UnicodeScalarView(letters))
        guard str == str.uppercased() || str == str.lowercased() else { return s }
        let small: Set<String> = ["a", "an", "the", "of", "and", "or", "in", "on", "at", "to", "for", "feat.", "vs.", "і", "й", "та", "в", "у", "з", "на"]
        let words = s.lowercased().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        return words.enumerated().map { i, w in
            if i > 0 && small.contains(w) { return w }
            guard let f = w.first else { return w }
            if f == "(" || f == "[" , w.count > 1 { return String(f) + w.dropFirst().prefix(1).uppercased() + w.dropFirst(2) }
            return f.uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    /// «Назва серіалу S01E02 Назва серії», «Show.Name.1x02», «Серіал - s1e2 - ...» → серіал, сезон, серія, назва.
    static func parseEpisode(_ name: String) -> (show: String, season: Int, episode: Int, title: String)? {
        let n = name.replacingOccurrences(of: "_", with: " ")
        let patterns = [#"(?i)^(.*?)[\s.\-]*s(\d{1,2})[\s.]*e(\d{1,3})(.*)$"#, #"(?i)^(.*?)[\s.\-]+(\d{1,2})x(\d{1,3})(.*)$"#]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p),
                  let m = re.firstMatch(in: n, range: NSRange(n.startIndex..., in: n)), m.numberOfRanges == 5,
                  let r1 = Range(m.range(at: 1), in: n), let r2 = Range(m.range(at: 2), in: n),
                  let r3 = Range(m.range(at: 3), in: n), let r4 = Range(m.range(at: 4), in: n),
                  let season = Int(n[r2]), let episode = Int(n[r3]) else { continue }
            func tidyPart(_ x: Substring) -> String {
                String(x).replacingOccurrences(of: ".", with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -–_[]()")).replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            }
            let show = tidyPart(n[r1])
            var title = tidyPart(n[r4])
            // Хвіст з якістю й групою релізу («720p WEB-DL x264») — не назва серії.
            title = title.replacingOccurrences(of: #"(?i)\b(480p|720p|1080p|2160p|4k|web[- ]?dl|webrip|hdtv|bluray|x264|x265|h264|hevc|aac).*$"#, with: "", options: .regularExpression).trimmed
            guard !show.isEmpty else { continue }
            return (show, season, episode, title)
        }
        return nil
    }
}
