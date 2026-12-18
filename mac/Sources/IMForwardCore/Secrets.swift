import Foundation

/// The two secrets the deployment needs, generated once and reused so that
/// re-running setup never invalidates a bookmark link someone already saved.
public enum Secrets {
    public struct Pair: Codable, Sendable {
        public let bookmark: String
        public let uploadKey: String
    }

    public static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".imforward/secrets.json")
    }

    public static func load() -> Pair? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Pair.self, from: data)
    }

    public static func ensure() throws -> Pair {
        if let existing = load() { return existing }

        let pair = Pair(bookmark: token(), uploadKey: token())
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(pair).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        return pair
    }

    private static func token() -> String {
        (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    }
}
