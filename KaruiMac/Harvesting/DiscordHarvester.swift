import AppKit
import Foundation
import KaruiLinkKit

/// Discord puts a link to the message in the notification's user info, for its own
/// use when the notification is clicked after Discord restarted:
/// `discord://discord.com/channels/<server>/<channel>/<message>`, with `@me` for the
/// server in a direct message. Nothing has to be looked up; see
/// Experiments/FINDINGS.md.
struct DiscordHarvester: NotificationHarvester {
    let bundleIdentifiers = Set(KnownApp.discord.macBundleIdentifiers)
    var logURL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/discord/logs/renderer_js.log")
    /// When Discord was opened, if it's running.
    var launchedAt: @Sendable () -> Date? = {
        NSWorkspace.shared.runningApplications
            .filter { $0.bundleIdentifier?.lowercased() == "com.hnc.discord" }
            .compactMap(\.launchDate).max()
    }
    /// How long to let Discord write its log before reading it.
    var logDelay: Duration = .seconds(3)

    /// A notification gone this soon after Discord loaded went with all the others.
    static let loadingTime: TimeInterval = 60

    func harvest(_ record: NotificationRecord) async -> HarvestedLink? {
        guard let message = DiscordLink.message(userInfo: record.userInfo) else {
            // The names of what it carries, never the values, in case Discord moved it.
            SafeDiagnosticLog.shared.record(
                "discord: no message link in the notification (it has \(record.userInfo.keys.sorted().joined(separator: ", ")))"
            )
            return nil
        }
        return HarvestedLink(
            link: record.deepLink(as: .discord, url: DiscordLink.webURL(message), opensExactContent: true),
            readProbe: nil, notificationID: record.id
        )
    }

    /// Nothing in Discord's own data is read: it takes a notification away itself
    /// once its channel is read, on any device.
    func isRead(_ probe: ReadProbe) async -> Bool? { nil }

    /// Discord also clears all its notifications each time it loads: opened, updated,
    /// or reloaded. That says nothing about what was read, and on a Mac left on all
    /// day it would take every unread alert off the iPhone.
    func goneMeansRead(now: @Sendable () -> Date) async -> Bool {
        try? await Task.sleep(for: logDelay)
        let now = now()
        func isRecent(_ date: Date?) -> Bool { date.map { now.timeIntervalSince($0) < Self.loadingTime } ?? false }
        if isRecent(launchedAt()) { return false }
        // Without the log there's no telling, so the alert stays.
        guard let log = DiscordLog.tail(of: logURL) else { return false }
        return !isRecent(DiscordLog.lastLoad(in: log))
    }
}

enum DiscordLink {
    struct Message: Equatable {
        /// The server's ID, or `@me` in a direct message.
        let server: String
        let channelID: String
        let messageID: String
    }

    /// The message named by Discord's link, in whichever value holds it.
    static func message(userInfo: [String: String]) -> Message? {
        userInfo.values.lazy.compactMap(message(link:)).first
    }

    static func message(link: String) -> Message? {
        guard let match = link.wholeMatch(
            of: /(?:discord|https):\/\/(?:[a-z]+\.)?discord\.com\/channels\/(@me|\d+)\/(\d+)\/(\d+)/
        ) else { return nil }
        return Message(server: String(match.1), channelID: String(match.2), messageID: String(match.3))
    }

    /// The message's address on the web, which opens Discord on the iPhone at it.
    static func webURL(_ message: Message) -> URL {
        URL(string: "https://discord.com/channels/\(message.server)/\(message.channelID)/\(message.messageID)")!
    }

    /// The channel the message is in.
    static func channelURL(_ message: Message) -> URL {
        URL(string: "https://discord.com/channels/\(message.server)/\(message.channelID)")!
    }

    /// What the Mac opens for a link: Discord's own, since the web address would open
    /// in the browser here. Anything else opens as it is.
    static func macURL(for url: URL) -> URL {
        guard let match = url.absoluteString.wholeMatch(
            of: /https:\/\/(discord\.com\/channels\/(?:@me|\d+)\/\d+(?:\/\d+)?)/
        ) else { return url }
        return URL(string: "discord://\(match.1)") ?? url
    }

    /// The channel a notification only the iPhone got is from, when an earlier message
    /// there was linked: Discord for Mac doesn't announce a reaction to the person's
    /// own message, and the iPhone's title names the channel and server but no IDs.
    @MainActor
    static func channel(for title: String?, knownFrom items: [Inbox.Item]) -> URL? {
        guard let place = DiscordTitle(title).place else { return nil }
        return items.lazy
            .filter { $0.app == KnownApp.discord.rawValue && $0.link?.opensExactContent == true }
            .filter { DiscordTitle($0.verdict?.title).place == place }
            .compactMap { $0.link.flatMap { message(link: $0.url.absoluteString) } }
            .first.map(channelURL)
    }
}

enum DiscordLog {
    /// Enough for the last minute: a load logs around 100 KB.
    static let tailLength: UInt64 = 1_000_000

    static func tail(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(),
              (try? handle.seek(toOffset: end > tailLength ? end - tailLength : 0)) != nil,
              let data = try? handle.readToEnd() ?? Data() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// When Discord last loaded: its first line each time, in this Mac's time, is
    /// `[2027-01-01 17:10:00.070] [info]  [default] [BUILD INFO] Release Channel: …`.
    static func lastLoad(in log: String, timeZone: TimeZone = .current) -> Date? {
        guard let line = log.split(separator: "\n").last(where: { $0.contains("[BUILD INFO]") }),
              let match = line.firstMatch(of: /^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})/) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: String(match.1))
    }
}
