import Foundation
import KaruiLinkKit

/// Slack's notification identifier carries the team, the channel, the message's
/// timestamp and, for a reply, its thread's. Slack before late November 2026 gave
/// only the team and the timestamp, so then the channel and thread come from Slack's
/// log of the notifications it showed. The workspace's address comes from Slack's
/// saved state; see Experiments/FINDINGS.md.
struct SlackHarvester: NotificationHarvester {
    let bundleIdentifiers = Set(KnownApp.slack.macBundleIdentifiers)
    var supportDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/Slack")

    func harvest(_ record: NotificationRecord) async -> HarvestedLink? {
        guard let identifier = record.identifier, let message = SlackLink.parseIdentifier(identifier) else {
            SafeDiagnosticLog.shared.record("slack: notification identifier not in the expected form")
            return nil
        }
        let log = message.channelID == nil
            ? try? String(contentsOf: supportDirectory.appending(path: "logs/default/browser.log"), encoding: .utf8)
            : nil
        guard let channelID = message.channelID ?? log.flatMap({ SlackLog.channel(forMessageTimestamp: message.timestamp, in: $0) }) else {
            SafeDiagnosticLog.shared.record("slack: channel not found in the log")
            return nil
        }
        let rootState = try? Data(contentsOf: supportDirectory.appending(path: "storage/root-state.json"))
        let thread = message.channelID != nil
            ? message.thread
            : log.flatMap { SlackLog.thread(forMessageTimestamp: message.timestamp, in: $0) }
        let probe = ReadProbe.slack(teamID: message.teamID, channelID: channelID, timestamp: message.timestamp, thread: thread)
        if let rootState, let workspace = SlackLink.workspaceURL(teamID: message.teamID, rootState: rootState),
           let url = SlackLink.permalink(workspace: workspace, channelID: channelID, timestamp: message.timestamp, thread: thread) {
            return HarvestedLink(link: record.deepLink(as: .slack, url: url, opensExactContent: true), readProbe: probe, notificationID: record.id)
        }
        SafeDiagnosticLog.shared.record("slack: workspace address not found; linking the channel")
        guard let url = SlackLink.channelURL(teamID: message.teamID, channelID: channelID) else { return nil }
        return HarvestedLink(link: record.deepLink(as: .slack, url: url, opensExactContent: false), readProbe: probe, notificationID: record.id)
    }

    /// Slack logs each channel's read marker as it moves; the message is read once
    /// the marker has reached its timestamp. Reading a reply in its thread doesn't
    /// move that marker, so a reply is also read once Slack logs the workspace's
    /// threads as all read after it arrived.
    func isRead(_ probe: ReadProbe) async -> Bool? {
        guard case .slack(let teamID, let channelID, let timestamp, let thread) = probe else { return nil }
        guard let log = try? String(contentsOf: supportDirectory.appending(path: "logs/default/webapp-console.log"), encoding: .utf8) else {
            return nil
        }
        let lastRead = SlackLog.lastRead(channelID: channelID, in: log)
        if let lastRead, (Double(lastRead) ?? 0) >= (Double(timestamp) ?? .infinity) { return true }
        if let thread, thread != timestamp,
           SlackLog.threadsWereRead(afterReply: timestamp, teamID: teamID, in: log) {
            return true
        }
        return lastRead == nil ? nil : false
    }
}

enum SlackLink {
    struct MessageIdentifier: Equatable {
        let teamID: String
        /// Slack's `ts`, seconds and a six-digit sequence: `1791879249.798639`.
        let timestamp: String
        /// Only in Slack's newer identifiers.
        var channelID: String? = nil
        /// A reply's thread, the `ts` of its first message; only in newer identifiers.
        var thread: String? = nil
    }

    /// `req.iden` is `<team ID>|msg|<channel ID>|<ts>`, with `|<thread ts>` after a
    /// reply's (Slack 4.53.292 on); before that it was `<team ID>_<ts>`.
    static func parseIdentifier(_ identifier: String) -> MessageIdentifier? {
        if let match = identifier.wholeMatch(of: /([TE][A-Z0-9]+)\|msg\|([A-Z0-9]+)\|(\d+\.\d+)(?:\|(\d+\.\d+))?/) {
            return MessageIdentifier(
                teamID: String(match.1), timestamp: String(match.3),
                channelID: String(match.2), thread: match.4.map(String.init)
            )
        }
        guard let match = identifier.wholeMatch(of: /([TE][A-Z0-9]+)_(\d+\.\d+)/) else { return nil }
        return MessageIdentifier(teamID: String(match.1), timestamp: String(match.2))
    }

    /// The message's permalink, which opens Slack on the iPhone at the message. A
    /// reply also names its thread's first message, so it opens in the thread.
    static func permalink(workspace: URL, channelID: String, timestamp: String, thread: String? = nil) -> URL? {
        let url = workspace.appending(path: "archives/\(channelID)/p\(timestamp.replacingOccurrences(of: ".", with: ""))")
        guard let thread, thread != timestamp else { return url }
        return url.appending(queryItems: [URLQueryItem(name: "thread_ts", value: thread)])
    }

    /// Opens the channel or direct message, when the message itself can't be linked.
    static func channelURL(teamID: String, channelID: String) -> URL? {
        URL(string: "slack://channel?team=\(teamID)&id=\(channelID)")
    }

    /// What the Mac opens for a link. Slack for Mac claims only `slack://` links, so
    /// the permalink, which opens Slack on the iPhone, went through the browser first
    /// here. It becomes Slack's own link to the same message, with the team found by
    /// the workspace's address; anything else, or a workspace not on this Mac, opens
    /// as it is.
    static func macURL(
        for url: URL,
        supportDirectory: URL = SlackHarvester().supportDirectory
    ) -> URL {
        guard let rootState = try? Data(contentsOf: supportDirectory.appending(path: "storage/root-state.json")) else {
            return url
        }
        return appURL(forPermalink: url, rootState: rootState) ?? url
    }

    /// `https://<workspace>/archives/<channel>/p<ts without the dot>` as
    /// `slack://channel?team=<team>&id=<channel>&message=<ts>`, with the permalink's
    /// `thread_ts` when it has one.
    static func appURL(forPermalink url: URL, rootState: Data) -> URL? {
        let parts = url.pathComponents
        guard url.scheme == "https", let host = url.host(), parts.count == 4, parts[1] == "archives",
              parts[3].hasPrefix("p") else { return nil }
        let digits = parts[3].dropFirst()
        guard digits.count > 6, digits.allSatisfy(\.isNumber),
              let teamID = teamID(forHost: host, rootState: rootState) else { return nil }
        var components = URLComponents()
        components.scheme = "slack"
        components.host = "channel"
        components.queryItems = [
            URLQueryItem(name: "team", value: teamID),
            URLQueryItem(name: "id", value: parts[2]),
            URLQueryItem(name: "message", value: "\(digits.dropLast(6)).\(digits.suffix(6))"),
        ]
        if let thread = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "thread_ts" }) {
            components.queryItems?.append(thread)
        }
        return components.url
    }

    /// The team whose saved address has this host, from `storage/root-state.json`.
    static func teamID(forHost host: String, rootState: Data) -> String? {
        guard let state = try? JSONSerialization.jsonObject(with: rootState) as? [String: Any],
              let workspaces = state["workspaces"] as? [String: Any] else { return nil }
        return workspaces.first { _, value in
            ((value as? [String: Any])?["url"] as? String).flatMap(URL.init(string:))?.host()?.lowercased() == host.lowercased()
        }?.key
    }

    /// `workspaces.<team ID>.url` in Slack's `storage/root-state.json`. The `url` is
    /// used rather than the `domain`, for workspaces with addresses of their own.
    static func workspaceURL(teamID: String, rootState: Data) -> URL? {
        guard let state = try? JSONSerialization.jsonObject(with: rootState) as? [String: Any],
              let workspaces = state["workspaces"] as? [String: Any],
              let workspace = workspaces[teamID] as? [String: Any],
              let url = workspace["url"] as? String else {
            return nil
        }
        return URL(string: url)
    }
}

enum SlackLog {
    /// The furthest read marker logged for a channel: lines like
    /// `Counting unreads in D0123456789 because last_read changed to 1791879249.798639`.
    static func lastRead(channelID: String, in log: String) -> String? {
        var latest: (value: Double, text: String)?
        for line in log.split(separator: "\n") where line.contains("Counting unreads in \(channelID) ") {
            guard let match = line.firstMatch(of: /last_read changed to (\d+\.\d+)/),
                  let value = Double(match.1) else { continue }
            if latest == nil || value > latest!.value { latest = (value, String(match.1)) }
        }
        return latest?.text
    }

    /// Whether Slack logged the workspace's threads as all read once this reply had
    /// arrived: a line like
    /// `[RTM-THREADS] (T0123ABCDEF) update_global_thread_state has_unreads:false mention_count:0 ts:1791879249.798639`
    /// that comes after the log first names the reply, or whose own timestamp is no
    /// earlier than the reply's (the reply the mark reached, or the time of the
    /// event), for when the log has turned over since the reply arrived. With another
    /// thread still unread Slack never logs the line, and the reply counts as unread.
    static func threadsWereRead(afterReply timestamp: String, teamID: String, in log: String) -> Bool {
        guard let reply = Double(timestamp) else { return false }
        var hasArrived = false
        for line in log.split(separator: "\n") {
            if line.contains("(\(teamID)) update_global_thread_state has_unreads:false") {
                if hasArrived { return true }
                if let match = line.firstMatch(of: /\bts:(\d+\.\d+)/), let value = Double(match.1), value >= reply { return true }
            } else if !hasArrived, line.contains(timestamp) {
                hasArrived = true
            }
        }
        return false
    }

    /// Slack logs each notification it shows as a pretty-printed JSON object, one
    /// key per line, with `"msg": "<ts>"` and `"channel": "<ID>"` among them. The
    /// search stays inside that object: its lines between a lone `{` and a lone `}`.
    static func channel(forMessageTimestamp timestamp: String, in log: String) -> String? {
        value(of: /"channel":\s*"([A-Z0-9]+)"/, forMessageTimestamp: timestamp, in: log)
    }

    /// The first message of the thread a reply is in: `"thread_ts": "<ts>"` in the
    /// same object, which a post outside a thread doesn't have.
    static func thread(forMessageTimestamp timestamp: String, in log: String) -> String? {
        value(of: /"thread_ts":\s*"(\d+\.\d+)"/, forMessageTimestamp: timestamp, in: log)
    }

    private static func value(of pattern: Regex<(Substring, Substring)>, forMessageTimestamp timestamp: String, in log: String) -> String? {
        let lines = log.split(separator: "\n", omittingEmptySubsequences: false)
        let marker = "\"msg\": \"\(timestamp)\""
        guard let index = lines.lastIndex(where: { $0.contains(marker) }) else { return nil }
        let isBoundary = { (line: Substring, brace: String) in
            line.trimmingCharacters(in: .whitespaces) == brace
        }
        let start = lines[...index].lastIndex { isBoundary($0, "{") } ?? index
        let end = lines[index...].firstIndex { isBoundary($0, "}") } ?? index
        for line in lines[start...end] {
            if let match = line.firstMatch(of: pattern) {
                return String(match.1)
            }
        }
        return nil
    }
}
