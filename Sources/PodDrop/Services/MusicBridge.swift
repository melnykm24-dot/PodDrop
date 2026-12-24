import Foundation
import AppKit
import CoreServices

enum MusicBridgeError: LocalizedError {
    case script(String)
    case noIPod
    case notFound
    var errorDescription: String? {
        switch self {
        case .script(let s):
            if s.contains("-1743") || s.lowercased().contains("not authorized") {
                return "Немає дозволу керувати «Музикою». Увімкни його: Системні параметри → Конфіденційність і безпека → Автоматизація → PodDrop → Музика."
            }
            return "«Музика» відповіла помилкою: \(s)"
        case .noIPod: return "iPod не видно в «Музиці». Підключи його кабелем і зачекай, поки він з'явиться в боковій панелі «Музики»."
        case .notFound: return "Трек не знайдено в «Музиці»."
        }
    }
}

/// Усі дії з бібліотекою та iPod — через офіційну «Музику» (AppleScript / JavaScript for Automation).
/// Програма ніколи не пише в базу iPod напряму, тож нічого не зламає.
enum MusicBridge {
    // MARK: - Запуск скриптів

    private static let scriptQueue = DispatchQueue(label: "PodDrop.osascript")

    static func runAppleScript(_ source: String) async throws -> String {
        try await run(["-"], source)
    }

    static func runJXA(_ source: String) async throws -> String {
        try await run(["-l", "JavaScript", "-"], source)
    }

    private static func run(_ args: [String], _ source: String) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            scriptQueue.async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = args
                let input = Pipe(), out = Pipe(), err = Pipe()
                p.standardInput = input
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch { cont.resume(throwing: MusicBridgeError.script(error.localizedDescription)); return }
                input.fileHandleForWriting.write(Data(source.utf8))
                try? input.fileHandleForWriting.close()
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                let errData = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let o = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if p.terminationStatus != 0 {
                    cont.resume(throwing: MusicBridgeError.script(String(decoding: errData, as: UTF8.self).trimmed))
                } else {
                    cont.resume(returning: o)
                }
            }
        }
    }

    /// Рядок для AppleScript у лапках.
    static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Рядок для JavaScript (JSON-літерал завжди безпечний).
    static func js(_ s: String) -> String {
        let d = try? JSONSerialization.data(withJSONObject: [s], options: [.fragmentsAllowed])
        let arr = d.map { String(decoding: $0, as: UTF8.self) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }

    // MARK: - Пошук iPod

    /// JavaScript, що знаходить джерело-iPod у «Музиці» і кладе його в змінну src.
    private static let findSourceJS = """
    const Music = Application('Music');
    let src = null;
    const skip = ['library', 'radio tuner', 'shared library', 'iTunes Store', 'audio CD', 'MP3 CD'];
    for (const s of Music.sources()) {
        let k = ''; try { k = s.kind(); } catch (e) {}
        if (k === 'iPod') { src = s; break; }
    }
    if (src === null) {
        for (const s of Music.sources()) {
            let k = ''; try { k = s.kind(); } catch (e) {}
            if (skip.indexOf(k) >= 0) continue;
            try { if (s.libraryPlaylists.length > 0) { src = s; break; } } catch (e) {}
        }
    }
    """

    static func iPodSourceName() async -> String? {
        (try? await findIPod(volumeName: IPodMonitor.iPodVolume()?.lastPathComponent)) ?? nil
    }

    /// Шукає iPod серед джерел «Музики». Якщо за типом не знайшовся, пробує джерело з назвою диска iPod.
    /// Кидає помилку, якщо «Музика» не відповідає (наприклад, немає дозволу).
    static func findIPod(volumeName: String?) async throws -> String? {
        let script = findSourceJS + "\nsrc === null ? '' : src.name();"
        let name = try await runJXA(script)
        if !name.isEmpty { return name }
        if let v = volumeName, !v.isEmpty {
            let exists = try await runAppleScript("""
            tell application "Music"
                if exists source \(q(v)) then return "yes"
            end tell
            return "no"
            """)
            if exists == "yes" { return v }
        }
        return nil
    }

    /// Список джерел «Музики» з їхніми типами — для діагностики.
    static func listSources() async throws -> String {
        try await runJXA("""
        const Music = Application('Music');
        Music.sources().map(s => { let k = '?'; try { k = s.kind(); } catch (e) {} return s.name() + ' (' + k + ')'; }).join(', ');
        """)
    }

    enum Permission { case granted, denied, notRunning, unknown(Int32) }

    /// Дозвіл керувати «Музикою» (Конфіденційність і безпека → Автоматизація). ask: показати запит macOS.
    static func automationPermission(ask: Bool) -> Permission {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Music")
        guard let desc = target.aeDesc else { return .unknown(-1) }
        let status = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(procNotFound): return .notRunning
        default: return .unknown(status)
        }
    }

    // MARK: - Знімок iPod

    static func snapshot() async throws -> IPodSnapshot {
        let script = findSourceJS + """

        function bulk(list, getter) { try { return getter(list); } catch (e) { return []; } }
        let result = null;
        if (src !== null) {
            const lib = src.libraryPlaylists[0];
            const t = lib.tracks;
            const n = t.length;
            const tr = n === 0 ? {} : {
                ids: bulk(t, x => x.persistentID()), names: bulk(t, x => x.name()), artists: bulk(t, x => x.artist()),
                albums: bulk(t, x => x.album()), albumArtists: bulk(t, x => x.albumArtist()), durations: bulk(t, x => x.duration()),
                sizes: bulk(t, x => x.size()), comps: bulk(t, x => x.compilation()), kinds: bulk(t, x => x.kind())
            };
            const pls = [];
            for (const p of src.userPlaylists()) {
                try {
                    let smart = false; try { smart = p.smart(); } catch (e) {}
                    let special = 'none'; try { special = p.specialKind(); } catch (e) {}
                    if (smart || special !== 'none') continue;
                    const ids = p.tracks.length === 0 ? [] : p.tracks.persistentID();
                    pls.push({ name: p.name(), ids: ids });
                } catch (e) {}
            }
            let cap = 0, free = 0;
            try { cap = src.capacity(); } catch (e) {}
            try { free = src.freeSpace(); } catch (e) {}
            result = { name: src.name(), capacity: cap, free: free, tracks: tr, playlists: pls };
        }
        JSON.stringify(result);
        """
        let out = try await runJXA(script)
        guard out != "null", let data = out.data(using: .utf8) else { throw MusicBridgeError.noIPod }

        struct Raw: Decodable {
            struct Tracks: Decodable {
                var ids: [String]?; var names: [String]?; var artists: [String]?; var albums: [String]?
                var albumArtists: [String]?; var durations: [Double]?; var sizes: [Double]?; var comps: [Bool]?; var kinds: [String]?
            }
            struct Pl: Decodable { var name: String; var ids: [String] }
            var name: String; var capacity: Double; var free: Double; var tracks: Tracks; var playlists: [Pl]
        }
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        let ids = raw.tracks.ids ?? []
        func at<T>(_ a: [T]?, _ i: Int, _ d: T) -> T { guard let a, i < a.count else { return d }; return a[i] }
        var tracks: [IPodTrack] = []
        for i in ids.indices {
            let kind = at(raw.tracks.kinds, i, "")
            // Треки з підписки Apple Music iPod Classic не грає — пропускаємо.
            if kind.localizedCaseInsensitiveContains("Apple Music") { continue }
            tracks.append(IPodTrack(persistentID: ids[i], name: at(raw.tracks.names, i, ""), artist: at(raw.tracks.artists, i, ""),
                                    album: at(raw.tracks.albums, i, ""), albumArtist: at(raw.tracks.albumArtists, i, ""),
                                    duration: at(raw.tracks.durations, i, 0), size: Int64(at(raw.tracks.sizes, i, 0)),
                                    compilation: at(raw.tracks.comps, i, false), kind: kind, matchedRecordID: nil))
        }
        let pls = raw.playlists.map { IPodPlaylist(name: $0.name, trackIDs: $0.ids) }
        return IPodSnapshot(name: raw.name, capacity: Int64(raw.capacity), freeSpace: Int64(raw.free), tracks: tracks, playlists: pls, takenAt: Date())
    }

    // MARK: - Бібліотека «Музики»

    /// Додає файл у бібліотеку «Музики» і повертає persistent ID нового треку.
    static func addToLibrary(path: String) async throws -> String {
        let script = """
        set f to POSIX file \(q(path))
        tell application "Music"
            set t to add f to library playlist 1
            return persistent ID of t
        end tell
        """
        let id = try await runAppleScript(script)
        guard !id.isEmpty else { throw MusicBridgeError.notFound }
        return id
    }

    /// Вираз AppleScript, що знаходить трек у бібліотеці або на iPod.
    private static func trackRef(_ pid: String, onIPod source: String?) -> String {
        if let source {
            return "(first track of library playlist 1 of source \(q(source)) whose persistent ID is \(q(pid)))"
        }
        return "(first track of library playlist 1 whose persistent ID is \(q(pid)))"
    }

    /// Пише теги в трек через «Музику» (для треку на iPod — прямо на плеєрі).
    static func setTags(_ t: TrackTags, kind: MediaKind, pid: String, onIPod source: String?, coverPath: String?) async throws {
        var lines: [String] = []
        func set(_ prop: String, _ value: String) { lines.append("try\nset \(prop) of t to \(value)\nend try") }
        set("name", q(t.title))
        set("artist", q(t.artist))
        set("album", q(t.album))
        set("album artist", q(t.albumArtist))
        set("track number", String(t.trackNumber))
        set("track count", String(t.trackCount))
        set("disc number", String(t.discNumber))
        set("disc count", String(t.discCount))
        if let y = Int(t.year) { set("year", String(y)) }
        if !t.genre.isEmpty { set("genre", q(t.genre)) }
        if !t.lyrics.isEmpty { set("lyrics", q(t.lyrics)) }
        set("compilation", t.compilation ? "true" : "false")
        set("gapless", t.gapless ? "true" : "false")
        switch kind {
        case .audiobook, .podcast:
            set("bookmarkable", "true")
            set("shufflable", "false")
            set("genre", q(kind == .audiobook ? "Audiobooks" : "Podcast"))
        case .video:
            set("video kind", "movie")
        case .music:
            break
        }
        var pre = ""
        if let coverPath {
            pre = "set pic to missing value\ntry\nset pic to read (POSIX file \(q(coverPath))) as JPEG picture\nend try\n"
            lines.append("""
            if pic is not missing value then
                try
                    set data of artwork 1 of t to pic
                on error
                    try
                        tell t to make new artwork at end of artworks with properties {data:pic}
                    end try
                end try
            end if
            """)
        }
        let script = pre + """
        tell application "Music"
            set t to \(trackRef(pid, onIPod: source))
            \(lines.joined(separator: "\n"))
        end tell
        """
        _ = try await runAppleScript(script)
    }

    static func libraryLocation(pid: String) async -> String? {
        let script = """
        tell application "Music"
            try
                set t to \(trackRef(pid, onIPod: nil))
                return POSIX path of (location of t as alias)
            end try
        end tell
        return ""
        """
        guard let s = try? await runAppleScript(script), !s.isEmpty else { return nil }
        return s
    }

    static func setLocation(pid: String, path: String) async throws {
        _ = try await runAppleScript("""
        tell application "Music"
            set location of \(trackRef(pid, onIPod: nil)) to (POSIX file \(q(path)))
        end tell
        """)
    }

    static func deleteFromLibrary(pid: String) async throws {
        _ = try await runAppleScript("""
        tell application "Music"
            delete \(trackRef(pid, onIPod: nil))
        end tell
        """)
    }

    /// Плейлист у бібліотеці «Музики» з треками для перетягування на iPod. Відкриває його в «Музиці».
    static func prepareTransferPlaylist(name: String, pids: [String]) async throws {
        let list = pids.map { q($0) }.joined(separator: ", ")
        _ = try await runAppleScript("""
        tell application "Music"
            if not (exists user playlist \(q(name))) then make new user playlist with properties {name:\(q(name))}
            set pl to user playlist \(q(name))
            delete every track of pl
            repeat with pid in {\(list)}
                try
                    duplicate (first track of library playlist 1 whose persistent ID is (pid as text)) to pl
                end try
            end repeat
            activate
            reveal pl
        end tell
        """)
    }

    static func deletePlaylistInLibrary(_ name: String) async throws {
        _ = try await runAppleScript("""
        tell application "Music"
            if exists user playlist \(q(name)) then delete user playlist \(q(name))
        end tell
        """)
    }

    // MARK: - Дії на iPod

    /// Копіює трек з бібліотеки на iPod і (за потреби) кладе в плейлисти на iPod. Повертає ID копії на iPod.
    static func copyToIPod(libraryPID: String, source: String, playlists: [String]) async throws -> String {
        var plLines = ""
        for name in playlists {
            plLines += """

            try
                set pl to user playlist \(q(name)) of source \(q(source))
            on error
                set pl to make new user playlist at source \(q(source)) with properties {name:\(q(name))}
            end try
            duplicate dt to pl
            """
        }
        let script = """
        tell application "Music"
            set lt to \(trackRef(libraryPID, onIPod: nil))
            set dt to duplicate lt to library playlist 1 of source \(q(source))
            \(plLines)
            return persistent ID of dt
        end tell
        """
        return try await runAppleScript(script)
    }

    static func createPlaylist(_ name: String, source: String) async throws {
        _ = try await runAppleScript("""
        tell application "Music"
            if not (exists user playlist \(q(name)) of source \(q(source))) then
                make new user playlist at source \(q(source)) with properties {name:\(q(name))}
            end if
        end tell
        """)
    }

    static func deletePlaylist(_ name: String, source: String) async throws {
        _ = try await runAppleScript("""
        tell application "Music"
            delete user playlist \(q(name)) of source \(q(source))
        end tell
        """)
    }

    static func renamePlaylist(_ name: String, to newName: String, source: String) async throws {
        _ = try await runAppleScript("""
        tell application "Music"
            set name of user playlist \(q(name)) of source \(q(source)) to \(q(newName))
        end tell
        """)
    }

    static func addToPlaylist(pid: String, playlist: String, source: String) async throws {
        _ = try await runAppleScript("""
        tell application "Music"
            try
                set pl to user playlist \(q(playlist)) of source \(q(source))
            on error
                set pl to make new user playlist at source \(q(source)) with properties {name:\(q(playlist))}
            end try
            duplicate \(trackRef(pid, onIPod: source)) to pl
        end tell
        """)
    }

    static func removeFromPlaylist(pid: String, playlist: String, source: String) async throws {
        _ = try await runAppleScript("""
        tell application "Music"
            delete (every track of user playlist \(q(playlist)) of source \(q(source)) whose persistent ID is \(q(pid)))
        end tell
        """)
    }

    static func deleteFromIPod(pid: String, source: String) async throws {
        _ = try await runAppleScript("""
        tell application "Music"
            delete \(trackRef(pid, onIPod: source))
        end tell
        """)
    }
}
