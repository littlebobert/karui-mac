import Foundation

/// The calendars people publish to subscribe to (iCalendar): Luma's city calendars and
/// Meetup groups' own. No pages are scraped.
public enum CalendarFeed {
    /// The feed for a line of Settings: a calendar's address as it is, or a Meetup
    /// group's page. Nil for anything that isn't a web address.
    public static func url(for line: String) -> URL? {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.lowercased().hasPrefix("webcal://") { text = "https://" + text.dropFirst("webcal://".count) }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(), host.contains(".") else { return nil }
        if host == "meetup.com" || host == "www.meetup.com" {
            var path = url.pathComponents.filter { $0 != "/" }
            if let first = path.first, first.range(of: "^[a-z]{2}-[A-Za-z]{2}$", options: .regularExpression) != nil { path.removeFirst() }
            guard let group = path.first else { return nil }
            return URL(string: "https://www.meetup.com/\(group)/events/ical/")
        }
        return url
    }

    /// The feed's coming events, soonest first. A series keeps only its next date.
    public static func events(in text: String, from start: Date, days: Int = 30, timeZone: TimeZone = .current) -> [PickCandidate] {
        let unfolded = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n ", with: "").replacingOccurrences(of: "\n\t", with: "")
        let blocks = unfolded.components(separatedBy: "BEGIN:VEVENT")
        guard blocks.count > 1 else { return [] }
        let calendar = field("X-WR-CALNAME", in: blocks[0])?.value
        let end = start.addingTimeInterval(TimeInterval(days) * 86_400)
        var titles = Set<String>()
        return blocks.dropFirst().compactMap { block -> PickCandidate? in
            guard let title = field("SUMMARY", in: block)?.value, !title.isEmpty,
                  field("STATUS", in: block)?.value.uppercased() != "CANCELLED",
                  let when = field("DTSTART", in: block), let startsAt = date(when.value, parameters: when.parameters, timeZone: timeZone),
                  startsAt >= start, startsAt <= end else { return nil }
            let description = field("DESCRIPTION", in: block)?.value ?? ""
            let link = field("URL", in: block)?.value ?? firstLink(in: description)
            guard let url = link.flatMap(URL.init(string:)), url.scheme == "https" || url.scheme == "http",
                  let id = PageIdentity.key(for: url.absoluteString) else { return nil }
            let organizer = field("ORGANIZER", in: block)?.parameters["CN"]
            return PickCandidate(
                id: id, kind: .event, title: title, url: url, startsAt: startsAt,
                // Luma puts a link here when the address is only for guests.
                place: field("LOCATION", in: block).flatMap { $0.value.contains("://") ? nil : $0.value },
                detail: detail(description),
                source: organizer ?? calendar ?? url.host() ?? ""
            )
        }
        .sorted { ($0.startsAt!, $0.id) < ($1.startsAt!, $1.id) }
        .filter { titles.insert(PageIdentity.title($0.title)).inserted }
    }

    /// The start of what the organizer wrote, without the paragraphs Luma puts before it.
    private static func detail(_ description: String) -> String? {
        let paragraphs = description.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let text = paragraphs.drop { $0.isEmpty || $0.hasPrefix("Get up-to-date information at:") || $0.hasPrefix("Address:") }
            .joined(separator: " ").split(whereSeparator: \.isNewline).joined(separator: " ")
        return text.isEmpty ? nil : String(text.prefix(600))
    }

    private static func firstLink(in text: String) -> String? {
        text.range(of: #"https?://[^\s"<>]+"#, options: .regularExpression).map { String(text[$0]) }
    }

    private static func field(_ name: String, in block: String) -> (value: String, parameters: [String: String])? {
        for line in block.split(separator: "\n") where line.uppercased().hasPrefix(name) {
            // The value starts at the first colon outside quotes: CN="A: B".
            var quoted = false
            guard let colon = line.firstIndex(where: { character in
                if character == "\"" { quoted.toggle() }
                return character == ":" && !quoted
            }) else { continue }
            let head = line[..<colon].split(separator: ";")
            guard head.first?.uppercased() == name else { continue }
            var parameters: [String: String] = [:]
            for part in head.dropFirst() {
                let pair = part.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { parameters[pair[0].uppercased()] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
            return (unescaped(String(line[line.index(after: colon)...])), parameters)
        }
        return nil
    }

    private static func unescaped(_ text: String) -> String {
        var result = "", escaping = false
        for character in text {
            if escaping {
                result.append(character == "n" || character == "N" ? "\n" : character)
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                result.append(character)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func date(_ value: String, parameters: [String: String], timeZone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = value.hasSuffix("Z") ? TimeZone(identifier: "UTC") : parameters["TZID"].flatMap(TimeZone.init(identifier:)) ?? timeZone
        formatter.dateFormat = value.count == 8 ? "yyyyMMdd" : value.hasSuffix("Z") ? "yyyyMMdd'T'HHmmss'Z'" : "yyyyMMdd'T'HHmmss"
        return formatter.date(from: value)
    }
}

/// Hacker News through its open search API (hn.algolia.com): the front page, and the
/// last day's stories people voted for.
public enum HackerNewsFeed {
    public static func urls(now: Date) -> [URL] {
        let since = Int(now.timeIntervalSince1970) - 86_400
        return [
            URL(string: "https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=50")!,
            URL(string: "https://hn.algolia.com/api/v1/search?tags=story&hitsPerPage=60&numericFilters=created_at_i%3E\(since),points%3E40")!,
        ]
    }

    public static func stories(in data: Data) -> [PickCandidate] {
        struct Reply: Decodable {
            struct Hit: Decodable {
                let objectID: String
                let title: String?
                let url: String?
                let points: Int?
                let num_comments: Int?
            }
            let hits: [Hit]
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return [] }
        return reply.hits.compactMap { hit in
            guard let title = hit.title, !title.isEmpty, hit.objectID.allSatisfy(\.isNumber),
                  let url = URL(string: "https://news.ycombinator.com/item?id=\(hit.objectID)") else { return nil }
            let article = hit.url.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" || $0.scheme == "http" ? $0 : nil }
            return PickCandidate(id: "hn-\(hit.objectID)", kind: .story, title: title, url: url, articleURL: article,
                                 source: "\(hit.points ?? 0) points · \(hit.num_comments ?? 0) comments")
        }
    }
}
