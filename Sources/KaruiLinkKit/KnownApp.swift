import Foundation

/// The apps whose notifications the Mac can turn into links, by the name Karui's
/// Shortcut gives them on the iPhone and the bundle identifiers of their Mac apps.
/// LINE isn't one: its notifications identify nothing and its Mac data is encrypted.
public enum KnownApp: String, CaseIterable, Sendable {
    case messages = "Messages"
    case spark = "Spark"
    case slack = "Slack"
    case discord = "Discord"

    /// Lowercased, as Notification Center's database stores them.
    public var macBundleIdentifiers: [String] {
        switch self {
        case .messages: ["com.apple.mobilesms", "com.apple.ichat"]
        case .spark: ["com.readdle.sparkdesktop"]
        case .slack: ["com.tinyspeck.slackmacgap"]
        case .discord: ["com.hnc.discord"]
        }
    }

    /// The URL schemes the Mac's links for the app use. Slack's are mostly the
    /// message's permalink, on the web, which opens Slack on the iPhone; Discord's are
    /// the message's address on the web, which opens Discord there.
    public var linkSchemes: [String] {
        switch self {
        case .messages: ["sms", "imessage"]
        case .spark: ["readdle-spark"]
        case .slack: ["slack", "https"]
        case .discord: ["https"]
        }
    }

    public init?(macBundleIdentifier: String) {
        let identifier = macBundleIdentifier.lowercased()
        guard let app = Self.allCases.first(where: { $0.macBundleIdentifiers.contains(identifier) }) else {
            return nil
        }
        self = app
    }
}
