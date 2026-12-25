import XCTest
@testable import PodDrop

/// Живі запити до Apple Music і Deezer (у CI окремим кроком, не блокують збірку).
final class CatalogLiveTests: XCTestCase {
    func dump(_ a: CatalogAlbum) {
        print("КАТАЛОГ \(a.source): «\(a.title)» — \(a.artist), \(a.year), \(a.genre), треків \(a.tracks.count), дисків \(a.discCount)")
        for t in a.tracks { print("  \(t.disc)-\(t.number). \(t.title) — \(t.artist) [\(Int(t.duration)) с]") }
    }

    func testBullyDeluxeFromApple() async throws {
        let a = await Catalogs.Apple.findAlbum(artist: "Kanye West", album: "Bully (Deluxe)", items: [(title: "Bully", duration: 0)])
        let album = try XCTUnwrap(a, "Bully (Deluxe) не знайдено в Apple Music")
        dump(album)
        XCTAssertEqual(album.source, "Apple Music")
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
