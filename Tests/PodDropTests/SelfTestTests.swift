import XCTest
@testable import PodDrop

/// Повна самоперевірка на несправжньому iPod (та сама, що запускається з готової програми).
/// Потрібен зібраний помічник: змінна PODSYNC_PATH.
final class SelfTestTests: XCTestCase {
    @MainActor
    func testFullFlowOnFakeIPod() async throws {
        guard PodSync.isAvailable else { throw XCTSkip("Немає помічника podsync (PODSYNC_PATH)") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("poddrop-selftest-\(UUID().uuidString)")
        let ok = await SelfTest.run(in: dir)
        XCTAssertTrue(ok, "Не пройшли перевірки: \(SelfTest.failures.joined(separator: "; "))")
    }
}
