import AppKit

/// The folders macOS protects that Karui reads. Full Disk Access opens all of them,
/// and everything else on the Mac. From macOS 27.3, choosing one in an Open panel
/// inside the app opens just that one, including Notification Center's, which System
/// Settings' own Choose Folders doesn't reach. macOS keeps the grant itself, across
/// relaunches, updates, restarts, and files replaced inside the folder, so there's no
/// bookmark to keep (tried on 27.3.1, 2026-12-26).
enum ProtectedFolder: String, CaseIterable, Identifiable, Sendable {
    /// The one Karui can't work without.
    case notificationCenter
    case messages
    case focus
    /// Asked for only when the person turns on leaving out what they've opened.
    case safari

    var id: Self { self }

    /// The folder to choose: the files inside get replaced, so not a file.
    var url: URL { probe.deletingLastPathComponent() }

    /// A file in it that's there on any Mac that uses the app, read to find out
    /// whether the folder is open to Karui.
    var probe: URL {
        switch self {
        case .notificationCenter: NotificationDatabase.standard.url
        case .messages: ChatDatabase.standard.url
        case .focus: MacFocusFiles.directory.appending(path: "Assertions.json")
        case .safari: SafariHistory.folder.appending(path: "History.db")
        }
    }

    /// Untried before macOS 27.3, where Full Disk Access stays the way.
    static var canBeChosen: Bool {
        if #available(macOS 27.3, *) { true } else { false }
    }

    var name: String {
        switch self {
        case .notificationCenter: L10n.string("Notification Center")
        case .messages: L10n.string("Messages")
        case .focus: L10n.string("Focus")
        case .safari: L10n.string("Safari’s history")
        }
    }

    /// What Karui does with it.
    var purpose: String {
        switch self {
        case .notificationCenter:
            L10n.string("Shows your notifications here, and finds where each one opens. Karui needs this one.")
        case .messages:
            L10n.string("Opens the right conversation, notices when you’ve read or answered a message, and knows who you write to.")
        case .focus:
            L10n.string("Shows you Important notifications while a Focus that allows Karui is on.")
        case .safari:
            L10n.string("Leaves what you’ve already opened out of Daily Picks.")
        }
    }

    /// Opens the panel already inside the folder, so Allow chooses it with nothing to
    /// select. False when the person cancels.
    @MainActor
    func choose() -> Bool {
        let delegate = OnlyFolder(url)
        let panel = NSOpenPanel()
        panel.delegate = delegate
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = url
        panel.prompt = L10n.string("Allow")
        panel.message = L10n.format("Click Allow. There’s nothing to select: the folder Karui reads for %@ is already open.", name)
        NSApp.activate()
        return withExtendedLifetime(delegate) { panel.runModal() == .OK }
    }

    /// Dims everything but the folder and the way to it, and doesn't take another.
    private final class OnlyFolder: NSObject, NSOpenSavePanelDelegate {
        private let path: String

        init(_ folder: URL) {
            path = folder.standardizedFileURL.path
        }

        func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
            let candidate = url.standardizedFileURL.path
            return candidate == path || path.hasPrefix(candidate == "/" ? candidate : candidate + "/")
        }

        func panel(_ sender: Any, validate url: URL) throws {
            guard url.standardizedFileURL.path != path else { return }
            throw NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: [
                NSLocalizedDescriptionKey: L10n.string("That’s a different folder."),
                NSLocalizedRecoverySuggestionErrorKey: L10n.format("Cancel and try again, then click Allow without choosing anything. Karui needs only the folder named “%@”.", URL(filePath: path).lastPathComponent)
            ])
        }
    }
}
