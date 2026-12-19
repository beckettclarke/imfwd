import Foundation

/// Message bodies on modern macOS live in `attributedBody`, not `text`, and
/// decoding them is where most reader bugs live.
///
/// Messages writes them with the legacy `NSArchiver` "typedstream" format
/// (the blob starts with `\u{04}\u{0B}streamtyped`), not a keyed archive.
/// `NSUnarchiver` could read it, but it raises an Objective-C exception on
/// anything it dislikes, which Swift cannot catch and which would take the
/// daemon down. So the string is lifted out by hand: the archive stores the
/// attributed string's backing `NSString` as a `+` (byte string) field with a
/// typedstream-encoded length.
///
/// Keyed archives are still accepted, walked through the decoded object graph.
public enum AttributedBody {
    private static let maxDepth = 24
    private static let typedStreamMagic = Data("streamtyped".utf8)

    public static func text(from data: Data) -> String? {
        let decoded = (isTypedStream(data) ? typedStreamText(data) : decode(data))?
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let decoded, !decoded.isEmpty { return decoded }
        return nil
    }

    static func isTypedStream(_ data: Data) -> Bool {
        data.prefix(16).range(of: typedStreamMagic) != nil
    }

    /// Finds the first `NSString` class reference, then its `+` field.
    static func typedStreamText(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = [UInt8]("NSString".utf8)
        guard let start = find(marker, in: bytes) else { return nil }

        var cursor = start + marker.count
        let limit = min(bytes.count, cursor + 16)
        while cursor < limit, bytes[cursor] != UInt8(ascii: "+") { cursor += 1 }
        guard cursor < limit else { return nil }
        cursor += 1

        guard let length = readLength(bytes, &cursor),
              length > 0, cursor + length <= bytes.count
        else { return nil }
        return String(decoding: bytes[cursor..<(cursor + length)], as: UTF8.self)
    }

    /// Typedstream integers: a signed byte, or a tag followed by a wider
    /// little-endian value (-127 → 16-bit, -126 → 32-bit).
    private static func readLength(_ bytes: [UInt8], _ cursor: inout Int) -> Int? {
        guard cursor < bytes.count else { return nil }
        let tag = bytes[cursor]
        cursor += 1

        func little(_ width: Int) -> Int? {
            guard cursor + width <= bytes.count else { return nil }
            var value = 0
            for offset in 0..<width { value |= Int(bytes[cursor + offset]) << (8 * offset) }
            cursor += width
            return value
        }

        switch tag {
        case 0x81: return little(2)
        case 0x82: return little(4)
        case 0..<0x80: return Int(tag)
        default: return nil
        }
    }

    private static func find(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        for index in 0...(haystack.count - needle.count)
        where haystack[index] == needle[0] && Array(haystack[index..<(index + needle.count)]) == needle {
            return index
        }
        return nil
    }

    static func decode(_ data: Data) -> String? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = false
        return collect(unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey), depth: 0)
    }

    private static func collect(_ object: Any?, depth: Int) -> String? {
        guard depth < maxDepth else { return nil }

        switch object {
        case let attributed as NSAttributedString:
            return attributed.string
        case let string as String:
            return string
        case let array as [Any]:
            return array.compactMap { collect($0, depth: depth + 1) }.joined()
        case let dictionary as [String: Any]:
            // Keyed archives store a run's text under "NSString"; some older
            // writers use "NS.string" instead.
            for key in ["NSString", "NS.string"] {
                if let value = dictionary[key], let text = collect(value, depth: depth + 1) {
                    return text
                }
            }
            return nil
        default:
            return nil
        }
    }
}
