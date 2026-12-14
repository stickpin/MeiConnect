import AppKit
import MeiConnectCore
import Observation
import SwiftUI

/// Looks for a newer MeiConnect on the update server, and installs it when the user agrees.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    static let server = URL(string: "https://meiapps.s3.eu-central-1.amazonaws.com/meiconnect/")!
    /// Belongs to the key that scripts/sign-update.swift signs with.
    static let publicKey = "zHhKlt+LcMNw7ovF3OjHlV/QQz05iUQNf+QW9cwFI3A="
    static let automaticKey = "checkForUpdatesAutomatically"
    private static let lastCheckKey = "lastUpdateCheck"
    private static let skippedKey = "skippedUpdate"

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateInfo)
        case downloading(UpdateInfo, Double)
        case ready(UpdateInfo, app: URL)
        case failed(String)
    }

    private(set) var phase = Phase.idle
    private(set) var lastCheck = UserDefaults.standard.object(forKey: Updater.lastCheckKey) as? Date
    @ObservationIgnored private var download: Task<Void, Never>?
    @ObservationIgnored private var window: NSWindow?

    nonisolated static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .ready: return true
        default: return false
        }
    }

    // MARK: - Checking

    /// Once a day, and only speaks up when there is something new.
    func checkInBackground() async {
        guard UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true, !isBusy else { return }
        if let lastCheck, abs(lastCheck.timeIntervalSinceNow) < 24 * 60 * 60 { return }
        guard let info = try? await newest(), !isBusy, UpdateInfo.isVersion(info.version, newerThan: Self.currentVersion),
              info.version != UserDefaults.standard.string(forKey: Self.skippedKey) else { return }
        phase = .available(info)
        showWindow()
    }

    /// From the menu or Settings: always shows an answer.
    func check() {
        showWindow()
        guard !isBusy else { return }
        phase = .checking
        Task {
            do {
                let info = try await newest()
                phase = UpdateInfo.isVersion(info.version, newerThan: Self.currentVersion) ? .available(info) : .upToDate
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func newest() async throws -> UpdateInfo {
        let request = URLRequest(url: Self.server.appendingPathComponent(UpdateInfo.fileName),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.checkStatus(response)
        let info = try UpdateInfo.read(data, publicKey: Self.publicKey)
        lastCheck = .now
        UserDefaults.standard.set(lastCheck, forKey: Self.lastCheckKey)
        return info
    }

    /// S3 answers 403 for a file that does not exist.
    private static func checkStatus(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status != 200 else { return }
        throw status == 403 || status == 404 ? UpdateError.notPublished : UpdateError.server(status)
    }

    func skip(_ info: UpdateInfo) {
        UserDefaults.standard.set(info.version, forKey: Self.skippedKey)
        dismiss()
    }

    func dismiss() {
        download?.cancel()
        download = nil
        phase = .idle
        window?.orderOut(nil)
    }

    // MARK: - Installing

    func startDownload(_ info: UpdateInfo) {
        do {
            try Self.checkCanInstall(info)
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        phase = .downloading(info, 0)
        download = Task {
            do {
                let app = try await fetch(info)
                guard !Task.isCancelled else { return }
                phase = .ready(info, app: app)
                install()
            } catch {
                if !Task.isCancelled { phase = .failed(error.localizedDescription) }
            }
        }
    }

    private static func checkCanInstall(_ info: UpdateInfo) throws {
        let parts = info.minimumSystem.split(separator: ".").map { Int($0) ?? 0 }
        let minimum = OperatingSystemVersion(majorVersion: parts.first ?? 0, minorVersion: parts.count > 1 ? parts[1] : 0, patchVersion: 0)
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(minimum) else {
            throw UpdateError.notInstallable("MeiConnect \(info.version) needs macOS \(info.minimumSystem) or later.")
        }
        let app = Bundle.main.bundleURL
        guard !app.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw UpdateError.notInstallable("MeiConnect cannot replace itself in this folder. Move it to your Applications folder, open it from there and try again.")
        }
    }

    /// Downloads, checks and unpacks the update next to the installed app.
    private func fetch(_ info: UpdateInfo) async throws -> URL {
        let progress = DownloadProgress { [weak self] part in
            Task { @MainActor in
                if case .downloading(let current, _)? = self?.phase, current == info { self?.phase = .downloading(info, part) }
            }
        }
        let (file, response) = try await URLSession.shared.download(from: Self.server.appendingPathComponent(info.file), delegate: progress)
        defer { try? FileManager.default.removeItem(at: file) }
        do { try Self.checkStatus(response) } catch UpdateError.notPublished { throw UpdateError.missingFile(info.file) }
        // On the same volume as the app, so that replacing it is a single step.
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: Bundle.main.bundleURL, create: true)
        do {
            return try await Task.detached { try Self.unpack(file, info, into: folder) }.value
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    nonisolated private static func unpack(_ file: URL, _ info: UpdateInfo, into folder: URL) throws -> URL {
        try info.check(file)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", file.path, folder.path]
        try unzip.run()
        unzip.waitUntilExit()
        let app = folder.appendingPathComponent("MeiConnect.app")
        // Read directly: Bundle keeps what it read before for a path.
        let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard unzip.terminationStatus == 0,
              plist?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              plist?["CFBundleShortVersionString"] as? String == info.version else { throw UpdateError.wrongApp }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), nil) == errSecSuccess
        else { throw UpdateError.wrongApp }
        return app
    }

    /// Asks about open connections and unsaved changes, swaps the app and opens the new one.
    func install() {
        guard case .ready(_, let new) = phase else { return }
        showWindow()
        guard !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else {
            return Self.tell("Close the open dialog first.", "Then choose Install and Reopen again.")
        }
        guard AppDelegate.agreeToUpdate() else { return }
        let app = Bundle.main.bundleURL
        do {
            _ = try FileManager.default.replaceItemAt(app, withItemAt: new)
        } catch {
            phase = .failed("MeiConnect could not be replaced: \(error.localizedDescription)")
            return
        }
        try? FileManager.default.removeItem(at: new.deletingLastPathComponent())
        // Waits until this copy has quit, then opens the new one.
        let reopen = Process()
        reopen.executableURL = URL(fileURLWithPath: "/bin/sh")
        reopen.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$2\"",
                            "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try? reopen.run()
        AppDelegate.isUpdating = true
        NSApp.terminate(nil)
    }

    private static func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    // MARK: - Window

    private func showWindow() {
        if window == nil {
            let new = NSWindow(contentViewController: NSHostingController(rootView: UpdateView(updater: self)))
            new.title = "Software Update"
            new.styleMask = [.titled, .closable]
            new.isReleasedWhenClosed = false
            new.identifier = NSUserInterfaceItemIdentifier("SettingsUpdate") // ⌘W closes it, as in Settings.
            new.center()
            window = new
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void

    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { report(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

struct UpdateView: View {
    let updater: Updater

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 10) {
                content
                HStack {
                    Spacer()
                    buttons
                }
                .padding(.top, 6)
            }
        }
        .padding(20)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var content: some View {
        switch updater.phase {
        case .idle, .checking:
            title("Looking for updates…")
            ProgressView().progressViewStyle(.linear)
        case .upToDate:
            title("MeiConnect is up to date")
            Text("Version \(Updater.currentVersion) is the newest version.").foregroundStyle(.secondary)
        case .available(let info):
            title("MeiConnect \(info.version) is available")
            Text("You have version \(Updater.currentVersion). The download is \(size(info)).").foregroundStyle(.secondary)
            ScrollView {
                Text(verbatim: info.notes).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(10)
            }
            .frame(height: 170)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        case .downloading(let info, let part):
            title("Downloading MeiConnect \(info.version)…")
            ProgressView(value: part)
        case .ready(let info, _):
            title("MeiConnect \(info.version) is ready to install")
            Text("MeiConnect closes and opens again. Open connections end.").foregroundStyle(.secondary)
        case .failed(let message):
            title("The update did not work")
            Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch updater.phase {
        case .available(let info):
            Button("Skip This Version") { updater.skip(info) }
            Button("Later") { updater.dismiss() }.keyboardShortcut(.cancelAction)
            Button("Install and Reopen") { updater.startDownload(info) }.keyboardShortcut(.defaultAction)
        case .ready:
            Button("Later") { updater.dismiss() }.keyboardShortcut(.cancelAction)
            Button("Install and Reopen") { updater.install() }.keyboardShortcut(.defaultAction)
        case .idle, .checking, .downloading:
            Button("Cancel") { updater.dismiss() }.keyboardShortcut(.cancelAction)
        case .upToDate, .failed:
            Button("OK") { updater.dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.headline) }

    private func size(_ info: UpdateInfo) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(info.size), countStyle: .file)
    }
}
