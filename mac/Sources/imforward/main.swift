import Foundation
import IMForwardCore

let home = FileManager.default.homeDirectoryForCurrentUser

// With no arguments the app was opened normally, so show the setup window.
// The LaunchAgent always passes a command, which is what keeps the daemon
// silent: it never touches SwiftUI, never takes focus, never opens a window.
let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
    SetupApp.main()
    exit(0)
}

if command == "setup" {
    SetupApp.main()
    exit(0)
}

struct Options {
    var database = ChatDB.defaultPath
    var output = home.appendingPathComponent(".imforward")
    var config = UploadConfig.defaultURL
    var web = URL(fileURLWithPath: "web")
    var port: UInt16 = 8080
    var interval: TimeInterval = 30
}

func usage() -> Never {
    print("""
    imforward — read-only iMessage sync

    usage:
      imforward                                       open the setup window
      imforward probe                                 inspect chat.db schema
      imforward export [--output DIR]                 sync once into DIR
      imforward upload [--output DIR] [--config PATH] push DIR to the Worker
      imforward run [--output DIR] [--interval SECS]  sync forever, silently
      imforward serve [--output DIR] [--web DIR]      preview on localhost

    options:
      --db PATH        chat.db location (default ~/Library/Messages/chat.db)
      --output DIR     where chunks and index.json are written (default ~/.imforward)
      --config PATH    upload config (default ~/.imforward/config.json)
      --web DIR        app shell to serve (default ./web)
      --port N         port for serve (default 8080)
      --interval SECS  seconds between syncs in run mode (default 30)
    """)
    exit(64)
}

var options = Options()
var rest = Array(arguments.dropFirst())

while !rest.isEmpty {
    let flag = rest.removeFirst()
    func value() -> String {
        guard !rest.isEmpty else {
            FileHandle.standardError.write(Data("missing value for \(flag)\n".utf8))
            exit(64)
        }
        return rest.removeFirst()
    }

    switch flag {
    case "--db": options.database = value()
    case "--output": options.output = URL(fileURLWithPath: value(), isDirectory: true)
    case "--config": options.config = URL(fileURLWithPath: value())
    case "--web": options.web = URL(fileURLWithPath: value(), isDirectory: true)
    case "--port": options.port = UInt16(value()) ?? 8080
    case "--interval": options.interval = TimeInterval(value()) ?? 30
    case "-h", "--help": usage()
    default:
        FileHandle.standardError.write(Data("unknown option \(flag)\n".utf8))
        exit(64)
    }
}

func openDatabase() throws -> ChatDB {
    try ChatDB(path: options.database)
}

switch command {

case "probe":
    do {
        let db = try openDatabase()
        let schema = try Schema.probe(db)
        print("tables: \(schema.tables.sorted().joined(separator: ", "))")
        print("chat link: \(schema.chatLink)")
        print("message columns:")
        for column in schema.messageColumns.sorted() {
            print("  \(column)")
        }
        let count = try db.rows("select count(*) as n from message").first?["n"]?.int ?? -1
        print("messages: \(count)")
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }

case "export":
    do {
        let stats = try Exporter(db: openDatabase(), output: options.output).run()
        print("exported \(stats.messages) messages across \(stats.chats) chats")
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }

case "upload":
    do {
        guard let config = UploadConfig.load(from: options.config) else {
            print("no upload config — open the app and finish setup first")
            exit(1)
        }
        let count = try Uploader(config: config, root: options.output).sync()
        print("uploaded \(count) objects")
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }

case "run":
    // Silent by design: this laptop doubles as a dev server, so the daemon never
    // touches stdout and never raises a window or a TCC prompt.
    let logDirectory = home.appendingPathComponent("Library/Logs/IMForward")
    _ = try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
    let logURL = logDirectory.appendingPathComponent("log.txt")

    func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"

        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            _ = try? handle.write(contentsOf: Data(line.utf8))
        } else {
            _ = try? line.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    log("daemon started (interval \(Int(options.interval))s)")
    let uploadConfig = UploadConfig.load(from: options.config)

    let contacts = ContactSync()
    while true {
        do {
            let stats = try Exporter(db: openDatabase(), output: options.output, contacts: contacts).run()
            if stats.contactSyncFailed { log("Could not update contact names and photos.") }
            if stats.messages > 0 {
                log("exported \(stats.messages) messages across \(stats.chats) chats")
            }

            // Uploading happens only when a Worker has been provisioned, so a
            // local-only install stays exactly that.
            if let uploadConfig {
                let uploaded = try Uploader(config: uploadConfig, root: options.output).sync()
                if uploaded > 0 { log("uploaded \(uploaded) objects") }
            }
        } catch {
            log("sync failed: \(error)")
        }
        Thread.sleep(forTimeInterval: options.interval)
    }

case "serve":
    do {
        let server = StaticServer(root: options.output, web: options.web, port: options.port)
        try server.start()
        print("serving \(options.output.path) with \(options.web.path) on http://127.0.0.1:\(options.port)")
        RunLoop.main.run()
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }

default:
    usage()
}
