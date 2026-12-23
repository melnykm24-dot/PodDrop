import XCTest
@testable import PodDrop

/// Живий запит до MusicBrainz (запускається на GitHub при кожній збірці).
final class MusicBrainzTests: XCTestCase {
    func album(title: String, artist: String) async throws -> TrackTags {
        let recs = try await MusicBrainz.searchRecording(title: title, artist: artist)
        let best = try XCTUnwrap(MusicBrainz.bestAlbumMatch(recs, title: title, artist: artist))
        for rid in best.releaseIDs.prefix(5) {
            let rel = try await MusicBrainz.release(rid)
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
    }

    func testBohemianRhapsody() async throws {
        let t = try await album(title: "Bohemian Rhapsody", artist: "Queen")
        print("Bohemian Rhapsody →", t.album, t.year, "трек", t.trackNumber)
        XCTAssertEqual(t.album, "A Night at the Opera")
    }

    func testVariantSearchFromDirtyName() async throws {
        // Як у Paul: «Smooth Criminal THIS IS IT» — пошук має дійти до «Smooth Criminal».
        var result: TrackTags?
        for v in TagCleaner.searchVariants("Smooth Criminal THIS IS IT") {
            let recs = try await MusicBrainz.searchRecording(title: v, artist: "Michael Jackson")
            guard let best = MusicBrainz.bestAlbumMatch(recs, title: v, artist: "Michael Jackson"), !best.releaseIDs.isEmpty else { continue }
            let rel = try await MusicBrainz.release(best.releaseIDs[0])
            result = MusicBrainz.tags(for: best.recordingID, in: rel)
            break
        }
        XCTAssertEqual(result?.album, "Bad")
    }
}
