import XCTest
@testable import PodDrop

/// Збирає маленьку штучну базу iTunesDB і перевіряє, що програма її правильно читає.
final class IPodDatabaseTests: XCTestCase {
    func le32(_ v: Int) -> Data { var x = UInt32(v).littleEndian; return Data(bytes: &x, count: 4) }
    func le64(_ v: UInt64) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 8) }

    func chunk(_ tag: String, header: Int, fields: [Int: Data], children: Data, totalIsHeaderOnly: Bool = false) -> Data {
        var h = Data(count: header)
        h.replaceSubrange(0..<4, with: tag.data(using: .ascii)!)
        h.replaceSubrange(4..<8, with: le32(header))
        h.replaceSubrange(8..<12, with: le32(totalIsHeaderOnly ? children.count : header + children.count))
        for (o, v) in fields { h.replaceSubrange(o..<(o + v.count), with: v) }
        return h + children
    }

    func mhod(_ type: Int, _ text: String, utf8: Bool = false) -> Data {
        let body = utf8 ? Data(text.utf8) : text.data(using: .utf16LittleEndian)!
        var payload = Data()
        payload += le32(utf8 ? 2 : 1) + le32(body.count) + le32(0) + le32(0) + body
        return chunk("mhod", header: 24, fields: [12: le32(type)], children: payload)
    }

    func testParseTracksAndPlaylists() throws {
        let mhods = mhod(1, "Smooth Criminal") + mhod(4, "Michael Jackson") + mhod(3, "Bad", utf8: true) + mhod(22, "Michael Jackson")
        let mhit = chunk("mhit", header: 248, fields: [12: le32(4), 16: le32(77), 30: Data([1]), 36: le32(30_000_000),
                                                       40: le32(257_000), 112: le64(0xABCDEF0123456789), 208: le32(1)], children: mhods)
        let mhlt = chunk("mhlt", header: 92, fields: [8: le32(1)], children: mhit, totalIsHeaderOnly: false)
        let sd1 = chunk("mhsd", header: 96, fields: [12: le32(1)], children: mhlt)

        let mhip = chunk("mhip", header: 76, fields: [24: le32(77)], children: Data())
        let master = chunk("mhyp", header: 108, fields: [12: le32(1), 16: le32(1), 20: le32(1)], children: mhod(1, "iPod") + mhip)
        let pl = chunk("mhyp", header: 108, fields: [12: le32(1), 16: le32(1), 20: le32(0)], children: mhod(1, "Улюблене") + mhip)
        let mhlp = chunk("mhlp", header: 92, fields: [8: le32(2)], children: master + pl)
        let sd2 = chunk("mhsd", header: 96, fields: [12: le32(2)], children: mhlp)
        let db = chunk("mhbd", header: 104, fields: [:], children: sd1 + sd2)

        let r = try IPodDatabase.parse(db)
        XCTAssertEqual(r.tracks.count, 1)
        let t = r.tracks[0]
        XCTAssertEqual(t.name, "Smooth Criminal")
        XCTAssertEqual(t.artist, "Michael Jackson")
        XCTAssertEqual(t.album, "Bad")
        XCTAssertEqual(t.duration, 257, accuracy: 0.01)
        XCTAssertTrue(t.compilation)
        XCTAssertEqual(t.persistentID, "ABCDEF0123456789")
        XCTAssertEqual(r.playlists.map(\.name), ["Улюблене"])
        XCTAssertEqual(r.playlists.first?.trackIDs, [t.persistentID])
    }
}
