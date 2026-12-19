import Foundation

/// What the background agent is doing, written to `status.json` beside the
/// export so the app can show it. The agent has no UI of its own, and this
/// file is the only channel between the two processes besides a wake signal.
public struct SyncStatus: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable {
        case idle, reading, uploading, failed, noAccess
    }

    public var phase: Phase
    public var done = 0
    public var total = 0
    public var message: String?
    /// The last time a full pass finished without an error.
    public var lastSuccess: Date?
    public var updated = Date()

    public init(phase: Phase) {
        self.phase = phase
    }

    public static func url(in output: URL) -> URL {
        output.appendingPathComponent("status.json")
    }

    public static func load(from output: URL) -> SyncStatus? {
        guard let data = try? Data(contentsOf: url(in: output)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SyncStatus.self, from: data)
    }

    func write(to output: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: Self.url(in: output), options: .atomic)
    }
}

/// Records the agent's progress. Writes are throttled, since an upload can
/// report a thousand steps in a few minutes, and a phase is only announced
/// once it has run for a second: an idle pass finishes well inside that, and
/// announcing it would flicker the menu bar every thirty seconds.
public final class SyncReporter: @unchecked Sendable {
    private let output: URL
    private var status: SyncStatus
    private var lastWrite = Date.distantPast
    private var phaseStarted = Date()
    private var pending: SyncStatus.Phase?

    public init(output: URL) {
        self.output = output
        status = SyncStatus(phase: .idle)
        status.lastSuccess = SyncStatus.load(from: output)?.lastSuccess
    }

    public func begin(_ phase: SyncStatus.Phase) {
        pending = phase
        phaseStarted = Date()
    }

    public func progress(_ done: Int, of total: Int) {
        let now = Date()
        guard now.timeIntervalSince(phaseStarted) > 1, now.timeIntervalSince(lastWrite) > 0.25 else { return }
        if let pending {
            status.phase = pending
            status.message = nil
            self.pending = nil
        }
        status.done = done
        status.total = total
        flush()
    }

    public func finish() {
        pending = nil
        status.phase = .idle
        status.done = 0
        status.total = 0
        status.message = nil
        status.lastSuccess = Date()
        flush()
    }

    public func fail(_ error: Error) {
        pending = nil
        let denied = (error as? ChatDBError)?.isPermissionDenied ?? false
        status.phase = denied ? .noAccess : .failed
        status.message = "\(error)"
        flush()
    }

    private func flush() {
        status.updated = Date()
        lastWrite = status.updated
        status.write(to: output)
    }
}
