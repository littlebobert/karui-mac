import XCTest
@testable import KaruiPicks

final class KaruiPicksTests: XCTestCase {
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private var now: Date { ISO8601DateFormatter().date(from: "2026-12-25T00:00:00Z")! }

    private let feed = """
    BEGIN:VCALENDAR\r
    X-WR-CALNAME:Tokyo\r
    BEGIN:VEVENT\r
    DTSTART:20261226T050000Z\r
    ORGANIZER;CN="AI: x XR":MAILTO:a@b.c\r
    SUMMARY:Swift\\, AI and\r
      friends\r
    DESCRIPTION:Get up-to-date information at: https://luma.com/abc\\n\\nAddress:\\nShibuya\\nTokyo\\n\\nTalks in\r
      English.\r
    LOCATION:https://luma.com/event/evt-1\r
    STATUS:TENTATIVE\r
    END:VEVENT\r
    BEGIN:VEVENT\r
    DTSTART;TZID=Asia/Tokyo:20270123T120000\r
    SUMMARY:Dev Japan - 77\r
    URL;VALUE=URI:https://www.meetup.com/devjapan/events/1/\r
    END:VEVENT\r
    BEGIN:VEVENT\r
    DTSTART;TZID=Asia/Tokyo:20270116T120000\r
    SUMMARY:Dev Japan - 77\r
    URL;VALUE=URI:https://www.meetup.com/devjapan/events/0/\r
    END:VEVENT\r
    BEGIN:VEVENT\r
    DTSTART:20261227T050000Z\r
    SUMMARY:Called off\r
    URL:https://luma.com/off\r
    STATUS:CANCELLED\r
    END:VEVENT\r
    BEGIN:VEVENT\r
    DTSTART:20261224T050000Z\r
    SUMMARY:Yesterday\r
    URL:https://luma.com/old\r
    END:VEVENT\r
    END:VCALENDAR\r
    """

    func testReadsAFeed() {
        let events = CalendarFeed.events(in: feed, from: now, timeZone: tokyo)
        XCTAssertEqual(events.map(\.title), ["Swift, AI and friends", "Dev Japan - 77"])
        XCTAssertEqual(events[0].url.absoluteString, "https://luma.com/abc")
        XCTAssertEqual(events[0].source, "AI: x XR")
        XCTAssertEqual(events[0].detail, "Talks in English.")
        XCTAssertNil(events[0].place)
        XCTAssertEqual(events[1].source, "Tokyo")
        // A series keeps its next date, read in its own time zone.
        XCTAssertEqual(events[1].startsAt, ISO8601DateFormatter().date(from: "2027-01-16T03:00:00Z"))
    }

    func testFeedAddresses() {
        XCTAssertEqual(CalendarFeed.url(for: "meetup.com/ja-JP/devjapan/")?.absoluteString, "https://www.meetup.com/devjapan/events/ical/")
        XCTAssertEqual(CalendarFeed.url(for: " webcal://example.com/a.ics ")?.absoluteString, "https://example.com/a.ics")
        XCTAssertNil(CalendarFeed.url(for: "file:///etc/passwd"))
        XCTAssertNil(CalendarFeed.url(for: "tokyo"))
    }

    func testCities() {
        typealias City = CalendarFeed.City
        XCTAssertEqual(Set(City.all.map(\.id)).count, City.all.count)
        for city in City.all {
            XCTAssertNotNil(city.timeZone, city.name)
            XCTAssertEqual(city.calendars.compactMap(CalendarFeed.url(for:)).map(\.absoluteString), city.calendars, city.name)
        }
        XCTAssertEqual(City(id: "tokyo")?.calendars.count, 22)
        XCTAssertNil(City(id: "atlantis"))
        func near(_ zone: String) -> String? { City.near(TimeZone(identifier: zone)!)?.id }
        XCTAssertEqual(near("Asia/Tokyo"), "tokyo")
        XCTAssertEqual(near("America/New_York"), "nyc")
        XCTAssertEqual(near("America/Sao_Paulo"), "saopaulo")
        XCTAssertEqual(near("Asia/Saigon"), "ho-chi-minh-city")
        // Three cities in India, none of them Kolkata: the person chooses.
        XCTAssertNil(near("Asia/Calcutta"))
        XCTAssertEqual(Set(City.sharing(TimeZone(identifier: "Asia/Calcutta")!).map(\.id)), ["bengaluru", "mumbai", "new-delhi"])
        XCTAssertNil(near("Africa/Johannesburg"))
        XCTAssertTrue(City.sharing(TimeZone(identifier: "Asia/Kathmandu")!).isEmpty)
    }

    /// An event is at the time it is in its own city, wherever the device is.
    func testTimesAreTheCitys() {
        var event = PickCandidate(id: "a", kind: .event, title: "Pub quiz", url: URL(string: "https://luma.com/a")!,
                                  startsAt: ISO8601DateFormatter().date(from: "2027-01-16T19:00:00Z"), source: "Luma")
        event.timeZoneID = "Europe/London"
        let prompt = PickQuestion(candidates: [event]).prompt(
            kind: .event, taste: .init(likes: "quizzes", dislikes: ""), city: nil, language: "English", now: now, timeZone: tokyo)
        XCTAssertTrue(prompt.contains("Pub quiz | Sat Jan 16 19:00"), prompt)
    }

    func testAddressesForTheMac() throws {
        let sources = PickSources(city: .init(id: "osaka"), calendars: ["meetup.com/devjapan"], hackerNews: true)
        let decoded = try JSONDecoder().decode(PickAddresses.self, from: JSONEncoder().encode(sources.addresses))
        XCTAssertEqual(decoded.sources, PickSources(city: nil, calendars: CalendarFeed.City(id: "osaka")!.calendars + ["meetup.com/devjapan"], hackerNews: true))
    }

    func testPageIdentity() {
        XCTAssertEqual(PageIdentity.key(for: "https://lu.ma/abc?tk=1#x"), PageIdentity.key(for: "http://www.luma.com/abc/"))
        XCTAssertEqual(PageIdentity.key(for: "https://www.meetup.com/ja-JP/DevJapan/events/1/?eventOrigin=find"), "meetup.com/devjapan/events/1")
        XCTAssertNotEqual(PageIdentity.key(for: "https://news.ycombinator.com/item?id=1"), PageIdentity.key(for: "https://news.ycombinator.com/item?id=2"))
        XCTAssertEqual(PageIdentity.key(for: "https://a.com/p?utm_source=hn&b=2&a=1"), "a.com/p?a=1&b=2")
        XCTAssertNil(PageIdentity.key(for: "file:///x"))
    }

    func testSeenPages() {
        func candidate(_ id: String, _ kind: PickCandidate.Kind, _ title: String, _ url: String, article: String? = nil) -> PickCandidate {
            PickCandidate(id: id, kind: kind, title: title, url: URL(string: url)!, articleURL: article.flatMap(URL.init(string:)), source: "")
        }
        var seen = SeenPages(candidates: [
            candidate("a", .event, "Robotics in the age of AI #7", "https://luma.com/a"),
            candidate("b", .event, "Party", "https://luma.com/b"),
            candidate("c", .story, "A long story title here", "https://news.ycombinator.com/item?id=5", article: "https://blog.example/post"),
            candidate("d", .event, "Another long event title", "https://luma.com/d"),
        ])
        seen.visit(title: "Robotics in the age of AI #7 - connpass")
        seen.visit(title: "Party planning for beginners")
        seen.visit(title: "A long story title here")
        XCTAssertEqual(seen.seen, ["a"])
        seen.visit(address: "https://blog.example/post?utm_source=hn")
        seen.visit(address: "https://luma.com/")
        XCTAssertEqual(seen.seen, ["a", "c"])
    }

    func testListKeepsWhatWasShownAndMarked() {
        func story(_ id: String) -> PickCandidate { PickCandidate(id: id, kind: .story, title: "T\(id)", url: URL(string: "https://a.b/\(id)")!, source: "") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyo
        var list = PickList()
        // 9:00 in Tokyo.
        XCTAssertTrue(PickList.isDue(now: now, chosenAt: nil, from: 8, calendar: calendar))
        XCTAssertFalse(PickList.isDue(now: now, chosenAt: nil, from: 10, calendar: calendar))
        XCTAssertFalse(PickList.isDue(now: now, chosenAt: now.addingTimeInterval(-3600), from: 8, calendar: calendar))
        XCTAssertTrue(PickList.isDue(now: now, chosenAt: now.addingTimeInterval(-86_400), from: 8, calendar: calendar))
        list.replace(with: ["1", "2"].map { .init(candidate: story($0), reason: "r") }, now: now)
        list.mark("1", .more)
        XCTAssertEqual(list.liked, ["T1"])
        let all = ["1", "2", "3"].map(story)
        XCTAssertEqual(list.unshown(of: all, now: now, calendar: calendar).map(\.id), ["2", "3"])
        XCTAssertEqual(list.unshown(of: all, now: now.addingTimeInterval(86_400), calendar: calendar).map(\.id), ["3"])
        list.mark("1", .more)
        XCTAssertEqual(list.liked, [])
        // A list saved before a field was added still opens.
        XCTAssertNoThrow(try JSONDecoder().decode(PickList.self, from: Data(#"{"picks":[],"shown":{},"liked":[],"disliked":[]}"#.utf8)))
    }

    func testChoosesInTwoQuestions() async {
        let candidates = ["Alpha", "Beta"].map { PickCandidate(id: $0, kind: .story, title: $0, url: URL(string: "https://a.b/\($0)")!, source: "") }
        let taste = PickQuestion.Taste(likes: "x", dislikes: "")
        let chosen = await PickFinder.choose(from: candidates, taste: taste, city: nil, language: "English", now: now) { prompt in
            .answered(prompt.hasPrefix("Someone wrote what they like") ? #"{"likes":[{"like":"x","must":["x"]}]}"# : prompt.hasPrefix("You choose")
                ? #"{"picks":[{"number":1,"title":"Alpha","reason":"a"},{"number":2,"title":"Beta","reason":"b"}]}"#
                : #"{"checks":[{"number":1,"must":{"x":false}},{"number":2,"must":{"x":true},"reason":"Read"}]}"#)
        }
        XCTAssertEqual(try? chosen.get(), [.init(candidate: candidates[1], reason: "Read")])
        let limited = await PickFinder.choose(from: candidates, taste: taste, city: nil, language: "English", now: now) { _ in .failed(.limited) }
        XCTAssertEqual(limited, .failure(.limited))
    }

    func testLikesAreTakenApart() async {
        XCTAssertEqual(PickQuestion.likes(from: #"{"likes":[{"like":"新しい音声AI","must":["新しい","音声AI"]},{"like":"new","must":["New"]}]}"#), [.init(name: "新しい音声AI", musts: ["音声AI"])])
        XCTAssertNil(PickQuestion.likes(from: #"{"likes":[{"like":"a","must":["b"], ["c"]}]}"#))
        XCTAssertNil(PickQuestion.likes(from: #"{"likes":[]}"#))
        // Asked again once, then given up.
        let candidate = PickCandidate(id: "a", kind: .story, title: "Alpha", url: URL(string: "https://a.b")!, source: "")
        let asked = Counter()
        let answer = await PickFinder.choose(from: [candidate], taste: .init(likes: "x", dislikes: ""), city: nil, language: "English", now: now) { _ in
            await asked.add()
            return .answered("?")
        }
        XCTAssertEqual(answer, .failure(.noAnswer))
        let count = await asked.count
        XCTAssertEqual(count, 2)
    }

    private actor Counter {
        var count = 0
        func add() { count += 1 }
    }

    func testArticleText() {
        let html = """
        <html><head><title>Puli 1.5 &amp; more</title><script>var a = "<p>not this one, though it is long enough to count</p>"</script>
        <meta property="og:description" content="A model for the desk."></head><body><nav><p>Home, Pricing, and a long menu that nobody should ever read</p></nav>
        <p>Menu</p><p>Our open <b>language</b> model writes code and answers questions.</p></body></html>
        """
        XCTAssertEqual(ArticleText.summary(ofHTML: html), "Puli 1.5 & more — A model for the desk. — Our open language model writes code and answers questions.")
        XCTAssertNil(ArticleText.summary(ofHTML: "%PDF"))
    }

    private func page(_ json: String) -> String {
        #"<html><script id="__NEXT_DATA__" type="application/json" crossorigin="anonymous">{"props":{"pageProps":"# + json + "}}</script></html>"
    }

    private func luma(_ guests: Int, shown: Bool = true, registration: String = "open") -> String {
        page(#"{"initialData":{"data":{"guest_count":\#(guests),"sold_out":false,"registration_availability":"\#(registration)","event":{"show_guest_list":\#(shown)}}}}"#)
    }

    func testEventPages() {
        let url = URL(string: "https://luma.com/abc?tk=1")!
        XCTAssertEqual(EventPage.attendance(inHTML: luma(24), url: url), .init(going: 24, isFull: false))
        XCTAssertEqual(EventPage.attendance(inHTML: luma(0), url: url), .init(going: 0, isFull: false))
        // Hidden isn't empty.
        XCTAssertEqual(EventPage.attendance(inHTML: luma(0, shown: false), url: url), .init(going: nil, isFull: false))
        XCTAssertEqual(EventPage.attendance(inHTML: luma(32, registration: "waitlist"), url: url), .init(going: 32, isFull: true))
        let meetup = URL(string: "https://www.meetup.com/ja-JP/some-group/events/123/")!
        func meetupPage(_ going: Int, most: Int) -> String {
            page(#"{"__APOLLO_STATE__":{"Event:9":{"going":{"totalCount":50}},"Event:123":{"maxTickets":\#(most),"rsvps({\"filter\":{\"rsvpStatus\":[\"WAITLIST\"]}})":{"totalCount":7},"rsvps({\"filter\":{\"rsvpStatus\":[\"YES\"]}})":{"totalCount":\#(going)}}}}"#)
        }
        XCTAssertEqual(EventPage.attendance(inHTML: meetupPage(15, most: 0), url: meetup), .init(going: 15, isFull: false))
        XCTAssertEqual(EventPage.attendance(inHTML: meetupPage(1, most: 3), url: meetup), .init(going: 1, isFull: false))
        XCTAssertEqual(EventPage.attendance(inHTML: meetupPage(3, most: 3), url: meetup), .init(going: 3, isFull: true))
        // A page that changed, or isn't an event's, says nothing.
        XCTAssertNil(EventPage.attendance(inHTML: "<html></html>", url: url))
        XCTAssertNil(EventPage.attendance(inHTML: page("{}"), url: meetup))
        XCTAssertFalse(EventPage.isReadable(URL(string: "https://www.meetup.com/some-group/")!))
        XCTAssertFalse(EventPage.isReadable(URL(string: "https://example.com/events/1")!))
    }

    func testNearlyEmptyIsOnlyForTodayAndTomorrow() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        // 2 in the morning on the 27th in Tokyo, still the 26th in UTC.
        let night = ISO8601DateFormatter().date(from: "2026-12-26T17:00:00Z")!
        func skips(_ going: Int?, full: Bool = false, _ start: String) -> Bool {
            EventAttendance(going: going, isFull: full).isReasonToSkip(startsAt: ISO8601DateFormatter().date(from: start), now: night, timeZone: tokyo)
        }
        XCTAssertTrue(skips(1, "2026-12-27T19:00:00+09:00"))
        XCTAssertTrue(skips(2, "2026-12-28T23:00:00+09:00"))
        XCTAssertFalse(skips(1, "2026-12-29T00:00:00+09:00"))
        XCTAssertFalse(skips(3, "2026-12-27T19:00:00+09:00"))
        XCTAssertFalse(skips(nil, "2026-12-27T19:00:00+09:00"))
        XCTAssertTrue(skips(40, full: true, "2027-01-20T19:00:00+09:00"))
    }

    func testEventsAreCheckedForGuests() async {
        func event(_ id: String) -> PickCandidate {
            PickCandidate(id: id, kind: .event, title: "Event \(id)", url: URL(string: "https://luma.com/\(id)")!, startsAt: now.addingTimeInterval(3_600), source: "Luma")
        }
        let pages = ["empty": luma(1), "full": luma(30, registration: "waitlist"), "busy": luma(12), "hidden": luma(0, shown: false)]
        let events = ["empty", "full", "busy", "hidden", "unread"].map(event)
        let choices = events.map { PickQuestion.Choice(candidate: $0, reason: "") }
        let kept = await PickFinder.withAttendance(choices, now: now) { pages[$0.lastPathComponent] }
        XCTAssertEqual(kept.map(\.candidate.id), ["busy", "hidden", "unread"])
        XCTAssertEqual(kept.map(\.candidate.going), [12, nil, nil])
        // With none left, there's nothing to check, and that isn't a failure.
        let asked = Counter()
        let answer = await PickFinder.choose(
            from: [events[0]], taste: .init(likes: "events", dislikes: ""), city: nil, language: "English", now: now, page: { pages[$0.lastPathComponent] }
        ) { _ in
            await asked.add()
            return .answered(await asked.count == 1 ? #"{"likes":[{"like":"events","must":["event"]}]}"# : #"{"picks":[{"number":1,"title":"Event empty"}]}"#)
        }
        XCTAssertEqual(try? answer.get(), [])
        let count = await asked.count
        XCTAssertEqual(count, 2)
        // A list saved before the count was read still opens.
        XCTAssertNil(try JSONDecoder().decode(PickCandidate.self, from: Data(#"{"id":"a","kind":"event","title":"A","url":"https://a.b","source":""}"#.utf8)).going)
    }

    func testStoriesAndChoices() throws {
        let data = Data(#"{"hits":[{"objectID":"1","title":"One","url":"https://a.com","points":50,"num_comments":3},{"objectID":"2","title":"Ask HN","url":null,"points":1,"num_comments":0},{"objectID":"x","title":"Bad"},{"objectID":"3","title":"Odd","url":"javascript:alert(1)"}]}"#.utf8)
        let stories = HackerNewsFeed.stories(in: data)
        XCTAssertEqual(stories.map(\.id), ["hn-1", "hn-2", "hn-3"])
        XCTAssertNil(stories[2].articleURL)
        let question = PickQuestion(candidates: stories)
        let choices = question.choices(from: "```json\n{\"picks\":[{\"number\":2,\"title\":\"Ask HN\",\"reason\":\"Good\\nfit\"},{\"number\":9,\"title\":\"Nine\"},{\"number\":2,\"title\":\"Ask\"},{\"number\":1,\"title\":\"Odd\"},{\"number\":1}]}\n```")
        XCTAssertEqual(choices, [.init(candidate: stories[1], reason: "Good fit"), .init(candidate: stories[2], reason: "")])
        XCTAssertEqual(question.choices(from: #"{"picks":[]}"#), [])
        XCTAssertNil(question.choices(from: "Sorry"))
        let both = [PickQuestion.Choice(candidate: stories[0], reason: ""), .init(candidate: stories[1], reason: "")]
        let likes = [PickQuestion.Like(name: "speech AI models", musts: ["speech AI", "model"]), .init(name: "speech AI", musts: ["speech AI"])]
        // A language model lacks a part, and a wider like covers what the narrower one missed.
        XCTAssertEqual(PickQuestion.passed(both, likes: likes, answer: #"{"checks":[{"number":1,"like":1,"must":{"speech AI":false,"model":true}},{"number":2,"like":1,"must":{"Speech AI":true,"model":false},"reason":"Read"}]}"#), [.init(candidate: stories[1], reason: "Read")])
        // Neither unwanted, nor with parts left out, nor unmentioned.
        XCTAssertEqual(PickQuestion.passed(both, likes: likes, answer: #"{"checks":[{"number":1,"must":{"speech AI":true},"unwanted":true}]}"#), [])
        XCTAssertEqual(PickQuestion.passed(both, likes: [likes[0]], answer: #"{"checks":[{"number":1,"must":{"model":true}},{"number":2}]}"#), [])
        XCTAssertNil(PickQuestion.passed(both, likes: likes, answer: "yes"))
        let prompt = question.prompt(kind: .story, taste: .init(likes: "Swift", dislikes: "", liked: ["Old"]), city: "Tokyo", language: "English", now: now)
        XCTAssertTrue(prompt.contains("1. One | 50 points · 3 comments | a.com"))
        XCTAssertFalse(prompt.contains("What they don't want"))
    }

    func testAStoryCanInviteToAnEventOnlyInTheirCity() async {
        let stories = ["Here", "Elsewhere", "Online", "Article"].map {
            PickCandidate(id: $0, kind: .story, title: $0, url: URL(string: "https://a.b/\($0)")!, source: "")
        }
        let prompts = Prompts()
        let answer = await PickFinder.choose(
            from: stories, taste: .init(likes: "tech meetups", dislikes: ""), city: .init(id: "tokyo"), language: "English", now: now
        ) { prompt in
            await prompts.add(prompt)
            return .answered(prompt.hasPrefix("Someone wrote what they like") ? #"{"likes":[{"like":"tech meetups","must":["tech"]}]}"# : prompt.hasPrefix("You choose")
                ? #"{"picks":[{"number":1,"title":"Here"},{"number":2,"title":"Elsewhere"},{"number":3,"title":"Online"},{"number":4,"title":"Article"}]}"#
                : #"{"checks":[{"number":1,"must":{"tech":true},"attend":"here"},{"number":2,"must":{"tech":true},"attend":"Elsewhere"},{"number":3,"must":{"tech":true},"attend":"online"},{"number":4,"must":{"tech":true},"attend":null}]}"#)
        }
        XCTAssertEqual((try? answer.get())?.map(\.candidate.id), ["Here", "Online", "Article"])
        let asked = await prompts.all
        XCTAssertTrue(asked[1].contains("held in person anywhere but Tokyo"))
        XCTAssertTrue(asked[2].contains("in or right around Tokyo"))

        let choice = PickQuestion.Choice(candidate: stories[0], reason: "")
        XCTAssertEqual(PickQuestion.passed([choice], likes: [.init(name: "tech", musts: ["tech"])], answer: #"{"checks":[{"number":1,"attend":"in person","must":{"tech":true}}]}"#), [])

        // Events come from the city's own calendars, so they aren't asked about it.
        let event = PickCandidate(id: "e", kind: .event, title: "Meetup", url: URL(string: "https://a.b/e")!, source: "")
        for (candidate, city) in [(event, "Tokyo"), (stories[0], nil)] {
            let check = PickQuestion.checkPrompt([.init(candidate: candidate, reason: "")], likes: [], taste: .init(likes: "", dislikes: ""), city: city, language: "English")
            XCTAssertEqual(check.contains("attend"), candidate.kind == .story)
            XCTAssertFalse(check.contains("Tokyo"))
            XCTAssertEqual(check.contains("wherever that is"), candidate.kind == .story)
        }
    }

    private actor Prompts {
        var all: [String] = []
        func add(_ prompt: String) { all.append(prompt) }
    }
}
