import Contacts
import SwiftUI
import IMForwardCore

struct SetupApp: App {
    var body: some Scene {
        WindowGroup {
            SetupView()
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class SetupModel: ObservableObject {
    @Published var code = ""
    @Published var status = ""
    @Published var working = false
    @Published var linked = false
    @Published var hasDiskAccess = false
    @Published var syncContacts = ContactSync.enabled
    @Published var contactsAccess = CNContactStore.authorizationStatus(for: .contacts)
    @Published var requestingContacts = false
    @Published var agentInstalled = AgentInstaller.isInstalled
    @Published var localURL: URL?
    @Published var opening = false
    @Published var messageCount: Int?

    private var server: StaticServer?
    private let output = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".imforward")

    init() {
        refreshDiskAccess()
    }

    func refreshDiskAccess() {
        // Opening the database is the only honest test: POSIX permissions say
        // yes while TCC says no.
        hasDiskAccess = (try? ChatDB()) != nil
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

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let stats = try Exporter(db: ChatDB(), output: self.output).run()
                DispatchQueue.main.async {
                    self.messageCount = stats.messages
                    self.startServer()
                    if stats.contactSyncFailed { self.status = "Couldn’t update contacts." }
                    self.opening = false
                }
            } catch {
                DispatchQueue.main.async {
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
        } catch {
            status = "Could not install the background agent: \(error.localizedDescription)"
        }
    }

    // MARK: Helpers

    func openDiskAccessSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }

    func openHub() {
        NSWorkspace.shared.open(Hub.setupURL)
    }

    func openSignIn() {
        NSWorkspace.shared.open(Hub.pagesURL)
    }
}

struct SetupView: View {
    @StateObject private var model = SetupModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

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
                    Button("Open Privacy Settings") { model.openDiskAccessSettings() }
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
                }

                if let count = model.messageCount {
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
