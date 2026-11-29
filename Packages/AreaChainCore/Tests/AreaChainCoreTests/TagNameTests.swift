import Domain
import XCTest

final class TagNameTests: XCTestCase {
    func testNameKeyIgnoresOuterWhitespaceCaseAndWidth() {
        XCTAssertEqual(TagName.normalizedKey(" \tＷＯＲＫ\n "), "work")
        XCTAssertEqual(TagName.normalizedKey("项目　Ａ"), "项目　a")
        XCTAssertNotEqual(TagName.normalizedKey("项目　Ａ"), TagName.normalizedKey("项目 a"))
        XCTAssertEqual(TagName.normalizedKey("\n　 "), "")
    }

    func testNameKeyComposesUnicodeAndKeepsAccentsAndLiteralPunctuation() {
        let composed = TagName.normalizedKey("CafE\u{0301}")
        XCTAssertEqual(Array(composed.utf8), Array("café".utf8))
        XCTAssertNotEqual(composed, TagName.normalizedKey("cafe"))
        XCTAssertEqual(TagName.normalizedKey("#C++"), "#c++")
    }
}
