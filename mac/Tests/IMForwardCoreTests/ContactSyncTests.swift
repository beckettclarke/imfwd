import Contacts
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import XCTest
@testable import IMForwardCore

final class ContactSyncTests: XCTestCase {
    func testMatchingOnlyExportsAddressesThatOccurInMessages() {
        let person = CNMutableContact()
        person.givenName = "Taylor"
        person.phoneNumbers = [CNLabeledValue(label: nil, value: CNPhoneNumber(stringValue: "(416) 555-0123"))]
        person.emailAddresses = [CNLabeledValue(label: nil, value: "Taylor@example.com" as NSString),
                                 CNLabeledValue(label: nil, value: "work@example.com" as NSString)]

        var matcher = ContactMatcher(handles: ["+14165550123", "TAYLOR@example.com", "+444165550123", "123"])
        matcher.add(person)
        XCTAssertEqual(Set(matcher.matches.keys), ["+14165550123", "TAYLOR@example.com"])
        XCTAssertEqual(matcher.matches["+14165550123"]?.name, "Taylor")
        XCTAssertNil(matcher.matches["+14165550123"]?.photo)

        let shared = CNMutableContact()
        shared.givenName = "Jordan"
        shared.phoneNumbers = person.phoneNumbers
        matcher.add(shared)
        XCTAssertNil(matcher.matches["+14165550123"])
        XCTAssertEqual(matcher.matches["TAYLOR@example.com"]?.name, "Taylor")
    }

    func testSmallJPEGAndUnreadablePhoto() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 600, height: 300, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let jpeg = try XCTUnwrap(ContactCard.thumbnail(data as Data))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 96)
        XCTAssertEqual(image.height, 48)
        XCTAssertNil(ContactCard.thumbnail(Data("invalid".utf8)))
    }

    func testContactChangesAndRevocationDoNotRewriteMessages() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }
        let path = output.appendingPathComponent("fixture.db").path
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &database), SQLITE_OK)
        let sql = """
            create table chat (chat_identifier text, display_name text, service_name text);
            create table handle (id text);
            create table message (handle_id integer, is_from_me integer, date integer, text text);
            create table chat_message_join (chat_id integer, message_id integer);
            insert into chat values ('iMessage;-;+14165550123', '', 'iMessage');
            insert into chat values ('chat123', 'Family', 'iMessage');
            insert into handle values ('family@example.com'), ('unused@example.com');
            insert into message values (0, 1, 1, 'Hello'), (1, 0, 2, 'Hi'), (2, 0, 3, 'Unlinked');
            insert into chat_message_join values (1, 1), (2, 2);
            """
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(database)
        let db = try ChatDB(path: path)
        var allowed = false
        var name = "Taylor"
        let read: (Set<String>) throws -> [String: ContactCard] = { handles in
            XCTAssertTrue(allowed)
            XCTAssertTrue(handles.contains("+14165550123"))
            XCTAssertTrue(handles.contains("family@example.com"))
            XCTAssertFalse(handles.contains("unused@example.com"))
            return ["+14165550123": ContactCard(name: name, photo: Data([1, 2, 3]))]
        }
        let sync = ContactSync(canRead: { allowed }, read: read)
        let exporter = try Exporter(db: db, output: output, contacts: sync)
        let index = output.appendingPathComponent("index.json")
        let contacts = output.appendingPathComponent("chats/contacts.json")
        let chunk = output.appendingPathComponent("chats/1/000001.jsonl")

        XCTAssertEqual(try exporter.run().messages, 2)
        XCTAssertNil(try IndexRecord.load(from: index).contactRevision)
        XCTAssertFalse(FileManager.default.fileExists(atPath: contacts.path))
        let original = try Data(contentsOf: chunk)

        allowed = true
        XCTAssertEqual(try exporter.run().messages, 0)
        let revision = try XCTUnwrap(IndexRecord.load(from: index).contactRevision)
        let first = try Data(contentsOf: contacts)
        XCTAssertEqual(try JSONDecoder().decode([String: ContactCard].self, from: first)["+14165550123"]?.name, name)
        let second = ContactSync(canRead: { allowed }, read: read)
        _ = try Exporter(db: db, output: output, contacts: second).run()
        XCTAssertEqual(try IndexRecord.load(from: index).contactRevision, revision)

        name = "Morgan"
        let changed = ContactSync(canRead: { allowed }, read: read)
        _ = try Exporter(db: db, output: output, contacts: changed).run()
        XCTAssertNotEqual(try IndexRecord.load(from: index).contactRevision, revision)
        XCTAssertNotEqual(try Data(contentsOf: contacts), first)

        let unavailable = ContactSync(canRead: { true }, read: { _ in throw CocoaError(.fileReadUnknown) })
        let failed = try Exporter(db: db, output: output, contacts: unavailable).run()
        XCTAssertTrue(failed.contactSyncFailed)
        XCTAssertNotNil(try IndexRecord.load(from: index).contactRevision)

        allowed = false
        _ = try exporter.run()
        XCTAssertNil(try IndexRecord.load(from: index).contactRevision)
        XCTAssertEqual(try Data(contentsOf: contacts), Data("{}".utf8))
        XCTAssertEqual(try Data(contentsOf: chunk), original)
    }
}
