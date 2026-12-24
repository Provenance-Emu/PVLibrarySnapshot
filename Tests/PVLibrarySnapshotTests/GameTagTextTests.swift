import XCTest
import PVLibrarySnapshot

final class GameTagTextTests: XCTestCase {
    func testTerminalTitle() {
        let text = GameTagText.body(bundleID: "org.example", title: "A;app=other;B=2")
        XCTAssertEqual(text, "app=org.example;title=A;app=other;B=2")
        XCTAssertEqual(GameTagText.fields(text).app, "org.example")
        XCTAssertEqual(GameTagText.fields(text).title, "A;app=other;B=2")
        XCTAssertEqual(GameTagText.fields(";;app= x ;;title=").app, " x ")
        XCTAssertEqual(GameTagText.fields("title=").title, "")
        XCTAssertNil(GameTagText.fields("app=a").title)
    }

    func testLegacyDelimitedFields() {
        let fields = GameTagText.delimitedFields("app=a; app = b ; title = A=B ;other")
        XCTAssertEqual(fields.app, "b")
        XCTAssertEqual(fields.title, "A=B")
        XCTAssertNil(GameTagText.delimitedFields("title=No App").app)
    }

    func testEveryCapacityAcrossShortRecordBoundary() {
        let title = String(repeating: "x", count: 228) + "🕹️e\u{301}👨‍👩‍👧‍👧;B"
        let candidates = (0...title.count).map { length in
            GameTagText.body(bundleID: "id", title: String(title.prefix(length)))
        }
        for capacity in -1...320 {
            let expected = candidates.last { body in
                let payload = 3 + body.utf8.count
                return payload + (payload <= 255 ? 4 : 7) <= capacity
            }
            XCTAssertEqual(GameTagText.fittingBody(bundleID: "id", title: title, availableBytes: capacity), expected)
        }
        XCTAssertNil(GameTagText.fittingBody(bundleID: "id", title: title, availableBytes: Int.min))
    }
}
