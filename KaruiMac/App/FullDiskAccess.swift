import AppKit
import Observation

/// Whether this app may read Notification Center's database, and the other folders
/// macOS protects (`ProtectedFolder`). From macOS 27.3 the person opens each one from
/// inside the app; Full Disk Access opens them all, and is the only way before that.
/// There is no API to ask for it: the person turns the app on in System Settings. Either
/// way the app finds out by trying to read.
@MainActor
@Observable
final class FullDiskAccess {
    private(set) var isGranted = false
    /// Notification Center's database isn't there, as after macOS deleted it on a Mac
    /// that ran out of disk space. Not a permissions problem. Notification Center
    /// doesn't notice: it keeps writing to the deleted file, and makes a new database
    /// only when it restarts (`restartNotificationCenter`, logging out, or restarting
    /// the Mac). The app keeps checking for it.
    private(set) var isDatabaseMissing = false
    private(set) var notificationCenterRestart: NotificationCenterRestart = .idle

    enum NotificationCenterRestart: Equatable {
        case idle, restarting
        /// Restarted, but no database came back: logging out or restarting is left.
        case failed
    }
    /// Whether System Settings was opened from here, after which a relaunch is offered:
    /// macOS doesn't always apply the change to a running app.
    private(set) var hasOpenedSystemSettings = false
    /// The folders macOS refuses.
    private(set) var refused: Set<ProtectedFolder> = []
    /// Chosen in the panel, and still refused: Full Disk Access is left.
    private(set) var stillRefused: Set<ProtectedFolder> = []
    private let probe: URL

    /// Messages' database, also behind Full Disk Access, probed in case a macOS
    /// release lists apps whose reads it refused. macOS 27 doesn't: tccd answers
    /// "Denied (Service Policy)" and stores nothing, so the person adds the app with
    /// the pane's + button. The read is harmless either way.
    private static let registrationProbe = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Messages/chat.db")

    init(probe: URL = NotificationDatabase.standard.url) {
        self.probe = probe
    }

    func refresh() {
        let result = Self.probe(probe)
        let granted = result == .readable
        let missing = result == .missing
        if granted != isGranted || missing != isDatabaseMissing {
            SafeDiagnosticLog.shared.record("full disk access: \(result)")
        }
        isGranted = granted
        isDatabaseMissing = missing
        let refused = Set(ProtectedFolder.allCases.filter {
            ($0 == .notificationCenter ? result : Self.probe($0.probe)) == .denied
        })
        if refused != self.refused { self.refused = refused }
        stillRefused.formIntersection(refused)
        if result == .denied {
            // Only for the side effect of appearing in the list.
            _ = Self.probe(Self.registrationProbe)
        }
    }

    /// Asks for one folder, when macOS refuses it and lets it be chosen. Whether Karui
    /// can read it now.
    func ask(for folder: ProtectedFolder) -> Bool {
        refresh()
        guard refused.contains(folder) else { return true }
        guard ProtectedFolder.canBeChosen, folder.choose() else { return false }
        refresh()
        let isOpen = !refused.contains(folder)
        if !isOpen { stillRefused.insert(folder) }
        SafeDiagnosticLog.shared.record("access: \(folder.rawValue) chosen, \(isOpen ? "readable" : "still refused")")
        return isOpen
    }

    /// Quits Notification Center's process, which launchd starts again at once with a
    /// new database. What Notification Center lists goes with it, though it was lost
    /// with the old database already. Waits up to `timeout` for the database.
    func restartNotificationCenter(timeout: Duration = .seconds(15)) async {
        guard notificationCenterRestart != .restarting else { return }
        notificationCenterRestart = .restarting
        let status = await Task.detached {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/killall")
            process.arguments = ["usernoted"]
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus
            } catch {
                return -1
            }
        }.value
        SafeDiagnosticLog.shared.record("full disk access: restarted Notification Center, killall status \(status)")
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .seconds(1))
            refresh()
            if !isDatabaseMissing {
                notificationCenterRestart = .idle
                return
            }
        }
        notificationCenterRestart = .failed
    }

    /// How to turn it on. From macOS 27.3, System Settings offers chosen folders first.
    /// They don't reach Notification Center's database, which is another app's data.
    static var instructions: String {
        if #available(macOS 27.3, *) {
            L10n.string("Karui reads Notification Center's database to find where each notification opens. macOS keeps that database behind Full Disk Access and offers no prompt for it: in System Settings, press + under the list and choose Karui. Then choose Bypass System Protections, click OK for each item, and choose Turn On Full Disk Access. Choose Folders isn't enough, because it doesn't reach that database.")
        } else {
            L10n.string("Karui reads Notification Center's database to find where each notification opens. macOS keeps that database behind Full Disk Access and offers no prompt for it: in System Settings, press + under the list, choose Karui, and turn it on.")
        }
    }

    func openSystemSettings() {
        hasOpenedSystemSettings = true
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    /// For the pane's + button, or dragging the app into the list.
    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func relaunch() {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/open")
        process.arguments = ["-n", Bundle.main.bundlePath]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            SafeDiagnosticLog.shared.record("relaunch failed: \(error.localizedDescription)")
        }
    }

    enum Probe: Equatable, CustomStringConvertible {
        case readable, denied, missing
        case failed(Int32)

        var description: String {
            switch self {
            case .readable: "readable"
            case .denied: "denied"
            case .missing: "database missing"
            case .failed(let code): "open failed, errno \(code) (\(String(cString: strerror(code))))"
            }
        }
    }

    /// EPERM or EACCES without access; ENOENT when the file isn't there.
    private static func probe(_ url: URL) -> Probe {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else {
            switch errno {
            case EPERM, EACCES: return .denied
            case ENOENT: return .missing
            default: return .failed(errno)
            }
        }
        close(descriptor)
        return .readable
    }
}
