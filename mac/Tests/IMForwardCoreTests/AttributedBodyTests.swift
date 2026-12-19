import XCTest
@testable import IMForwardCore

final class AttributedBodyTests: XCTestCase {
    private func archive(_ text: String) throws -> Data {
        try NSKeyedArchiver.archivedData(
            withRootObject: NSAttributedString(string: text),
            requiringSecureCoding: false
        )
    }

    func testDecodesAttributedString() throws {
        XCTAssertEqual(AttributedBody.text(from: try archive("hello world")), "hello world")
    }

    func testDecodesArrayOfRuns() throws {
        let runs = [NSAttributedString(string: "first "), NSAttributedString(string: "second")]
        let data = try NSKeyedArchiver.archivedData(withRootObject: runs, requiringSecureCoding: false)
        XCTAssertEqual(AttributedBody.text(from: data), "first second")
    }

    func testPreservesNewlines() throws {
        XCTAssertEqual(AttributedBody.text(from: try archive("line one\nline two")), "line one\nline two")
    }

    func testReturnsNilForEmptyBody() throws {
        XCTAssertNil(AttributedBody.text(from: try archive("   ")))
    }

    func testReturnsNilForGarbage() {
        XCTAssertNil(AttributedBody.text(from: Data("not an archive".utf8)))
    }

    // Messages writes attributedBody with NSArchiver, not NSKeyedArchiver.
    private func typedStream(_ text: String) -> Data {
        NSArchiver.archivedData(withRootObject: NSAttributedString(string: text))
    }

    func testDecodesTypedStream() {
        let data = typedStream("hello from messages")
        XCTAssertTrue(AttributedBody.isTypedStream(data))
        XCTAssertEqual(AttributedBody.text(from: data), "hello from messages")
    }

    func testDecodesLongTypedStream() {
        // Past 127 bytes the length switches to a tagged 16-bit value.
        let long = String(repeating: "a long message ", count: 40)
        XCTAssertEqual(AttributedBody.text(from: typedStream(long)), long.trimmingCharacters(in: .whitespaces))
    }

    func testDecodesMultibyteTypedStream() {
        XCTAssertEqual(AttributedBody.text(from: typedStream("café 👋🏽 日本")), "café 👋🏽 日本")
    }

    func testAttachmentPlaceholderIsNotText() {
        XCTAssertNil(AttributedBody.text(from: typedStream("\u{FFFC}")))
        XCTAssertEqual(AttributedBody.text(from: typedStream("\u{FFFC}look at this")), "look at this")
    }
}
