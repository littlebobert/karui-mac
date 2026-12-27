import Foundation

/// How many are going to an event, from its page: the calendars don't say. Luma and
/// Meetup only, whose pages carry the event as JSON for their own scripts.
public struct EventAttendance: Equatable, Sendable {
    /// Nil when the page doesn't say, or the host hides it.
    public var going: Int?
    /// Nobody else can sign up, or only for the waitlist.
    public var isFull: Bool

    public init(going: Int?, isFull: Bool) {
        self.going = going
        self.isFull = isFull
    }

    /// Fewer than this, so close to the event, is mostly the host.
    static let fewest = 3

    /// Whether to leave the event out: full, or today or tomorrow with nearly nobody
    /// going. Further ahead a small number says little, since people sign up late.
    func isReasonToSkip(startsAt: Date?, now: Date, timeZone: TimeZone) -> Bool {
        if isFull { return true }
        guard let going, going < Self.fewest, let startsAt else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let dayAfterTomorrow = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: now)) else { return false }
        return startsAt < dayAfterTomorrow
    }
}

enum EventPage {
    /// Whether the page is one of those that can be read.
    static func isReadable(_ url: URL) -> Bool { site(url) != nil }

    /// Nil when the page isn't what's expected: nothing is known, and the event stays.
    static func attendance(inHTML html: String, url: URL) -> EventAttendance? {
        guard let site = site(url), let page = pageProps(in: html) else { return nil }
        switch site {
        case .luma: return luma(page)
        case .meetup: return meetup(page, id: url.lastPathComponent)
        }
    }

    private enum Site { case luma, meetup }

    private static func site(_ url: URL) -> Site? {
        guard let key = PageIdentity.key(for: url.absoluteString) else { return nil }
        if key.hasPrefix("luma.com/") { return .luma }
        if key.hasPrefix("meetup.com/"), key.contains("/events/") { return .meetup }
        return nil
    }

    /// Both sites are made with Next.js, which puts a page's data in one script.
    private static func pageProps(in html: String) -> [String: Any]? {
        guard let id = html.range(of: #"id="__NEXT_DATA__""#),
              let start = html.range(of: ">", range: id.upperBound..<html.endIndex),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let data = try? JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any] else { return nil }
        return (data["props"] as? [String: Any])?["pageProps"] as? [String: Any]
    }

    private static func luma(_ page: [String: Any]) -> EventAttendance? {
        guard let data = (page["initialData"] as? [String: Any])?["data"] as? [String: Any],
              let event = data["event"] as? [String: Any] else { return nil }
        // With the guest list hidden, the count is given as 0.
        let going = event["show_guest_list"] as? Bool == true ? data["guest_count"] as? Int : nil
        let registration = data["registration_availability"] as? String
        return EventAttendance(going: going, isFull: data["sold_out"] as? Bool == true || (registration ?? "open") != "open")
    }

    private static func meetup(_ page: [String: Any], id: String) -> EventAttendance? {
        guard let state = page["__APOLLO_STATE__"] as? [String: Any], let event = state["Event:\(id)"] as? [String: Any] else { return nil }
        // Keyed by the question asked: rsvps({"filter":{"rsvpStatus":["YES"]}}).
        let yes = event.first { $0.key.hasPrefix("rsvps(") && $0.key.contains(#"["YES"]"#) }?.value ?? event["going"]
        let going = (yes as? [String: Any])?["totalCount"] as? Int
        // 0 is no limit.
        let most = event["maxTickets"] as? Int ?? 0
        return EventAttendance(going: going, isFull: most > 0 && (going ?? 0) >= most)
    }
}
