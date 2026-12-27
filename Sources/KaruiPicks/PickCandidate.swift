import Foundation

/// Something Daily Picks could show: an event from a calendar feed, or a story from
/// Hacker News. All of it is public.
public struct PickCandidate: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case event, story }

    public var id: String
    public var kind: Kind
    public var title: String
    /// Where a click goes: the event's page, or the story's discussion.
    public var url: URL
    /// The article a story is about. Having opened it counts as having seen the story.
    public var articleURL: URL?
    public var startsAt: Date?
    /// Where the event is, for its time as people there read it. Nil for this device's.
    public var timeZoneID: String?
    public var place: String?
    public var detail: String?
    /// The calendar's name, or a story's points and comments.
    public var source: String
    /// How many had signed up for an event when it was picked. Nil when its page doesn't say.
    public var going: Int?

    public var timeZone: TimeZone { timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current }

    public init(id: String, kind: Kind, title: String, url: URL, articleURL: URL? = nil, startsAt: Date? = nil,
                place: String? = nil, detail: String? = nil, source: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.url = url
        self.articleURL = articleURL
        self.startsAt = startsAt
        self.place = place
        self.detail = detail
        self.source = source
    }
}

/// Addresses and titles, compared without what differs between two copies of one page.
public enum PageIdentity {
    /// Everything after the page itself: where the click came from, and the like.
    private static let trackers: Set<String> = [
        "ref", "ref_src", "source", "src", "fbclid", "gclid", "igshid", "mc_cid", "mc_eid", "tk", "si", "s", "cmpid",
    ]
    /// Sites whose pages are told apart by their path alone.
    private static let pathOnly: Set<String> = ["luma.com", "meetup.com", "connpass.com"]

    /// "luma.com/abc" for `https://lu.ma/abc?tk=1#top`. Nil for anything but a web page.
    public static func key(for address: String) -> String? {
        guard let parts = URLComponents(string: address), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", var host = parts.host?.lowercased() else { return nil }
        for prefix in ["www.", "m.", "mobile."] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
        if host == "lu.ma" { host = "luma.com" }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if host == "meetup.com" {
            // The same page in another language: /ja-JP/group/events/1.
            path = path.replacingOccurrences(of: "^/[a-z]{2}-[A-Za-z]{2}(?=/)", with: "", options: .regularExpression).lowercased()
        }
        let site = host.split(separator: ".").suffix(2).joined(separator: ".")
        guard !pathOnly.contains(site) else { return host + path }
        let query = (parts.percentEncodedQueryItems ?? [])
            .filter { !trackers.contains($0.name.lowercased()) && !$0.name.lowercased().hasPrefix("utm_") }
            .map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
        return host + path + (query.isEmpty ? "" : "?" + query)
    }

    /// Letters and digits only, so an event listed on two sites, or titled "… · Luma" in
    /// a browser's history, still matches.
    public static func title(_ title: String) -> String {
        String(title.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

/// What the person has already seen, to leave out: checked on the Mac, whose Safari
/// history it is.
public struct SeenPages: Sendable {
    /// Shorter titles match too much ("Tokyo", "Home").
    static let shortestTitle = 12
    private let wanted: Set<String>
    private let events: [(id: String, title: String)]
    private let byKey: [String: [String]]
    public private(set) var seen: Set<String> = []

    public init(candidates: [PickCandidate]) {
        var byKey: [String: [String]] = [:]
        for candidate in candidates {
            for url in [candidate.url, candidate.articleURL].compactMap({ $0 }) {
                if let key = PageIdentity.key(for: url.absoluteString) { byKey[key, default: []].append(candidate.id) }
            }
        }
        self.byKey = byKey
        wanted = Set(byKey.keys)
        events = candidates.filter { $0.kind == .event }
            .map { ($0.id, PageIdentity.title($0.title)) }.filter { $0.1.count >= Self.shortestTitle }
    }

    public mutating func visit(address: String) {
        guard let key = PageIdentity.key(for: address), wanted.contains(key) else { return }
        seen.formUnion(byKey[key] ?? [])
    }

    /// A page's title in the history: the same event on another site.
    public mutating func visit(title: String) {
        let title = PageIdentity.title(title)
        guard title.count >= Self.shortestTitle else { return }
        for event in events where !seen.contains(event.id) && title.contains(event.title) { seen.insert(event.id) }
    }
}
