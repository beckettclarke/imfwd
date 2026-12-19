import AppKit
import Contacts
import ServiceManagement
import SwiftUI
import IMForwardCore

let exportDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".imforward")

/// A menu bar item plus a settings window.
///
/// The app has no Dock icon (LSUIElement), so it needs somewhere to live once
/// its window is closed: without one, opening it again found the process
/// running and showed nothing at all. The window is managed by hand rather
/// than as a SwiftUI scene so reopening from Finder can always bring it back.
struct SetupApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var monitor = SyncMonitor.shared

    var body: some Scene {
        MenuBarExtra {
            StatusPanel(monitor: monitor, openSettings: { delegate.showWindow() })
        } label: {
            Image(systemName: monitor.symbol)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private lazy var model = SetupModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started at login, the app stays in the menu bar. Opened by hand, it
        // shows its window, as an app should.
        if !launchedAsLoginItem { showWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func showWindow() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: SetupView(model: model, monitor: SyncMonitor.shared)
            ))
            window.title = "IMForward"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication
        else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// Follows the background agent through the status file it writes.
@MainActor
final class SyncMonitor: ObservableObject {
    static let shared = SyncMonitor()

    @Published private(set) var status: SyncStatus?
    @Published private(set) var agentInstalled = AgentInstaller.isInstalled
    @Published private(set) var now = Date()
    private var timer: Timer?

    private init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        now = Date()
        agentInstalled = AgentInstaller.isInstalled
        let latest = SyncStatus.load(from: exportDirectory)
        if latest != status { status = latest }
    }

    func syncNow() {
        AgentInstaller.syncNow()
    }

    enum State: Equatable {
        case off, starting, stopped, idle, working, failed, noAccess
    }

    var state: State {
        guard agentInstalled else { return .off }
        guard let status else { return .starting }
        // The agent rewrites the file every pass, and while working several
        // times a second. A stale file means it is not running.
        let age = now.timeIntervalSince(status.updated)
        switch status.phase {
        case .idle: return age > 180 ? .stopped : .idle
        case .reading, .uploading: return age > 300 ? .stopped : .working
        case .failed: return .failed
        case .noAccess: return .noAccess
        }
    }

    var symbol: String {
        switch state {
        case .working: return "arrow.triangle.2.circlepath"
        case .failed, .noAccess, .stopped: return "exclamationmark.bubble"
        default: return "bubble.left.and.bubble.right"
        }
    }

    var headline: String {
        switch state {
        case .off: return "Background sync is off"
        case .starting: return "Starting background sync…"
        case .stopped: return "Background sync isn’t running"
        case .idle: return "Up to date"
        case .noAccess: return "Can’t read your messages"
        case .failed: return "Sync failed"
        case .working:
            guard let status else { return "Syncing…" }
            let count = status.total > 0
                ? " \(status.done.formatted()) of \(status.total.formatted())"
                : ""
            return status.phase == .reading
                ? "Reading conversations\(count)"
                : "Uploading\(count.isEmpty ? "" : count + " files")"
        }
    }

    var detail: String? {
        switch state {
        case .noAccess:
            return "Turn on Full Disk Access for IMForward in System Settings. Sync resumes on its own."
        case .failed:
            return status?.message
        case .stopped:
            return "It last checked in \(relative(status?.updated))."
        case .off:
            return "Turn it on in IMForward’s settings to keep your messages up to date."
        default:
            guard let last = status?.lastSuccess else { return nil }
            return "Last synced \(relative(last))"
        }
    }

    /// 0...1 when the amount of work is known.
    var fraction: Double? {
        guard state == .working, let status, status.total > 0 else { return nil }
        return Double(status.done) / Double(status.total)
    }

    private func relative(_ date: Date?) -> String {
        guard let date else { return "never" }
        if now.timeIntervalSince(date) < 60 { return "just now" }
        return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
    }
}

/// The agent's state, shared by the menu bar panel and the settings window.
struct SyncStatusView: View {
    @ObservedObject var monitor: SyncMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                indicator
                Text(monitor.headline).font(.headline)
            }
            if monitor.state == .working {
                if let fraction = monitor.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            if let detail = monitor.detail {
                Text(detail)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(4)
            }
            if monitor.state == .noAccess {
                Button("Open Full Disk Access Settings") { openDiskAccessSettings() }
            }
        }
    }

    @ViewBuilder private var indicator: some View {
        switch monitor.state {
        case .idle:
            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .working, .starting:
            ProgressView().controlSize(.small)
        case .off:
            Image(systemName: "pause.circle").foregroundColor(.secondary)
        default:
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
        }
    }
}

struct StatusPanel: View {
    @ObservedObject var monitor: SyncMonitor
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SyncStatusView(monitor: monitor)

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                if monitor.agentInstalled {
                    PanelButton(title: "Sync Now", symbol: "arrow.clockwise") { monitor.syncNow() }
                        .disabled(monitor.state == .working)
                }
                PanelButton(title: "Read Messages on the Web", symbol: "safari") {
                    NSWorkspace.shared.open(Hub.pagesURL)
                }
                PanelButton(title: "Settings…", symbol: "gearshape", action: openSettings)
                PanelButton(title: "Quit IMForward", symbol: "power") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

private struct PanelButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer()
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(hovering && enabled ? Color.primary.opacity(0.1) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

func openDiskAccessSettings() {
    let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
    NSWorkspace.shared.open(url)
}

@MainActor
final class SetupModel: ObservableObject {
    @Published var code = ""
    @Published var status = ""
    @Published var working = false
    @Published var linked = UploadConfig.load() != nil
    @Published var hasDiskAccess = false
    @Published var syncContacts = ContactSync.enabled
    @Published var contactsAccess = CNContactStore.authorizationStatus(for: .contacts)
    @Published var requestingContacts = false
    @Published var agentInstalled = AgentInstaller.isInstalled
    @Published var localURL: URL?
    @Published var opening = false
    @Published var messageCount: Int?
    @Published var exportProgress: (done: Int, total: Int)?
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled

    private var server: StaticServer?
    private let output = exportDirectory

    init() {
        refreshDiskAccess()
        repairAgent()
    }

    func refreshDiskAccess() {
        // Opening the database is the only honest test: POSIX permissions say
        // yes while TCC says no.
        let had = hasDiskAccess
        hasDiskAccess = (try? ChatDB()) != nil
        // The agent is the same binary, so it has access now too: wake it
        // rather than leave it waiting out its interval.
        if hasDiskAccess && !had && agentInstalled { AgentInstaller.syncNow() }
    }

    /// The agent launches the app's binary by path, so moving or replacing
    /// the app breaks it silently. Point it back at this copy.
    private func repairAgent() {
        guard agentInstalled,
              let installed = AgentInstaller.installedExecutable,
              !FileManager.default.fileExists(atPath: installed),
              Bundle.main.bundlePath.hasSuffix(".app")
        else { return }
        installAgent()
    }

    func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            status = "Couldn’t change the login item: \(error.localizedDescription)"
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setContactSync(_ enabled: Bool) {
        if !enabled || ContactSync.hasAccess {
            ContactSync.enabled = enabled
            syncContacts = enabled
            return
        }

        requestingContacts = true
        CNContactStore().requestAccess(for: .contacts) { granted, _ in
            DispatchQueue.main.async {
                self.requestingContacts = false
                self.contactsAccess = CNContactStore.authorizationStatus(for: .contacts)
                ContactSync.enabled = granted
                self.syncContacts = granted
            }
        }
    }

    // MARK: Local viewing

    /// Exports once and opens the web app on this Mac. Works before any
    /// pairing, so there is something to look at straight away.
    func openMessages() {
        guard !opening else { return }
        opening = true
        status = "Reading your messages…"
        let output = self.output

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                // If the background agent is mid-sync it is already bringing
                // the export up to date; open what is there rather than wait.
                let stats = try SyncLock.attempt(in: output) { () throws -> ExportStats in
                    let exporter = try Exporter(db: ChatDB(), output: output)
                    exporter.progress = { done, total in
                        DispatchQueue.main.async { self.exportProgress = (done, total) }
                    }
                    return try exporter.run()
                }
                DispatchQueue.main.async {
                    self.exportProgress = nil
                    self.messageCount = stats?.messages
                    self.status = stats == nil ? "Background sync is updating your messages. Opening what’s ready." : ""
                    self.startServer()
                    if stats?.contactSyncFailed == true { self.status = "Couldn’t update contacts." }
                    self.opening = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.exportProgress = nil
                    self.status = "\(error)"
                    self.opening = false
                }
            }
        }
    }

    private func startServer() {
        guard server == nil else {
            openLocal()
            return
        }

        guard let web = Resources.webDirectory() else {
            status = "The web app is missing from the app bundle."
            return
        }

        do {
            let server = StaticServer(root: output, web: web, port: 8465)
            try server.start()
            self.server = server
            localURL = URL(string: "http://127.0.0.1:8465")!
            openLocal()
        } catch {
            status = "Could not start the local viewer: \(error.localizedDescription)"
        }
    }

    private func openLocal() {
        guard let localURL else { return }
        NSWorkspace.shared.open(localURL)
    }

    // MARK: Pairing

    func redeem() {
        let code = self.code
        working = true
        status = "Linking this Mac…"

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try Pairing.redeem(code: code)
                DispatchQueue.main.async {
                    self.linked = true
                    self.status = "Linked. Sign in at imfwd.beckettclarke.ca to read your messages."
                    self.working = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.status = "\(error)"
                    self.working = false
                }
            }
        }
    }

    // MARK: Background agent

    func installAgent() {
        do {
            try AgentInstaller.install(output: output)
            agentInstalled = true
            status = "Background sync is running."
            SyncMonitor.shared.refresh()
        } catch {
            status = "Could not install the background agent: \(error.localizedDescription)"
        }
    }

    // MARK: Helpers

    func openHub() {
        NSWorkspace.shared.open(Hub.setupURL)
    }

    func openSignIn() {
        NSWorkspace.shared.open(Hub.pagesURL)
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    @ObservedObject var monitor: SyncMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if model.agentInstalled {
                SyncStatusView(monitor: monitor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
                Divider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    diskAccessStep
                    contactSettings
                    localStep
                    Divider()
                    pairingStep
                    agentStep
                }
                .padding(24)
            }

            if !model.status.isEmpty {
                Divider()
                Text(model.status)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }
        }
        .frame(width: 600, height: 720)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.contactsAccess = CNContactStore.authorizationStatus(for: .contacts)
            // Coming back from System Settings is the moment access changes.
            if !model.hasDiskAccess { model.refreshDiskAccess() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.title2)
                    .foregroundColor(.accentColor)
                Text("IMForward").font(.title2).bold()
            }
            Text("Your iMessage history, readable from any device.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .padding(24)
    }

    private var diskAccessStep: some View {
        Step(number: 1, title: "Let IMForward read your messages") {
            Text("Your history lives in a protected part of macOS. Add IMForward to Full Disk Access, then come back and check again.")
                .font(.callout)
                .foregroundColor(.secondary)

            HStack(spacing: 10) {
                if model.hasDiskAccess {
                    Label("Access granted", systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green)
                } else {
                    Button("Open Privacy Settings") { openDiskAccessSettings() }
                    Button("Check Again") { model.refreshDiskAccess() }
                }
            }

            Text("System Settings → Privacy & Security → Full Disk Access → add IMForward.app")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var contactSettings: some View {
        let blocked = model.contactsAccess == .denied || model.contactsAccess == .restricted
        return VStack(alignment: .leading, spacing: 6) {
            Toggle("Sync contact names and photos", isOn: Binding(
                get: { model.syncContacts },
                set: { model.setContactSync($0) }
            ))
            .toggleStyle(.switch)
            .disabled(model.requestingContacts || (blocked && !model.syncContacts))
            .font(.headline)

            Text("Include names and small photos for people you message in your next local export and Cloudflare sync.")
                .font(.callout)
                .foregroundColor(.secondary)
            if blocked {
                Button("Open Contacts Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts")!)
                }
            }
        }
        .padding(.leading, 36)
    }

    private var localStep: some View {
        Step(number: 2, title: "Open your messages") {
            Text("Reads your history and opens it in your browser. Works immediately, without any account.")
                .font(.callout)
                .foregroundColor(.secondary)

            HStack(spacing: 10) {
                Button("Open my messages") { model.openMessages() }
                    .disabled(!model.hasDiskAccess || model.opening)

                if model.opening {
                    ProgressView().controlSize(.small)
                    if let progress = model.exportProgress, progress.total > 0 {
                        Text("\(progress.done.formatted()) of \(progress.total.formatted()) conversations")
                            .font(.callout)
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                }

                if let count = model.messageCount, !model.opening {
                    Text("\(count) messages exported")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
            }

            if let url = model.localURL {
                Text(url.absoluteString)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
    }

    private var pairingStep: some View {
        Step(number: 3, title: "Read them from your phone or Chromebook") {
            Text("Publishes your history to your own free Cloudflare account, so it stays readable even while this Mac is asleep.")
                .font(.callout)
                .foregroundColor(.secondary)

            if model.linked {
                VStack(alignment: .leading, spacing: 8) {
                    Label("This Mac is linked", systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green)

                    HStack(spacing: 8) {
                        Text("Sign in at imfwd.beckettclarke.ca")
                            .font(.callout)
                            .foregroundColor(.secondary)
                        Button("Open") { model.openSignIn() }
                            .controlSize(.small)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Six-digit code", text: $model.code)
                            .textFieldStyle(.roundedBorder)
                            .disabled(model.working)

                        Button("Link this Mac") { model.redeem() }
                            .disabled(model.working || model.code.filter(\.isNumber).count != 6)
                    }

                    Text("Set up from your phone or another computer, then type the code it gives you:")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Text(Hub.setupURL.absoluteString)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.accentColor)
                        .onTapGesture { model.openHub() }
                }
            }
        }
    }

    private var agentStep: some View {
        Step(number: 4, title: "Keep it up to date") {
            Text("Runs quietly in the background and syncs new messages whenever this Mac is awake. It never shows a window or a notification.")
                .font(.callout)
                .foregroundColor(.secondary)

            if model.agentInstalled {
                Label("Background sync is on", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)

                Toggle("Show IMForward in the menu bar at login", isOn: Binding(
                    get: { model.openAtLogin },
                    set: { model.setOpenAtLogin($0) }
                ))
                Text("See sync progress at a glance. Background sync runs either way.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Button("Turn on background sync") { model.installAgent() }
                    .disabled(!model.linked)
            }
        }
    }
}

private struct Step<Content: View>: View {
    let number: Int
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.system(.callout, design: .rounded).bold())
                .foregroundColor(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.accentColor))

            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content
            }
        }
    }
}
