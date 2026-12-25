import XCTest
@testable import PodDrop

/// Живі запити до Apple Music і Deezer (у CI окремим кроком, не блокують збірку).
final class CatalogLiveTests: XCTestCase {
    func dump(_ a: CatalogAlbum) {
        print("КАТАЛОГ \(a.source): «\(a.title)» — \(a.artist), \(a.year), \(a.genre), треків \(a.tracks.count), дисків \(a.discCount)")
        for t in a.tracks { print("  \(t.disc)-\(t.number). \(t.title) — \(t.artist) [\(Int(t.duration)) с]") }
    }

    func testRawAppleSearch() async throws {
        for term in ["Kanye West Bully", "Ye Bully", "Bully"] {
            let url = URL.build("https://itunes.apple.com/search", ["term": term, "entity": "album", "limit": "10"])
            let r = try await HTTP.shared.json(Catalogs.Apple.R.self, url)
            print("КАТАЛОГ пошук «\(term)»: " + r.results.map { "\($0.collectionName ?? "?") — \($0.artistName ?? "?") (\(String(($0.releaseDate ?? "").prefix(4))))" }.joined(separator: "; "))
        }
        let c = await TagSources.searchITunes(artist: "Ye", album: "Bully (Deluxe)", title: "")
        print("КАТАЛОГ джерела тегів для Ye / Bully (Deluxe): " + c.map { "\($0.album) — \($0.artist) \($0.year)" }.joined(separator: "; "))
    }

    func testBullyDeluxeFromApple() async throws {
        let a = await Catalogs.Apple.findAlbum(artist: "Ye", album: "Bully (Deluxe)",
                                               items: ["All the Love", "Bully", "Highs and Lows", "Last Breath", "Damn", "Circles"].map { (title: $0, duration: 0) })
        let album = try XCTUnwrap(a, "Bully (Deluxe) не знайдено в Apple Music")
        dump(album)
        XCTAssertEqual(album.source, "Apple Music")
        XCTAssertEqual(album.artist, "Kanye West")
        XCTAssertEqual(album.year, "2026")
        // Теги, як їх запише програма.
        for tr in album.tracks {
            var t = TrackTags(); t.title = tr.title; t.artist = tr.artist; t.albumArtist = album.artist; t.album = album.title
            let p = TagPolisher.polish(t, kind: .music)
            print("  → \(tr.disc)-\(tr.number). \(p.title) | виконавець: \(p.artist)")
            XCTAssertEqual(p.artist, album.artist, "у виконавці має лишитися тільки виконавець альбому")
        }
    }

    func testThrillerOrder() async throws {
        let a = await Catalogs.findAlbum(artist: "Michael Jackson", album: "Thriller", items: [(title: "Billie Jean", duration: 294), (title: "Beat It", duration: 258)])
        let album = try XCTUnwrap(a)
        dump(album)
        let m = Catalogs.match([(title: "Billie Jean", duration: 294)], to: album)
        let n = try XCTUnwrap(m[0])
        XCTAssertEqual(album.tracks[n].title.lowercased().hasPrefix("billie jean"), true)
    }

    func testDeezerFallback() async throws {
        let a = await Catalogs.Deezer.findAlbum(artist: "Океан Ельзи", album: "Земля", items: [(title: "Обійми", duration: 0)])
        if let a { dump(a) } else { print("Deezer: не знайдено") }
    }
}
