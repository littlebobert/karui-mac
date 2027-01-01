import Foundation

/// The same notification as each device saw it, when the fingerprints differ: one
/// app fills a field the other leaves empty (Spark for Mac says "No subject" where
/// Spark for iPhone says nothing), or Slack words a post or a direct message
/// differently on each. The Mac joins the iPhone's verdict to its own copy by this,
/// and the iPhone answers the Mac's request to sort a notification with the copy it
/// already filed.
/// Callers check the app and that the two arrived within `window`.
public enum LooseMatch {
    public static let window: TimeInterval = 15 * 60

    public struct Fields: Sendable {
        public var title: String?
        public var subtitle: String?
        public var body: String?

        public init(title: String?, subtitle: String?, body: String?) {
            self.title = title
            self.subtitle = subtitle
            self.body = body
        }
    }

    /// Either way round. The same sender and text, the iPhone sending the subject
    /// and body as one text, subject first; or, in Slack, the same post or direct
    /// message; or, in Discord, the same message in a server's channel.
    public static func sameNotification(app: String, _ one: Fields, _ other: Fields) -> Bool {
        if app == KnownApp.slack.rawValue,
           slackPost(one, other) || slackPost(other, one) || slackDirectMessage(one, other) || slackDirectMessage(other, one)
            || slackGroupMessage(one, other) || slackGroupMessage(other, one) {
            return true
        }
        if app == KnownApp.discord.rawValue, discordMessage(one, other) { return true }
        let title = NotificationFingerprint.normalize(one.title)
        guard !title.isEmpty, title == NotificationFingerprint.normalize(other.title) else { return false }
        let body = NotificationFingerprint.normalize(one.body), otherBody = NotificationFingerprint.normalize(other.body)
        guard !body.isEmpty, !otherBody.isEmpty else { return false }
        if body == otherBody || body.hasSuffix(otherBody) || otherBody.hasSuffix(body) { return true }
        return sameTextAfterSubject(one, body: body, other, otherBody: otherBody, subjectsMayDiffer: app == KnownApp.messages.rawValue)
    }

    /// Shorter than this, two texts from the same sender that start alike, as "Hi"
    /// and "Hi there", aren't taken for one.
    static let sharedStartLength = 20

    /// Spark: the iPhone sends the subject, then the email's first line; the Mac keeps
    /// the subject apart and a longer preview of the text. So: the same subject, as a
    /// subtitle or at the start of the text, and after it the same text as far as
    /// the shorter goes.
    ///
    /// Messages: a group message's subtitle is who it went to, and each device words
    /// that its own way ("To you & Sam" on the iPhone, "To you, Kim & Sam" on the
    /// Mac, which counts the sender). The iPhone's text starts with its own. A short
    /// message matches by its ending; a long one is cut short at each device's own
    /// length, so with `subjectsMayDiffer` each text is read after its own subtitle.
    private static func sameTextAfterSubject(
        _ one: Fields, body: String, _ other: Fields, otherBody: String, subjectsMayDiffer: Bool
    ) -> Bool {
        let subject = NotificationFingerprint.normalize(one.subtitle)
        let otherSubject = NotificationFingerprint.normalize(other.subtitle)
        func afterSubject(_ text: String, _ subject: String) -> Substring? {
            guard !subject.isEmpty else { return Substring(text) }
            guard text.hasPrefix(subject) else { return nil }
            return text.dropFirst(subject.count).drop { $0 == " " }
        }
        let texts: (Substring?, Substring?)
        switch (subject.isEmpty, otherSubject.isEmpty) {
        case (false, false):
            guard subject == otherSubject || subjectsMayDiffer else { return false }
            texts = (afterSubject(body, subject) ?? Substring(body), afterSubject(otherBody, otherSubject) ?? Substring(otherBody))
        case (false, true): texts = (afterSubject(body, subject) ?? Substring(body), afterSubject(otherBody, subject))
        case (true, false): texts = (afterSubject(body, otherSubject), afterSubject(otherBody, otherSubject) ?? Substring(otherBody))
        case (true, true): texts = (Substring(body), Substring(otherBody))
        }
        guard let text = texts.0.map(trimmingEllipsis).map(withoutSpaces),
              let otherText = texts.1.map(trimmingEllipsis).map(withoutSpaces) else { return false }
        let length = min(text.count, otherText.count)
        return length >= sharedStartLength && text.prefix(length) == otherText.prefix(length)
    }

    /// Spaces don't count: an email's text can come with a space before a full stop on
    /// one device ("Hello, name . Your commit") and none on the other.
    private static func withoutSpaces(_ text: Substring) -> String {
        String(text.filter { !$0.isWhitespace })
    }

    /// A preview cut short may end in "…".
    private static func trimmingEllipsis(_ text: Substring) -> Substring {
        var text = text
        while let last = text.last, last == "…" || last == "." || last == " " { text = text.dropLast() }
        return text
    }

    /// Slack shapes a post's notification differently on each device: the iPhone's
    /// is titled by the sender, with "In #channel" (a thread reply) or "To channel"
    /// (a post in the channel) as its subtitle and as the first line of the text it
    /// sends; the Mac's is titled by the workspace, with the channel as its subtitle
    /// and, from a person, "sender: " before the text. The iPhone's text can itself
    /// start "channel @handle: " or "#channel @handle: ". So: the same channel, and
    /// the same text as far as both go, each cut short at its own length. A group
    /// message's "To you, …" is not a channel: `slackGroupMessage` has those.
    public static func slackPost(_ phone: Fields, _ mac: Fields) -> Bool {
        let phoneSubtitle = NotificationFingerprint.normalize(phone.subtitle)
        guard !isSlackGroupSubtitle(phoneSubtitle),
              let prefix = ["in #", "to #", "to "].first(where: phoneSubtitle.hasPrefix) else { return false }
        let channel = phoneSubtitle.dropFirst(prefix.count)
        var macChannel = Substring(NotificationFingerprint.normalize(mac.subtitle))
        if macChannel.hasPrefix("#") { macChannel = macChannel.dropFirst() }
        guard !channel.isEmpty, channel == macChannel else { return false }
        var phoneText = Substring(NotificationFingerprint.normalize(phone.body))
        if phoneText.hasPrefix(phoneSubtitle) {
            phoneText = phoneText.dropFirst(phoneSubtitle.count).drop { $0 == " " }
        }
        if phoneText.hasPrefix("\(channel) @") || phoneText.hasPrefix("#\(channel) @"),
           let colon = phoneText.range(of: ": ") {
            phoneText = phoneText[colon.upperBound...]
        }
        return sameSlackText(phoneText, macBody: mac.body)
    }

    /// A Slack group message: the iPhone's is titled by the sender, with "To you,
    /// Jungo, …, and one other" as its subtitle and as the first line of its text;
    /// the Mac's is titled by the workspace, with everyone in it, the sender among
    /// them, as its subtitle and "sender: " before the text. So: the sender in the
    /// Mac's list, and the same text as far as both go.
    public static func slackGroupMessage(_ phone: Fields, _ mac: Fields) -> Bool {
        let phoneSubtitle = NotificationFingerprint.normalize(phone.subtitle)
        guard isSlackGroupSubtitle(phoneSubtitle) else { return false }
        let sender = NotificationFingerprint.normalize(phone.title)
        let members = NotificationFingerprint.normalize(mac.subtitle).components(separatedBy: ", ")
        guard !sender.isEmpty, members.contains(sender) else { return false }
        var phoneText = Substring(NotificationFingerprint.normalize(phone.body))
        if phoneText.hasPrefix(phoneSubtitle) {
            phoneText = phoneText.dropFirst(phoneSubtitle.count).drop { $0 == " " }
        }
        let macText = NotificationFingerprint.normalize(mac.body)
        guard macText.hasPrefix("\(sender): ") else { return false }
        return sameSlackText(phoneText, macBody: String(macText.dropFirst(sender.count + 2)))
    }

    /// "To you, …" or "To you and …", normalized.
    private static func isSlackGroupSubtitle(_ subtitle: String) -> Bool {
        subtitle.hasPrefix("to you,") || subtitle.hasPrefix("to you and ")
    }

    /// A Slack direct message: the iPhone's is titled by the sender, with no
    /// subtitle; the Mac's is titled by the workspace, with the sender as its
    /// subtitle. A reply in a direct message's thread is titled "Reply from sender"
    /// on the iPhone and is the same as any other on the Mac. So: the same sender,
    /// and the same text as far as both go.
    public static func slackDirectMessage(_ phone: Fields, _ mac: Fields) -> Bool {
        guard NotificationFingerprint.normalize(phone.subtitle).isEmpty else { return false }
        var sender = Substring(NotificationFingerprint.normalize(phone.title))
        if sender.hasPrefix(slackThreadReplyPrefix) { sender = sender.dropFirst(slackThreadReplyPrefix.count) }
        guard !sender.isEmpty, sender == NotificationFingerprint.normalize(mac.subtitle) else { return false }
        return sameSlackText(Substring(NotificationFingerprint.normalize(phone.body)), macBody: mac.body)
    }

    /// How Slack for iPhone titles a reply in a direct message's thread, normalized.
    private static let slackThreadReplyPrefix = "reply from "

    /// A Discord message in a server's channel: the iPhone's is titled "sender
    /// (#channel, server)", the Mac's "sender (#channel, category)", or by the sender
    /// with the channel as its subtitle. So: the same sender, channel, and text. A
    /// direct message is titled by the sender on both.
    public static func discordMessage(_ one: Fields, _ other: Fields) -> Bool {
        let title = DiscordTitle(one.title, subtitle: one.subtitle)
        let otherTitle = DiscordTitle(other.title, subtitle: other.subtitle)
        guard !title.sender.isEmpty, title.sender == otherTitle.sender,
              let channel = title.channel, channel == otherTitle.channel else { return false }
        let text = NotificationFingerprint.normalize(one.body), otherText = NotificationFingerprint.normalize(other.body)
        guard !text.isEmpty, !otherText.isEmpty else { return false }
        if text == otherText { return true }
        let start = trimmingEllipsis(Substring(text)), otherStart = trimmingEllipsis(Substring(otherText))
        let length = min(start.count, otherStart.count)
        return length >= sharedStartLength && start.prefix(length) == otherStart.prefix(length)
    }

    /// The iPhone's text against the Mac's, each cut short at its own length. A bot's
    /// post has no "sender: " before it, and its own text may hold ": ", as in "Tag:
    /// release": so the Mac's text as it is, or after the first ": ".
    private static func sameSlackText(_ phoneText: Substring, macBody: String?) -> Bool {
        let macText = Substring(NotificationFingerprint.normalize(macBody))
        var candidates = [macText]
        if let colon = macText.range(of: ": ") { candidates.append(macText[colon.upperBound...]) }
        return candidates.contains { text in
            let length = min(phoneText.count, text.count, 80)
            return length > 0 && phoneText.prefix(length) == text.prefix(length)
        }
    }
}

/// Who sent a Discord message and where, from its notification's title, normalized.
public struct DiscordTitle: Equatable, Sendable {
    public let sender: String
    /// Without the "#"; nil in a direct message.
    public let channel: String?
    /// The channel with what follows it, as "random, above avalon": on the iPhone the
    /// server, so this names one channel there. Nil without both.
    public let place: String?

    public init(_ title: String?, subtitle: String? = nil) {
        let title = NotificationFingerprint.normalize(title)
        // Names may hold parentheses too: the channel's start with "(#".
        if title.hasSuffix(")"), let open = title.range(of: " (#") {
            sender = String(title[..<open.lowerBound])
            let inside = title[open.upperBound...].dropLast()
            let comma = inside.range(of: ", ")
            channel = String(inside[..<(comma?.lowerBound ?? inside.endIndex)])
            place = comma == nil ? nil : String(inside)
            return
        }
        sender = title
        place = nil
        let subtitle = NotificationFingerprint.normalize(subtitle)
        channel = subtitle.isEmpty ? nil : String(subtitle.drop { $0 == "#" })
    }
}
