import Foundation

/// Message bodies on modern macOS are `NSKeyedArchiver` blobs holding an
/// `NSAttributedString`, not plain text. Decoding them is where most reader
/// bugs live.
///
/// The archive is decoded rather than parsed by hand: keyed archives reference
/// their object graph through `CFKeyedArchiverUID`, which is opaque in Swift.
/// Walking the decoded graph also survives roots that are an array of runs or
/// a bare dictionary instead of a single attributed string.
public enum AttributedBody {
    private static let maxDepth = 24

    public static func text(from data: Data) -> String? {
        let decoded = decode(data)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let decoded, !decoded.isEmpty { return decoded }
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
            for key in ["NSString", "NS.string", "NSString"] {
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
