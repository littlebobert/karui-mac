import Foundation

/// What a web page is about, from its HTML: its title and description, then the first
/// of its text. Enough to tell a speech model from any other; not the article.
public enum ArticleText {
    static let longest = 900

    public static func summary(ofHTML html: String) -> String? {
        let html = html.prefix(400_000).replacingOccurrences(
            of: #"(?is)<!--.*?-->|<(script|style|noscript|svg|nav|header|footer|form)\b.*?</\1\s*>"#, with: " ", options: .regularExpression)
        var parts: [String] = []
        if let title = first(#"(?is)<title[^>]*>(.*?)</title>"#, in: html) { parts.append(title) }
        for name in ["description", "og:description"] {
            guard let tag = whole(#"(?is)<meta\b(?=[^>]*(?:name|property)\s*=\s*["']?"# + name + #"["'\s])[^>]*>"#, in: html),
                  let content = first(#"(?is)\bcontent\s*=\s*"([^"]*)""#, in: tag) ?? first(#"(?is)\bcontent\s*=\s*'([^']*)'"#, in: tag) else { continue }
            parts.append(content)
            break
        }
        var rest = html[...]
        while parts.reduce(0, { $0 + $1.count }) < longest,
              let range = rest.range(of: #"(?is)<(p|h1|h2|li)\b[^>]*>.*?</\1\s*>"#, options: .regularExpression) {
            let text = plain(String(rest[range]))
            // Short scraps are menus and buttons.
            if text.count > 40 { parts.append(text) }
            rest = rest[range.upperBound...]
        }
        let text = parts.map(plain).filter { !$0.isEmpty }.joined(separator: " — ")
        return text.isEmpty ? nil : String(text.prefix(longest))
    }

    private static func whole(_ pattern: String, in text: String) -> String? {
        text.range(of: pattern, options: .regularExpression).map { String(text[$0]) }
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return plain(String(text[range]))
    }

    private static func plain(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"),
                                    ("&rsquo;", "’"), ("&mdash;", "—"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
