import Foundation
import AppKit
import IOKit
import CoreGraphics
import ImageIO

/// Прямий запис на iPod через помічник podsync (бібліотека libgpod, та сама, що в програмах для iPod на Linux).
/// «Музика» тут не потрібна: PodDrop сам читає й пише базу iPod, копіює файли й обкладинки.
enum PodSync {
    enum Failure: LocalizedError {
        case helperMissing
        case failed(String)
        case badOutput(String)
        var errorDescription: String? {
            switch self {
            case .helperMissing: return "Не знайдено помічника podsync у програмі. Перевстанови PodDrop."
            case .failed(let s): return s
            case .badOutput(let s): return "Помічник відповів незрозуміло: \(s)"
            }
        }
    }

    // MARK: - Відповіді помічника

    struct DeviceInfo: Codable, Hashable {
        var modelNumber: String
        var model: String
        var generation: String
        var capacityGB: Int
        var checksum: String
        var firewireGuid: String
        var artwork: Bool
    }

    struct TrackInfo: Codable, Hashable {
        var dbid: String
        var title: String
        var artist: String
        var album: String
        var albumArtist: String
        var genre: String
        var composer: String
        var comment: String
        var description: String?
        var filetype: String
        var path: String
        var media: String
        var tvShow: String?
        var tvEpisode: String?
        var season: Int?
        var episode: Int?
        var timeAdded: Int?
        var year: Int
        var track: Int
        var trackCount: Int
        var disc: Int
        var discCount: Int
        var compilation: Int
        var lengthMs: Int
        var size: Int64
        var bitrate: Int
        var samplerate: Int
        var gapless: Int
        var remember: Int
        var artworkID: Int
        var lyrics: Int?
        var released: Int?
        var hasArtwork: Int
    }

    struct PlaylistInfo: Codable, Hashable {
        var name: String
        var master: Int
        var podcasts: Int
        var smart: Int
        var tracks: [String]
    }

    struct Info: Codable {
        var ok: Bool
        var device: DeviceInfo
        var tracks: [TrackInfo]
        var playlists: [PlaylistInfo]
    }

    struct ApplyResult: Codable {
        var ok: Bool
        var deleted: Int
        var updated: Int
        var addedCount: Int
        var playlists: Int
        var added: [String: String]
        var errors: [String]
        var checksum: String
        var tracks: Int
    }

    struct Orphans: Codable {
        var ok: Bool
        var files: [String]
        var bytes: Int64
        var removed: Bool
    }

    private struct ErrorReply: Codable { var ok: Bool; var error: String? }

    // MARK: - Запуск помічника

    static var helperURL: URL? {
        if let p = ProcessInfo.processInfo.environment["PODSYNC_PATH"], FileManager.default.isExecutableFile(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        if let u = Bundle.main.url(forResource: "podsync", withExtension: nil), FileManager.default.isExecutableFile(atPath: u.path) {
            return u
        }
        return nil
    }

    static var isAvailable: Bool { helperURL != nil }

    static func run(_ args: [String]) async throws -> Data {
        guard let exe = helperURL else { throw Failure.helperMissing }
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = exe
                p.arguments = args
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch {
                    cont.resume(throwing: Failure.failed("Не вдалося запустити помічника: \(error.localizedDescription)"))
                    return
                }
                // Читаємо до завершення, щоб великий JSON не заблокував трубу.
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let errData = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if let e = try? JSONDecoder().decode(ErrorReply.self, from: data), e.ok == false {
                    cont.resume(throwing: Failure.failed(e.error ?? "Невідома помилка помічника."))
                    return
                }
                if p.terminationStatus != 0 && data.isEmpty {
                    let msg = String(data: errData, encoding: .utf8)?.trimmed ?? ""
                    cont.resume(throwing: Failure.failed("Помічник завершився з помилкою \(p.terminationStatus). \(msg.prefix(300))"))
                    return
                }
                cont.resume(returning: data)
            }
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw Failure.badOutput(String(data: data.prefix(300), encoding: .utf8) ?? "\(error)") }
    }

    static func info(mount: URL) async throws -> Info {
        try decode(Info.self, try await run(["info", mount.path]))
    }

    static func apply(mount: URL, plan: Plan) async throws -> ApplyResult {
        let file = Paths.temp.appendingPathComponent("plan-\(UUID().uuidString).ini")
        try plan.render().write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        return try decode(ApplyResult.self, try await run(["apply", mount.path, file.path]))
    }

    static func restore(mount: URL, backup: URL) async throws {
        _ = try await run(["restore", mount.path, backup.path])
    }

    static func orphans(mount: URL, remove: Bool) async throws -> Orphans {
        try decode(Orphans.self, try await run(["orphans", mount.path] + (remove ? ["--remove"] : [])))
    }

    static func initFakeIPod(at mount: URL, model: String = "xC293", name: String = "TEST IPOD", guid: String = "0x000A27001A2B3C4D") async throws {
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        _ = try await run(["init", mount.path, model, name, guid])
    }

    // MARK: - План змін (формат GKeyFile, який читає помічник)

    struct Plan {
        var backupDir: String?
        private(set) var groups: [(String, [(String, String)])] = []
        var isEmpty: Bool { groups.isEmpty }

        mutating func add(_ group: String, _ values: [(String, String)]) { groups.append((group, values)) }

        static func esc(_ v: String) -> String {
            var s = v.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")
                .replacingOccurrences(of: "\t", with: "\\t")
            if s.hasPrefix(" ") { s = "\\s" + s.dropFirst() }
            return s
        }

        func render() -> String {
            var out = "[plan]\n"
            if let b = backupDir { out += "backup=\(Self.esc(b))\n" }
            for (g, values) in groups {
                out += "\n[\(g)]\n"
                for (k, v) in values { out += "\(k)=\(Self.esc(v))\n" }
            }
            return out
        }
    }

    /// Поля тегів для плану (додавання й зміни).
    /// «2026-12-25» → секунди з 1970 (полудень, щоб не з'їхати на день через часовий пояс).
    static func releaseEpoch(_ s: String) -> Int? {
        guard s.count == 10 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        guard let d = f.date(from: s + " 12:00") else { return nil }
        return Int(d.timeIntervalSince1970)
    }

    static func releaseString(_ epoch: Int) -> String {
        guard epoch > 0 else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    static func tagFields(_ t: TrackTags, kind: MediaKind) -> [(String, String)] {
        var f: [(String, String)] = [
            ("title", t.title), ("artist", t.artist), ("album", t.album), ("albumArtist", t.albumArtist),
            ("genre", t.genre),
            ("year", String(Int(t.year.prefix(4)) ?? 0)),
            ("track", String(t.trackNumber)), ("trackCount", String(t.trackCount)),
            ("disc", String(t.discNumber)), ("discCount", String(t.discCount)),
            ("compilation", t.compilation ? "1" : "0"),
            ("media", kind.podMedia),
            ("remember", kind.remembersPosition ? "1" : "0"),
            ("gapless", t.gapless && kind == .music ? "1" : "0")
        ]
        if kind.isVideo || kind == .podcast || kind == .audiobook { f.append(("description", t.summary)) }
        if kind == .audiobook { f.append(("composer", t.narrator)) }
        if let r = releaseEpoch(t.releaseDate) { f.append(("released", String(r))) }
        if kind == .tvShow {
            f += [("tvShow", t.tvShow), ("season", String(t.season)), ("episode", String(t.episode)),
                  ("tvEpisode", t.season > 0 && t.episode > 0 ? String(format: "S%02dE%02d", t.season, t.episode) : "")]
        }
        return f
    }

    // MARK: - Підготовка iPod: ідентифікатор і модель

    /// iPod Classic приймає базу лише з підписом, для якого потрібні FirewireGuid і модель у файлі SysInfo.
    /// FirewireGuid у Classic — це серійний номер USB-пристрою. Повертає опис того, що дописано.
    @discardableResult
    static func prepareDevice(mount: URL, defaultModel: String) throws -> String? {
        let dev = mount.appendingPathComponent("iPod_Control/Device", isDirectory: true)
        try? FileManager.default.createDirectory(at: dev, withIntermediateDirectories: true)
        let sysinfo = dev.appendingPathComponent("SysInfo")
        let text = (try? String(contentsOf: sysinfo, encoding: .utf8)) ?? (try? String(contentsOf: sysinfo, encoding: .isoLatin1)) ?? ""
        let extended = (try? String(contentsOf: dev.appendingPathComponent("SysInfoExtended"), encoding: .utf8)) ?? ""
        var additions: [String] = []
        let hasGuid = text.contains("FirewireGuid:") || extended.contains("FireWireGUID")
        if !hasGuid {
            let serials = iPodUSBSerials()
            guard let serial = serials.first else {
                throw Failure.failed("Не вдалося прочитати ідентифікатор iPod (FirewireGuid). Перепідключи iPod кабелем напряму, без перехідників, і спробуй ще раз.")
            }
            additions.append("FirewireGuid: 0x\(serial)")
        }
        let hasModel = text.contains("ModelNumStr:") || extended.contains("<key>ModelNumStr</key>")
        if !hasModel { additions.append("ModelNumStr: x\(defaultModel)") }
        guard !additions.isEmpty else { return nil }
        var newText = text
        if !newText.isEmpty && !newText.hasSuffix("\n") { newText += "\n" }
        newText += additions.joined(separator: "\n") + "\n"
        do { try newText.write(to: sysinfo, atomically: false, encoding: .utf8) }
        catch { throw Failure.failed("Не вдалося записати SysInfo на iPod: \(error.localizedDescription)") }
        return additions.joined(separator: ", ")
    }

    /// Серійні номери підключених iPod (у Classic це і є FirewireGuid: 16 шістнадцяткових цифр).
    static func iPodUSBSerials() -> [String] {
        var result: [String] = []
        for cls in ["IOUSBHostDevice", "IOUSBDevice"] {
            var iter: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &iter) == KERN_SUCCESS else { continue }
            var dev = IOIteratorNext(iter)
            while dev != 0 {
                func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(dev, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
                let vendor = (prop("idVendor") as? NSNumber)?.intValue ?? 0
                let product = (prop("USB Product Name") as? String) ?? (prop("kUSBProductString") as? String) ?? ""
                let serial = ((prop("USB Serial Number") as? String) ?? (prop("kUSBSerialNumberString") as? String) ?? "").trimmed
                let hex = serial.uppercased().filter { $0.isHexDigit }
                if vendor == 0x05AC, product.lowercased().contains("ipod"), hex.count == 16, hex.count == serial.count, !result.contains(hex) {
                    result.append(hex)
                }
                IOObjectRelease(dev)
                dev = IOIteratorNext(iter)
            }
            IOObjectRelease(iter)
            if !result.isEmpty { break }
        }
        return result
    }

    // MARK: - Обкладинки

    /// Сирі пікселі RGB (квадрат side×side) для помічника: так не потрібні модулі JPEG/PNG усередині libgpod.
    static func rawRGB(from imageData: Data, side: Int = 480, fit: Bool = false) -> (path: String, width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let w = side, h = side
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Музика: з обрізанням до квадрата (як iTunes). Постер відео (2:3): вписуємо цілим, по боках чорне.
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let scale = fit ? min(CGFloat(w) / iw, CGFloat(h) / ih) : max(CGFloat(w) / iw, CGFloat(h) / ih)
        let dw = iw * scale, dh = ih * scale
        ctx.draw(img, in: CGRect(x: (CGFloat(w) - dw) / 2, y: (CGFloat(h) - dh) / 2, width: dw, height: dh))
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            rgb[i * 3] = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        let url = Paths.temp.appendingPathComponent("cover-\(UUID().uuidString).rgb")
        do { try Data(rgb).write(to: url) } catch { return nil }
        return (url.path, w, h)
    }

    /// Витягує обкладинки з iPod у кеш (PNG). Повертає dbid → шлях до картинки.
    static func exportCovers(mount: URL, into dir: URL, size: Int = 300) async throws -> [String: String] {
        let tmp = Paths.temp.appendingPathComponent("covers-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        struct Reply: Codable { var ok: Bool; var covers: [String: String] }
        let reply = try decode(Reply.self, try await run(["covers", mount.path, tmp.path, String(size)]))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var converted: [String: String] = [:]   // файл rgba → png
        var result: [String: String] = [:]
        for (dbid, name) in reply.covers {
            if let done = converted[name] { result[dbid] = done; continue }
            let base = (name as NSString).deletingPathExtension
            let parts = base.split(separator: "_").last?.split(separator: "x").compactMap { Int($0) } ?? []
            guard parts.count == 2, let data = try? Data(contentsOf: tmp.appendingPathComponent(name)),
                  data.count == parts[0] * parts[1] * 4 else { continue }
            let png = dir.appendingPathComponent(base + ".png")
            if pngFromRGBA(data, width: parts[0], height: parts[1], to: png) {
                converted[name] = png.path
                result[dbid] = png.path
            }
        }
        return result
    }

    static func pngFromRGBA(_ data: Data, width: Int, height: Int, to url: URL) -> Bool {
        guard let provider = CGDataProvider(data: data as CFData),
              let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest)
    }

    // MARK: - Диск

    static func volumeSpace(_ url: URL) -> (capacity: Int64, free: Int64)? {
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let c = v.volumeTotalCapacity, let f = v.volumeAvailableCapacity else { return nil }
        return (Int64(c), Int64(f))
    }

    /// Підключений iPod — диск з папкою iPod_Control.
    static func mountedIPod() -> URL? {
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return vols.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("iPod_Control/iTunes").path) }
            ?? vols.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("iPod_Control").path) }
    }

    static func eject(_ url: URL) throws {
        try NSWorkspace.shared.unmountAndEjectDevice(at: url)
    }
}
