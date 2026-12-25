import XCTest
@testable import PodDrop

final class TagPolisherTests: XCTestCase {
    func t(_ title: String, _ artist: String, album: String = "A", albumArtist: String = "") -> TrackTags {
        var x = TrackTags(); x.title = title; x.artist = artist; x.album = album; x.albumArtist = albumArtist; return x
    }

    func testFeatAlwaysSplits() {
        let r = TagPolisher.polish(t("Song", "Kanye West feat. Jay-Z & Rihanna"), kind: .music)
        XCTAssertEqual(r.artist, "Kanye West")
        XCTAssertEqual(r.title, "Song (feat. Jay-Z & Rihanna)")
    }

    func testAllGuestsGoToTitle() {
        // Правило Paul: у виконавці тільки головний, гості — у назву.
        let r1 = TagPolisher.polish(t("Carnival", "Ye & Ty Dolla $ign", album: "Vultures 1", albumArtist: "Ye"), kind: .music)
        XCTAssertEqual(r1.artist, "Ye"); XCTAssertEqual(r1.title, "Carnival (feat. Ty Dolla $ign)")
        let r2 = TagPolisher.polish(t("S", "Ye, Travis Scott & Future"), kind: .music)
        XCTAssertEqual(r2.artist, "Ye"); XCTAssertEqual(r2.title, "S (feat. Travis Scott & Future)")
        XCTAssertEqual(TagPolisher.polish(t("S", "Ye x Travis Scott"), kind: .music).artist, "Ye")
        XCTAssertEqual(TagPolisher.polish(t("S", "Ye; Travis Scott"), kind: .music).artist, "Ye")
        XCTAssertEqual(TagPolisher.polish(t("S", "Ye with Travis Scott"), kind: .music).artist, "Ye")
        // Гурти не чіпаємо.
        XCTAssertEqual(TagPolisher.polish(t("S", "Simon & Garfunkel"), kind: .music).artist, "Simon & Garfunkel")
        XCTAssertEqual(TagPolisher.polish(t("S", "Earth, Wind & Fire"), kind: .music).artist, "Earth, Wind & Fire")
        XCTAssertEqual(TagPolisher.polish(t("S", "Bob Marley & The Wailers"), kind: .music).artist, "Bob Marley & The Wailers")
        XCTAssertEqual(TagPolisher.polish(t("S", "AC/DC"), kind: .music).artist, "AC/DC")
    }

    func testLibraryDoesNotConfirmItsOwnDuos() {
        // Раніше «Ye & Ty Dolla $ign», що трапляється кілька разів, вважався окремим виконавцем і не ділився.
        let items: [(id: String, tags: TrackTags, kind: MediaKind)] = [
            ("1", t("Talking", "Ye & North West", album: "Vultures 1", albumArtist: "Ye"), .music),
            ("2", t("Carnival", "Ye & Ty Dolla $ign", album: "Vultures 1", albumArtist: "Ye & Ty Dolla $ign"), .music),
            ("3", t("Back to Me", "Ye & Ty Dolla $ign", album: "Vultures 1", albumArtist: "Ye"), .music)
        ]
        let r = TagPolisher.polishLibrary(items)
        XCTAssertEqual(r["1"]?.artist, "Ye")
        XCTAssertEqual(r["3"]?.artist, "Ye")
        XCTAssertEqual(r["3"]?.title, "Back to Me (feat. Ty Dolla $ign)")
    }

    func testDuoAlbumArtistStaysDuo() {
        let r = TagPolisher.polish(t("Otis", "JAY-Z & Kanye West", album: "Watch the Throne", albumArtist: "JAY-Z & Kanye West"), kind: .music, known: ["kanyewest", "jayz"])
        XCTAssertEqual(r.artist, "JAY-Z & Kanye West")
    }

    func testTitleFeatNormalized() {
        XCTAssertEqual(TagPolisher.polish(t("Song [ft. X]", "A"), kind: .music).title, "Song (feat. X)")
        XCTAssertEqual(TagPolisher.polish(t("Song ft. X", "A"), kind: .music).title, "Song (feat. X)")
    }

    func testCharacters() {
        XCTAssertEqual(TagPolisher.normalizeChars("Don\u{2019}t  Stop\u{00A0}( Live )"), "Don't Stop (Live)")
        XCTAssertEqual(TagPolisher.normalizeChars("«Океан» \u{200B}Ельзи"), "«Океан» Ельзи")
    }

    func testCaseKeptForCanonicalNames() {
        XCTAssertEqual(TagPolisher.polish(t("HUMBLE.", "Kendrick Lamar", album: "DAMN."), kind: .music).album, "DAMN.")
        XCTAssertTrue(TagCleaner.looksLikeAcronym("ABBA"))
    }

    func testLibraryUnify() {
        let items: [(id: String, tags: TrackTags, kind: MediaKind)] = [
            ("1", t("a", "Океан Ельзи", album: "Земля", albumArtist: "Океан Ельзи"), .music),
            ("2", t("b", "ОКЕАН ЕЛЬЗИ", album: "Земля", albumArtist: "Океан Ельзи"), .music),
            ("3", t("c", "Океан Ельзи", album: "ЗЕМЛЯ", albumArtist: "Океан Ельзи"), .music)
        ]
        let r = TagPolisher.polishLibrary(items)
        XCTAssertEqual(r["2"]?.artist, "Океан Ельзи")
        XCTAssertEqual(r["3"]?.album, "Земля")
        XCTAssertNil(r["1"])
    }

    func testEpisodeParsing() {
        let e = TagCleaner.parseEpisode("Breaking Bad - S01E03 - ...And the Bag's in the River")
        XCTAssertEqual(e?.show, "Breaking Bad")
        XCTAssertEqual(e?.season, 1)
        XCTAssertEqual(e?.episode, 3)
        XCTAssertNil(TagCleaner.parseEpisode("Just a movie 2019"))
    }
}
