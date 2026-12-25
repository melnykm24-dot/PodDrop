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
        // Правило Ð²Ð»Ð°ÑÐ½Ð¸Ðº: у виконавці тільки головний, гості — у назву.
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

    func testAlbumArtistIsTheOnlyArtist() {
        // Як в Apple Music: на альбомі Kanye West гість може стояти першим, а Ye — псевдонім.
        let r1 = TagPolisher.polish(t("Song", "Ty Dolla $ign & Kanye West", album: "Bully (Deluxe)", albumArtist: "Kanye West"), kind: .music)
        XCTAssertEqual(r1.artist, "Kanye West"); XCTAssertEqual(r1.title, "Song (feat. Ty Dolla $ign)")
        let r2 = TagPolisher.polish(t("Song", "Ye, Travis Scott & Future", album: "Bully (Deluxe)", albumArtist: "Kanye West"), kind: .music)
        XCTAssertEqual(r2.artist, "Kanye West"); XCTAssertEqual(r2.title, "Song (feat. Travis Scott & Future)")
        // Назва з каталогу вже має фіт — не дублюємо.
        let r3 = TagPolisher.polish(t("Song (feat. Future)", "Kanye West & Future", albumArtist: "Kanye West"), kind: .music)
        XCTAssertEqual(r3.title, "Song (feat. Future)")
    }

    func testCatalogMatchingKeepsCatalogOrder() {
        let album = CatalogAlbum(source: "Apple Music", title: "Bully (Deluxe)", artist: "Kanye West", year: "2026", genre: "Hip-Hop/Rap",
                                 trackCount: 3, discCount: 1, coverURL: nil, tracks: [
            .init(title: "Intro", artist: "Kanye West", number: 1, disc: 1, duration: 60),
            .init(title: "Bully (feat. Someone)", artist: "Kanye West & Someone", number: 2, disc: 1, duration: 200),
            .init(title: "Outro", artist: "Kanye West", number: 3, disc: 1, duration: 120)
        ])
        let m = Catalogs.match([(title: "Outro", duration: 121), (title: "Bully", duration: 199), (title: "Track 01", duration: 60.5)], to: album)
        XCTAssertEqual(m, [2, 1, 0])
        XCTAssertEqual(Catalogs.baseAlbum("Bully (Deluxe)"), Catalogs.baseAlbum("Bully"))
        XCTAssertTrue(Catalogs.artistMatches("Ye", "Kanye West"))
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
        XCTAssertNil(TagCleaner.parseEpisode("Кіборги 2017"))
        func check(_ name: String, _ show: String, _ s: Int, _ e: Int, _ title: String, line: UInt = #line) {
            let r = TagCleaner.parseEpisode(name)
            XCTAssertEqual(r?.show, show, name, line: line)
            XCTAssertEqual(r?.season, s, name, line: line)
            XCTAssertEqual(r?.episode, e, name, line: line)
            XCTAssertEqual(r?.title, title, name, line: line)
        }
        check("Breaking.Bad.S02E05.720p.WEB-DL.x264", "Breaking Bad", 2, 5, "")
        check("The Office 2x03 The Dundies", "The Office", 2, 3, "The Dundies")
        check("Чорнобиль 1 сезон 3 серія", "Чорнобиль", 1, 3, "")
        check("Чорнобиль. Сезон 1, серія 3. Відкрийте наші серця", "Чорнобиль", 1, 3, "Відкрийте наші серця")
        check("Друзі s2 e3", "Друзі", 2, 3, "")
        check("Друзі С02Е03 Назва", "Друзі", 2, 3, "Назва")
        check("Ходячі мерці - Сезон 2 - Серия 4 [LostFilm]", "Ходячі мерці", 2, 4, "")
        check("Сваты 3-й сезон 5-а серія", "Сваты", 3, 5, "")
        check("Witcher.S01E01.The.End's.Beginning.1080p.NF.WEB-DL.DDP5.1", "Witcher", 1, 1, "The End's Beginning")
        check("Show Episode 4 Title", "Show", 0, 4, "Title")
    }

    func testFolderParsing() {
        var f = TagCleaner.parseFolder("AC-DC - Back in Black (1980) [FLAC 24-96 Vinyl]")
        XCTAssertEqual(f.artist, "AC-DC"); XCTAssertEqual(f.album, "Back in Black"); XCTAssertEqual(f.year, "1980")
        XCTAssertEqual(f.editions, ["Vinyl"])
        f = TagCleaner.parseFolder("AC:DC Back in Black 1980 FLAC Vinyl")
        XCTAssertEqual(f.artist, ""); XCTAssertEqual(f.album, "AC/DC Back in Black"); XCTAssertEqual(f.year, "1980")
        f = TagCleaner.parseFolder("Pink Floyd - The Dark Side of the Moon (1973) [SACD]")
        XCTAssertEqual(f.album, "The Dark Side of the Moon"); XCTAssertEqual(f.editions, ["SACD"])
        f = TagCleaner.parseFolder("Queen - Live at Wembley (Live) [1986] MP3 320")
        XCTAssertEqual(f.album, "Live at Wembley (Live)"); XCTAssertEqual(f.year, "1986")
        f = TagCleaner.parseFolder("Океан Ельзи - Земля (2013)")
        XCTAssertEqual(f.artist, "Океан Ельзи"); XCTAssertEqual(f.album, "Земля")
    }

    func testMovieParsing() {
        func check(_ name: String, _ title: String, _ year: String, line: UInt = #line) {
            let r = TagCleaner.parseMovie(name)
            XCTAssertEqual(r.title, title, name, line: line)
            XCTAssertEqual(r.year, year, name, line: line)
        }
        check("Inception.2010.1080p.BluRay.x264-SPARKS", "Inception", "2010")
        check("Кіборги (2017) BDRip 720p", "Кіборги", "2017")
        check("Джон Уік 4 2023 WEB-DL 1080p", "Джон Уік 4", "2023")
        check("2 Fast 2 Furious (2003)", "2 Fast 2 Furious", "2003")
        check("1917.2019.1080p", "1917", "2019")
        check("Blade Runner 2049 (2017) 2160p", "Blade Runner 2049", "2017")
        check("The.Matrix.1999.REMASTERED.1080p", "The Matrix", "1999")
        check("Тіні забутих предків", "Тіні забутих предків", "")
    }
}
