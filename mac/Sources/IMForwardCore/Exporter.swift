import Foundation

public struct ChunkRecord: Codable, Sendable, Equatable {
    public let file: String
    public var count: Int
    public var lastRowid: Int64

    public init(file: String, count: Int, lastRowid: Int64 = 0) {
        self.file = file
        self.count = count
        self.lastRowid = lastRowid
    }
}

public struct ChatRecord: Codable, Sendable, Equatable {
    public let id: Int64
    public let identifier: String
    public let displayName: String
    public let service: String
    public var chunks: [ChunkRecord]

    public var messageCount: Int { chunks.reduce(0) { $0 + $1.count } }

    public init(id: Int64, identifier: String, displayName: String, service: String, chunks: [ChunkRecord]) {
        self.id = id
        self.identifier = identifier
        self.displayName = displayName
        self.service = service
        self.chunks = chunks
    }
}

public struct MessageRecord: Codable, Sendable {
    /// Apple's Core Data epoch (2001-01-01T00:00:00Z) offset to Unix.
    static let appleEpoch: Double = 978_307_200

    public let id: Int64
    /// Unix seconds.
    public let date: Double
    public let fromMe: Bool
    public let handle: String?
    public let text: String
    public let itemType: Int?
    public let groupTitle: String?
    /// True when the message carries a photo or file. Attachments themselves
    /// are not exported; the reader shows a placeholder instead of "No text".
    public var attachment: Bool? = nil
}

public struct IndexRecord: Codable, Sendable, Equatable {
    /// Raised when already-exported chunks must be read again from chat.db.
    /// 2: typedstream bodies decode, and attachments are marked.
    public static let currentVersion = 2

    public var version: Int
    public var generatedAt: String
    public var chats: [ChatRecord]
    public var contactRevision: String?

    public init(version: Int = IndexRecord.currentVersion, generatedAt: String = "", chats: [ChatRecord] = []) {
        self.version = version
        self.generatedAt = generatedAt
        self.chats = chats
    }

    public static func load(from url: URL) throws -> IndexRecord {
        try JSONDecoder().decode(IndexRecord.self, from: Data(contentsOf: url))
    }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

public struct ExportStats: Sendable {
    public var chats = 0
    public var messages = 0
    public var contactSyncFailed = false
}

/// Incremental, append-only exporter.
///
/// Each chat becomes a directory of immutable JSONL chunks. A run only asks the
/// database for rows newer than that chat's cursor, so waking the Mac after a
/// week costs one small query per active chat rather than a full re-scan.
public final class Exporter: @unchecked Sendable {
    public let db: ChatDB
    public let schema: Schema
    public let output: URL
    public let chunkSize: Int
    private let contacts: ContactSync
    /// Called with (chats read, chats in total) as the export goes.
    public var progress: ((Int, Int) -> Void)?

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    public init(db: ChatDB, output: URL, chunkSize: Int = 500, contacts: ContactSync = ContactSync()) throws {
        self.db = db
        self.schema = try Schema.probe(db)
        self.output = output
        self.chunkSize = chunkSize
        self.contacts = contacts
    }

    public func run() throws -> ExportStats {
        guard schema.chatLink != .none else {
            throw ChatDBError.schemaUnsupported("message has neither chat_id nor chat_message_join")
        }

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let indexURL = output.appendingPathComponent("index.json")
        // A corrupt index is fatal on purpose: restarting from zero would append
        // duplicates to chunks that are already on disk.
        var existing = FileManager.default.fileExists(atPath: indexURL.path)
            ? try IndexRecord.load(from: indexURL)
            : nil
        // Chunks are append-only, so an export written by an older reader is
        // only corrected by starting over. Chunk boundaries are deterministic,
        // so the rebuilt files overwrite the same keys in the bucket.
        if let old = existing, old.version < IndexRecord.currentVersion {
            try FileManager.default.removeItem(at: indexURL)
            existing = nil
        }
        // Without an index nothing records what the chunks hold, and appending
        // to leftovers from an interrupted run would duplicate messages.
        if existing == nil {
            let chats = output.appendingPathComponent("chats")
            if FileManager.default.fileExists(atPath: chats.path) {
                try FileManager.default.removeItem(at: chats)
            }
        }
        var index = existing ?? IndexRecord()
        var byID = Dictionary(uniqueKeysWithValues: index.chats.map { ($0.id, $0) })

        var stats = ExportStats()
        let chats = try loadChats()
        progress?(0, chats.count)
        for (position, chat) in chats.enumerated() {
            defer { progress?(position + 1, chats.count) }
            var record = byID[chat.id] ?? ChatRecord(
                id: chat.id,
                identifier: chat.identifier,
                displayName: chat.displayName,
                service: chat.service,
                chunks: []
            )

            let written = try exportChat(&record)
            byID[chat.id] = record

            if written > 0 {
                stats.chats += 1
                stats.messages += written
            }
        }

        index.chats = byID.values
            .filter { $0.messageCount > 0 }
            .sorted { $0.id < $1.id }
        do {
            try contacts.update(index: &index, db: db, schema: schema, output: output)
        } catch {
            // A temporarily unavailable address book must not block message sync.
            stats.contactSyncFailed = true
        }

        // Rewriting an unchanged index would give it a new mtime, and the
        // uploader would send it again on every pass of the daemon.
        if let existing, index == existing { return stats }
        index.generatedAt = ISO8601DateFormatter().string(from: Date())
        try index.write(to: indexURL)

        return stats
    }

    private struct ChatRow {
        let id: Int64
        let identifier: String
        let displayName: String
        let service: String
    }

    private func loadChats() throws -> [ChatRow] {
        let columns = Set(try db.rows("pragma table_info(chat)").compactMap { $0["name"]?.string })

        var select = ["ROWID as id"]
        if columns.contains("chat_identifier") { select.append("chat_identifier as identifier") }
        if columns.contains("display_name") { select.append("display_name as display_name") }
        if columns.contains("service_name") { select.append("service_name as service") }

        return try db.rows("select \(select.joined(separator: ", ")) from chat").map { row in
            ChatRow(
                id: row["id"]?.int ?? 0,
                identifier: row["identifier"]?.string ?? "",
                displayName: row["display_name"]?.string ?? "",
                service: row["service"]?.string ?? ""
            )
        }
    }

    private func exportChat(_ record: inout ChatRecord) throws -> Int {
        let directory = output.appendingPathComponent("chats/\(record.id)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var cursor = record.chunks.last?.lastRowid ?? 0
        var written = 0

        while true {
            let batch = try fetchMessages(chatID: record.id, after: cursor, limit: chunkSize)
            if batch.isEmpty { break }

            var remaining = batch
            while !remaining.isEmpty {
                if (record.chunks.last?.count ?? chunkSize) >= chunkSize {
                    let sequence = record.chunks.count + 1
                    record.chunks.append(ChunkRecord(file: String(format: "%06d.jsonl", sequence), count: 0))
                }

                guard var chunk = record.chunks.last else { break }
                let space = chunkSize - chunk.count
                let take = min(space, remaining.count)

                let payload = remaining.prefix(take)
                    .compactMap { try? encoder.encode($0) }
                    .compactMap { String(data: $0, encoding: .utf8) }
                    .joined(separator: "\n") + "\n"

                try append(payload, to: directory.appendingPathComponent(chunk.file))

                chunk.count += take
                chunk.lastRowid = remaining[take - 1].id
                record.chunks[record.chunks.count - 1] = chunk

                remaining.removeFirst(take)
                written += take
            }

            cursor = batch[batch.count - 1].id
            if batch.count < chunkSize { break }
        }

        return written
    }

    private func fetchMessages(chatID: Int64, after: Int64, limit: Int) throws -> [MessageRecord] {
        var select = ["m.ROWID as id", "m.date as date", "m.is_from_me as is_from_me"]
        if schema.messageColumns.contains("text") { select.append("m.text as text") }
        if schema.messageColumns.contains("attributedBody") { select.append("m.attributedBody as attributed_body") }
        if schema.messageColumns.contains("item_type") { select.append("m.item_type as item_type") }
        if schema.messageColumns.contains("group_title") { select.append("m.group_title as group_title") }
        if schema.messageColumns.contains("cache_has_attachments") {
            select.append("m.cache_has_attachments as has_attachments")
        }
        select.append("h.id as handle")

        let columns = select.joined(separator: ", ")
        let sql: String

        switch schema.chatLink {
        case .joinTable:
            sql = """
                select \(columns)
                from chat_message_join j
                join message m on m.ROWID = j.message_id
                left join handle h on h.ROWID = m.handle_id
                where j.chat_id = ? and m.ROWID > ?
                order by m.ROWID
                limit ?
                """
        case .directColumn, .none:
            sql = """
                select \(columns)
                from message m
                left join handle h on h.ROWID = m.handle_id
                where m.chat_id = ? and m.ROWID > ?
                order by m.ROWID
                limit ?
                """
        }

        return try db.rows(sql, [.integer(chatID), .integer(after), .integer(Int64(limit))]).map { row in
            // U+FFFC marks where an attachment sat inline; it is not text.
            let plain = (row["text"]?.string ?? "").replacingOccurrences(of: "\u{FFFC}", with: "")
            let text = plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (row["attributed_body"]?.data.flatMap(AttributedBody.text(from:)) ?? "")
                : plain

            var message = MessageRecord(
                id: row["id"]?.int ?? 0,
                // Apple stores dates as nanoseconds since 2001-01-01T00:00:00Z.
                date: Double(row["date"]?.int ?? 0) / 1_000_000_000 + MessageRecord.appleEpoch,
                fromMe: row["is_from_me"]?.bool ?? false,
                handle: row["handle"]?.string,
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                itemType: row["item_type"]?.int.map(Int.init),
                groupTitle: row["group_title"]?.string
            )
            if row["has_attachments"]?.bool == true { message.attachment = true }
            return message
        }
    }

    private func append(_ payload: String, to url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            guard let handle = try? FileHandle(forWritingTo: url) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(payload.utf8))
        } else {
            try payload.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
