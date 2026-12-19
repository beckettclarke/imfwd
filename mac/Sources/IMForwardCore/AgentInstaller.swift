import Foundation

/// Installs the LaunchAgent that keeps the daemon running.
///
/// The agent runs the same binary with `run`, so a single app bundle serves
/// both the setup window and the silent background process.
public enum AgentInstaller {
    public static let label = "ca.beckettclarke.imforward"

    public static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    public static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    public static func install(output: URL, interval: TimeInterval = 30) throws {
        guard let executable = Bundle.main.executableURL?.path else {
            throw CocoaError(.fileNoSuchFile)
        }

        try FileManager.default.createDirectory(
            at: plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let contents = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(label)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(executable)</string>
            <string>run</string>
            <string>--output</string>
            <string>\(output.path)</string>
            <string>--interval</string>
            <string>\(Int(interval))</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>KeepAlive</key>
          <true/>
          <key>ProcessType</key>
          <string>Background</string>
          <key>LowPriorityIO</key>
          <true/>
          <key>Nice</key>
          <integer>5</integer>
        </dict>
        </plist>
        """

        try contents.write(to: plistURL, atomically: true, encoding: .utf8)

        let domain = "gui/\(getuid())"
        _ = try? launchctl(["bootout", "\(domain)/\(label)"])
        try launchctl(["bootstrap", domain, plistURL.path])
    }

    /// The executable the installed agent launches, if any.
    public static var installedExecutable: String? {
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let arguments = plist["ProgramArguments"] as? [String]
        else { return nil }
        return arguments.first
    }

    /// Wakes the running agent so it syncs now rather than at its next pass.
    public static func syncNow() {
        _ = try? launchctl(["kill", "SIGUSR1", "gui/\(getuid())/\(label)"])
    }

    public static func uninstall() throws {
        let domain = "gui/\(getuid())"
        _ = try? launchctl(["bootout", "\(domain)/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    private static func launchctl(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = nil
        process.standardError = nil
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw CocoaError(.executableLoad)
        }
    }
}
