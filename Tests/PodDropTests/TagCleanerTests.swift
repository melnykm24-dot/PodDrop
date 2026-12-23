import XCTest
@testable import PodDrop

final class TagCleanerTests: XCTestCase {
    /// Імітує імпорт файлу без тегів: розбір назви файлу + чистка.
    func fromFile(_ name: String) -> TrackTags {
        let p = TagReader.parseFileName(name)
        var t = TrackTags()
        t.title = p.title; t.artist = p.artist; t.trackNumber = p.track
        return TagCleaner.clean(t, kind: .music)
    }

    func check(_ name: String, artist: String, title: String, file: StaticString = #filePath, line: UInt = #line) {
        let t = fromFile(name)
        XCTAssertEqual(t.artist, artist, "виконавець для «\(name)»", file: file, line: line)
        XCTAssertEqual(t.title, title, "назва для «\(name)»", file: file, line: line)
    }

    func testSmoothCriminalVariants() {
        check("Michael Jackson - Smooth Criminal (Official Video) [h_D3VFfhvs4]", artist: "Michael Jackson", title: "Smooth Criminal")
        check("Michael Jackson - Smooth Criminal THIS IS IT", artist: "Michael Jackson", title: "Smooth Criminal")
        check("Michael Jackson - Smooth Criminal - THIS IS IT (HD)", artist: "Michael Jackson", title: "Smooth Criminal")
        check("Michael Jackson - Smooth Criminal (THIS IS IT) [Lyrics]", artist: "Michael Jackson", title: "Smooth Criminal")
        check("01. Michael Jackson - Smooth Criminal [HD]", artist: "Michael Jackson", title: "Smooth Criminal")
        check("Michael_Jackson_-_Smooth_Criminal_(HQ)", artist: "Michael Jackson", title: "Smooth Criminal")
        check("MICHAEL JACKSON - SMOOTH CRIMINAL (2012 Remaster)", artist: "Michael Jackson", title: "Smooth Criminal")
        check("Michael Jackson - Smooth Criminal (Official Video) | 4K", artist: "Michael Jackson", title: "Smooth Criminal")
        check("Michael Jackson - Smooth Criminal (Audio)", artist: "Michael Jackson", title: "Smooth Criminal")
        check("Michael Jackson - Smooth Criminal 320 kbps", artist: "Michael Jackson", title: "Smooth Criminal")
    }

    func testFeatAndKeepers() {
        check("Kanye West ft. Lupe Fiasco - Touch the Sky", artist: "Kanye West", title: "Touch the Sky (feat. Lupe Fiasco)")
        check("Daft Punk - One More Time (Radio Edit)", artist: "Daft Punk", title: "One More Time (Radio Edit)")
        check("Calvin Harris - Summer (Official Video) feat. Someone", artist: "Calvin Harris", title: "Summer (feat. Someone)")
    }

    func testEmbeddedTagsWithUploader() {
        var t = TrackTags()
        t.artist = "michaeljacksonVEVO"
        t.title = "Michael Jackson - Smooth Criminal (Official Music Video)"
        let c = TagCleaner.clean(t, kind: .music)
        XCTAssertEqual(c.artist, "Michael Jackson")
        XCTAssertEqual(c.title, "Smooth Criminal")
    }

    func testSearchVariants() {
        let v = TagCleaner.searchVariants("Smooth Criminal THIS IS IT")
        XCTAssertTrue(v.contains("Smooth Criminal"), "\(v)")
    }

    func testSingleAlbumWhenNoAlbum() {
        let t = fromFile("Michael Jackson - Smooth Criminal")
        XCTAssertEqual(t.album, "Smooth Criminal - Single")
        XCTAssertEqual(t.albumArtist, "Michael Jackson")
    }
}
