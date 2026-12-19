import Foundation

/// Serializes writers of one export directory. Chunks are appended in place,
/// so the app's "Open my messages" and the background agent exporting at the
/// same moment would each append the same messages.
public enum SyncLock {
    /// Runs `body` holding the lock, waiting for it if necessary.
    public static func run<T>(in output: URL, _ body: () throws -> T) throws -> T {
        try withLock(in: output, wait: true, body)!
    }

    /// Runs `body` only if nobody else holds the lock; nil otherwise.
    public static func attempt<T>(in output: URL, _ body: () throws -> T) throws -> T? {
        try withLock(in: output, wait: false, body)
    }

    private static func withLock<T>(in output: URL, wait: Bool, _ body: () throws -> T) throws -> T? {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let path = output.appendingPathComponent(".lock").path
        let descriptor = open(path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
        // Closing the descriptor releases the lock, including when the process
        // dies, so a crash can never leave the export locked.
        defer { close(descriptor) }

        if flock(descriptor, wait ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
            if !wait && errno == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return try body()
    }
}
