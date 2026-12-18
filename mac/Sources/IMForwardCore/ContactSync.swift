import Contacts
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ContactCard: Codable, Equatable {
    let name: String
    let photo: Data?

    // Ask Contacts only for its thumbnail. Bound the output even if a provider
    // returns a larger image, and re-encode without the original metadata.
    static func thumbnail(_ data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }

        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let compression = [kCGImageDestinationLossyCompressionQuality: 0.72]
        CGImageDestinationAddImage(destination, image, compression as CFDictionary)
        return CGImageDestinationFinalize(destination) ? bytes as Data : nil
    }
}

/// Lookup is normalized locally. Only addresses in the archive become keys,
/// never the other phone numbers, emails or identifiers from a person's card.
struct ContactMatcher {
    private let addresses: [String: [String]]
    private var ambiguous = Set<String>()
    private(set) var matches: [String: ContactCard] = [:]

    init(handles: Set<String>) {
        addresses = Dictionary(grouping: handles, by: Self.key)
    }

    private static func key(_ address: String) -> String {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.contains("@") { return value }
        guard value.allSatisfy({ $0.isNumber || $0.isWhitespace || "+().-".contains($0) }) else { return "" }
        var digits = value.filter(\.isNumber)
        if digits.hasPrefix("00") { digits.removeFirst(2) }
        // Match North American local formatting without guessing by suffix.
        if digits.count == 11, digits.first == "1" { digits.removeFirst() }
        return digits.count >= 7 ? digits : ""
    }

    mutating func add(_ contact: CNContact) {
        let phones = contact.phoneNumbers.map { $0.value.stringValue }
        let emails = contact.emailAddresses.map { $0.value as String }
        let keys = Set((phones + emails).map(Self.key))
        let handles = keys.filter { !$0.isEmpty }.flatMap { addresses[$0] ?? [] }
        guard !handles.isEmpty else { return }

        let name = [CNContactFormatter.string(from: contact, style: .fullName) ?? "",
                    contact.nickname, contact.organizationName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        let photo = contact.thumbnailImageData.flatMap(ContactCard.thumbnail)
        guard !name.isEmpty || photo != nil else { return }
        let card = ContactCard(name: name, photo: photo)
        for handle in handles {
            // Two different contacts can share a phone. Keep the original
            // identifier instead of attributing the conversation to either.
            if matches[handle] != nil { ambiguous.insert(handle) }
            matches[handle] = ambiguous.contains(handle) ? nil : card
        }
    }

    static func read(handles: Set<String>) throws -> [String: ContactCard] {
        guard !handles.isEmpty else { return [:] }
        let request = CNContactFetchRequest(keysToFetch: [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactThumbnailImageDataKey as CNKeyDescriptor
        ])
        var matcher = ContactMatcher(handles: handles)
        try CNContactStore().enumerateContacts(with: request) { contact, _ in
            matcher.add(contact)
        }
        return matcher.matches
    }
}

/// The UI owns the permission prompt. The agent can only read after opt-in.
/// A single object under chats/ works with existing authenticated Workers.
public final class ContactSync {
    public static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "syncContacts") }
        set { UserDefaults.standard.set(newValue, forKey: "syncContacts") }
    }

    public static var hasAccess: Bool {
        CNContactStore.authorizationStatus(for: .contacts) == .authorized
    }

    private let canRead: () -> Bool
    private let read: (Set<String>) throws -> [String: ContactCard]
    private var nextCheck = Date.distantPast

    public convenience init() {
        self.init(canRead: { ContactSync.enabled && ContactSync.hasAccess }, read: ContactMatcher.read)
    }

    init(canRead: @escaping () -> Bool, read: @escaping (Set<String>) throws -> [String: ContactCard]) {
        self.canRead = canRead
        self.read = read
    }

    func update(index: inout IndexRecord, db: ChatDB, schema: Schema, output: URL) throws {
        let url = output.appendingPathComponent("chats/contacts.json")
        if !canRead() {
            nextCheck = .distantPast
            // Overwrite the remote object on the next upload too. Removing a
            // local file alone would leave its last contents in the bucket.
            let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            if (size ?? 0) > 2 {
                try Data("{}".utf8).write(to: url, options: .atomic)
            }
            index.contactRevision = nil
            return
        }

        guard Date() >= nextCheck else { return }
        var handles = Set(index.chats.map { $0.identifier.components(separatedBy: ";").last ?? "" })
        let link = schema.chatLink == .joinTable
            ? "join chat_message_join j on j.message_id = m.ROWID join chat c on c.ROWID = j.chat_id"
            : "join chat c on c.ROWID = m.chat_id"
        let rows = try db.rows("""
            select distinct h.id from handle h join (
                select distinct m.handle_id from message m \(link) where m.is_from_me = 0
            ) used on h.ROWID = used.handle_id
            """)
        handles.formUnion(rows.compactMap { $0["id"]?.string })
        handles.remove("")

        let cards = try read(handles)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(cards)
        let changed = (try? Data(contentsOf: url)) != data
        if changed {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        if cards.isEmpty {
            index.contactRevision = nil
        } else if changed || index.contactRevision == nil {
            index.contactRevision = UUID().uuidString
        }
        nextCheck = Date().addingTimeInterval(300)
    }
}
