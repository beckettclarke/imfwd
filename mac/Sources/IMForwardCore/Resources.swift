import Foundation

/// Locates the app shell used by the local viewer.
///
/// In a packaged `.app` it sits in `Contents/Resources`. Under `swift run` or
/// `swift test` there is no bundle, so the path is derived from this source
/// file's own location at compile time.
public enum Resources {
    public static func webDirectory() -> URL? {
        if let resources = Bundle.main.resourceURL {
            let packaged = resources.appendingPathComponent("web")
            if FileManager.default.fileExists(atPath: packaged.path) { return packaged }
        }

        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = repository.appendingPathComponent("docs")
        return FileManager.default.fileExists(atPath: source.path) ? source : nil
    }
}
