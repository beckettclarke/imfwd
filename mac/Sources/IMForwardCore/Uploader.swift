import Foundation

public struct UploadConfig: Codable, Sendable {
    public let workerUrl: String
    public let uploadKey: String

    public init(workerUrl: String, uploadKey: String) {
        self.workerUrl = workerUrl
        self.uploadKey = uploadKey
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".imforward/config.json")
    }

    /// Nil when the app is running local-only, which is the default until
    /// `worker/setup.sh` has provisioned an account.
    public static func load(from url: URL = UploadConfig.defaultURL) -> UploadConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(UploadConfig.self, from: data)
    }
}

public enum UploadError: Error, CustomStringConvertible {
    case rejected(status: Int)

    public var description: String {
        switch self {
        case .rejected(let status): return "upload rejected with status \(status)"
        }
    }
}

/// Pushes exported chunks to the Worker, which writes them to R2.
///
/// Going through the Worker rather than talking to R2 directly is what keeps
/// the setup to one credential: no Cloudflare account id, no R2 API token, no
/// request signing. Only files whose size or mtime changed are re-sent, so a
/// sync that found nothing new costs zero requests.
public final class Uploader: @unchecked Sendable {
    private let config: UploadConfig
    private let root: URL
    private let cacheURL: URL
    private let session: URLSession

    public init(config: UploadConfig, root: URL) {
        self.config = config
        // The enumerator hands back symlink-resolved URLs, so root has to match
        // or every key gains a stray directory prefix.
        self.root = root.resolvingSymlinksInPath()
        self.cacheURL = root.appendingPathComponent(".uploaded.json")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: configuration)
    }

    /// Returns the number of objects pushed. `progress` gets (done, total)
    /// over the files that actually need sending.
    public func sync(progress: ((Int, Int) -> Void)? = nil) throws -> Int {
        var cache = loadCache()
        var pending: [(file: URL, key: String, stamp: String)] = []
        for file in try files() {
            let key = relativePath(of: file)
            let stamp = try fingerprint(of: file)
            if cache[key] != stamp { pending.append((file, key, stamp)) }
        }

        progress?(0, pending.count)
        var uploaded = 0
        do {
            for item in pending {
                try put(key: item.key, data: Data(contentsOf: item.file))
                cache[item.key] = item.stamp
                uploaded += 1
                progress?(uploaded, pending.count)
                // A first upload runs for minutes; checkpoint so an interrupted
                // one resumes instead of starting over.
                if uploaded % 100 == 0 { try? save(cache) }
            }
        } catch {
            try? save(cache)
            throw error
        }

        try save(cache)
        return uploaded
    }

    private func put(key: String, data: Data) throws {
        var request = URLRequest(url: uploadURL(for: key))
        request.httpMethod = "PUT"
        request.setValue(config.uploadKey, forHTTPHeaderField: "X-IMForward-Key")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let semaphore = DispatchSemaphore(value: 0)
        var failure: Error?
        var status = 0

        let task = session.uploadTask(with: request, from: data) { _, response, error in
            if let error {
                failure = error
            } else if let http = response as? HTTPURLResponse {
                status = http.statusCode
            }
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()

        if let failure { throw failure }
        guard (200..<300).contains(status) else { throw UploadError.rejected(status: status) }
    }

    private func uploadURL(for key: String) -> URL {
        let base = config.workerUrl.hasSuffix("/")
            ? String(config.workerUrl.dropLast())
            : config.workerUrl

        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let encoded = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key

        return URL(string: "\(base)/upload/\(encoded)") ?? URL(string: base)!
    }

    private func files() throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return [] }

        var out: [URL] = []
        var index: URL?
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let key = relativePath(of: url)
            if key == "index.json" {
                index = url
            } else if key == "chats/contacts.json" || (key.hasPrefix("chats/") && url.pathExtension == "jsonl") {
                out.append(url)
            }
        }
        // Advertise the new contact revision only after its object is available.
        if let index { out.append(index) }
        return out
    }

    private func relativePath(of url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().path
        return String(resolved.dropFirst(root.path.count + 1))
    }

    private func fingerprint(of url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values.fileSize ?? 0
        let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        if url.lastPathComponent == "contacts.json" || url.lastPathComponent == "index.json" {
            return "\(size)-\(modified)"
        }
        return "\(size)-\(Int(modified))"
    }

    private func loadCache() -> [String: String] {
        guard let data = try? Data(contentsOf: cacheURL) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func save(_ cache: [String: String]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(cache).write(to: cacheURL, options: .atomic)
    }
}
