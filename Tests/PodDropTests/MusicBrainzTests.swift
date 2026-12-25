import XCTest
@testable import PodDrop

/// Живий запит до MusicBrainz (запускається на GitHub при кожній збірці).
final class MusicBrainzTests: XCTestCase {
    /// MusicBrainz обмежує запити зі спільних адрес GitHub; якщо він зайнятий — тест пропускаємо.
    func mb<T>(_ f: () async throws -> T) async throws -> T {
        do { return try await f() } catch HTTPError.status(let c) where c == 503 || c == 429 { throw XCTSkip("MusicBrainz зайнятий (\(c))") }
    }

    func album(title: String, artist: String) async throws -> TrackTags {
        let recs = try await mb { try await MusicBrainz.searchRecording(title: title, artist: artist) }
        let best = try XCTUnwrap(MusicBrainz.bestAlbumMatch(recs, title: title, artist: artist))
        let ids = [best.recordingID] + best.recordingIDs.filter { $0 != best.recordingID }.sorted()
        if let g = await MusicBrainz.bestReleaseGroup(recordingIDs: ids),
           let c = try await mb({ try await MusicBrainz.canonicalAlbumTrack(groupID: g, recordingIDs: best.recordingIDs, title: title) }) {
            return TagCleaner.clean(c.1, kind: .music)
        }
        for rid in best.releaseIDs.prefix(5) {
            let rel = try await mb { try await MusicBrainz.release(rid) }
            if let t = MusicBrainz.tags(for: best.recordingID, in: rel) { return TagCleaner.clean(t, kind: .music) }
        }
        XCTFail("реліз не знайдено"); return TrackTags()
    }

    func testSmoothCriminalIsOnBad() async throws {
        let t = try await album(title: "Smooth Criminal", artist: "Michael Jackson")
        print("Smooth Criminal →", t.album, t.year, "трек", t.trackNumber, "з", t.trackCount)
        XCTAssertEqual(t.album, "Bad")
        XCTAssertEqual(t.title, "Smooth Criminal")
        XCTAssertEqual(t.year, "1987")
    }

    func testBillieJeanIsOnThriller() async throws {
        let t = try await album(title: "Billie Jean", artist: "Michael Jackson")
        print("Billie Jean →", t.album, t.year, "трек", t.trackNumber)
        XCTAssertEqual(t.album, "Thriller")
        XCTAssertEqual(t.year, "1982")
    }

    func testBohemianRhapsody() async throws {
        let t = try await album(title: "Bohemian Rhapsody", artist: "Queen")
        print("Bohemian Rhapsody →", t.album, t.year, "трек", t.trackNumber)
        XCTAssertEqual(t.album, "A Night at the Opera")
    }

    func testVariantSearchFromDirtyName() async throws {
        // Як у Ð²Ð»Ð°ÑÐ½Ð¸Ðº: «Smooth Criminal THIS IS IT» — пошук має дійти до «Smooth Criminal».
        var result: TrackTags?
        for v in TagCleaner.searchVariants("Smooth Criminal THIS IS IT") {
            let recs = try await mb { try await MusicBrainz.searchRecording(title: v, artist: "Michael Jackson") }
            guard let best = MusicBrainz.bestAlbumMatch(recs, title: v, artist: "Michael Jackson"), !best.releaseIDs.isEmpty else { continue }
            let rel = try await mb { try await MusicBrainz.release(best.releaseIDs[0]) }
            result = MusicBrainz.tags(for: best.recordingID, in: rel).map { TagCleaner.clean($0, kind: .music) }
            break
        }
        XCTAssertEqual(result?.album, "Bad")
    }

    func testLyricsFound() async throws {
        let text = await Lyrics.find(artist: "Michael Jackson", title: "Smooth Criminal", album: "Bad", duration: 257)
        XCTAssertNotNil(text, "текст пісні не знайдено")
        let dirty = await Lyrics.find(artist: "Michael Jackson", title: "Smooth Criminal", album: "Smooth Criminal THIS IS IT - Single", duration: 300)
        XCTAssertNotNil(dirty, "текст не знайдено з неточним альбомом")
    }
}
