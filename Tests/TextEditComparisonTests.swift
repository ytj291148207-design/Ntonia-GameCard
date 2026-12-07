import XCTest
@testable import NtoniaFiles

final class TextEditComparisonTests: XCTestCase {
    func testCanonicallyEquivalentTextStillCountsAsAnEdit() {
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        XCTAssertEqual(composed, decomposed, "Swift string equality is canonically equivalent")
        XCTAssertTrue(TextEditComparison.differs(decomposed, from: composed))
        XCTAssertTrue(TextEditComparison.differs(composed, from: decomposed))
    }

    func testExactTextAndEmptyBuffersAreUnchanged() {
        XCTAssertFalse(TextEditComparison.differs("hello 文件\n", from: "hello 文件\n"))
        XCTAssertFalse(TextEditComparison.differs("", from: ""))
        XCTAssertTrue(TextEditComparison.differs("line\r\n", from: "line\n"))
    }
}
