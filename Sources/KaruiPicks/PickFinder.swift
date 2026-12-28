import Foundation

/// Where picks come from, as chosen in Settings.
public struct PickSources: Equatable, Sendable {
    public var city: CalendarFeed.City?
    /// The person's own calendars, as typed.
    public var calendars: [String]
    public var hackerNews: Bool

    public init(city: CalendarFeed.City?, calendars: [String], hackerNews: Bool) {
        self.city = city
        self.calendars = calendars
        self.hackerNews = hackerNews
    }

    public var hasEvents: Bool { city != nil || !calendars.isEmpty }

    /// For Karui for Mac: calendars alone, so one from before a city was added can still
    /// read its events.
    public var addresses: PickAddresses { PickAddresses(calendars: (city?.calendars ?? []) + calendars, hackerNews: hackerNews) }
}

/// What to read, without what it's for: sent to Karui for Mac.
public struct PickAddresses: Codable, Equatable, Sendable {
    public var calendars: [String]
    public var hackerNews: Bool

    public init(calendars: [String], hackerNews: Bool) {
        self.calendars = calendars
        self.hackerNews = hackerNews
    }

    public var sources: PickSources { PickSources(city: nil, calendars: calendars, hackerNews: hackerNews) }
}

/// What the chat model said, however the app reached it.
public enum PickAnswer: Equatable, Sendable {
    case answered(String)
    case failed(PickProblem)
}

/// Reads the public lists and has the model choose from them: the same on the iPhone
/// and the Mac, which differ in how they ask the model and what they know was opened.
public enum PickFinder {
    public struct Listings: Sendable {
        public var candidates: [PickCandidate]
        /// The person's own calendars that couldn't be read. A city's come and go.
        public var failedCalendars: [String]

        public init(candidates: [PickCandidate], failedCalendars: [String] = []) {
            self.candidates = candidates
            self.failedCalendars = failedCalendars
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    /// A big city's calendar has over 40 in a month.
    private static let mostPerCalendar = 60
    private static let mostBytes = 4_000_000

    // MARK: Reading the lists

    public static func listings(_ sources: PickSources, now: Date) async -> Listings {
        async let events = events(from: sources, now: now)
        async let stories = sources.hackerNews ? stories(now: now) : []
        let (found, failed) = await events
        return await Listings(candidates: found + stories, failedCalendars: failed.filter(sources.calendars.contains))
    }

    private static func data(from url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < mostBytes else { return nil }
        return data
    }

    static func events(from sources: PickSources, now: Date) async -> ([PickCandidate], failed: [String]) {
        let cityCalendars = sources.city?.calendars ?? []
        let calendars = cityCalendars + sources.calendars
        let answers = await withTaskGroup(of: (Int, [PickCandidate]?).self) { group in
            for (index, line) in calendars.enumerated() {
                group.addTask {
                    guard let url = CalendarFeed.url(for: line), let data = await data(from: url) else { return (index, nil) }
                    let text = String(decoding: data, as: UTF8.self)
                    guard text.contains("BEGIN:VCALENDAR") else { return (index, nil) }
                    let zone = index < cityCalendars.count ? sources.city?.timeZone : nil
                    var events = Array(CalendarFeed.events(in: text, from: now, timeZone: zone ?? .current).prefix(mostPerCalendar))
                    for position in events.indices { events[position].timeZoneID = zone?.identifier }
                    return (index, events)
                }
            }
            return await group.reduce(into: [Int: [PickCandidate]?]()) { $0[$1.0] = $1.1 }
        }
        var ids = Set<String>(), titles = Set<String>()
        var events: [PickCandidate] = [], failed: [String] = []
        for (index, line) in calendars.enumerated() {
            guard let found = answers[index] ?? nil else { failed.append(line); continue }
            // One event can be on two calendars, with the same page or only the same name.
            events += found.filter { ids.insert($0.id).inserted && titles.insert(PageIdentity.title($0.title)).inserted }
        }
        return (events.sorted { $0.startsAt ?? now < $1.startsAt ?? now }, failed)
    }

    static func stories(now: Date) async -> [PickCandidate] {
        var ids = Set<String>()
        var stories: [PickCandidate] = []
        for url in HackerNewsFeed.urls(now: now) {
            guard let data = await data(from: url) else { continue }
            stories += HackerNewsFeed.stories(in: data).filter { ids.insert($0.id).inserted }
        }
        return stories
    }

    /// The choices with the start of their articles, opened from this device like any
    /// page. Only for the few suggested: no site hears about the rest.
    static func withArticles(_ choices: [PickQuestion.Choice], page: @escaping @Sendable (URL) async -> String?) async -> [PickQuestion.Choice] {
        await withTaskGroup(of: (Int, String?).self) { group in
            for (index, choice) in choices.enumerated() {
                guard let url = choice.candidate.articleURL else { continue }
                group.addTask { (index, await page(url).flatMap(ArticleText.summary(ofHTML:))) }
            }
            var choices = choices
            for await (index, text) in group where text != nil { choices[index].candidate.detail = text }
            return choices
        }
    }

    /// The events with how many are going, without the full ones and those nearly nobody
    /// is going to (`EventAttendance`). Like the articles, only the few suggested are opened.
    static func withAttendance(_ choices: [PickQuestion.Choice], now: Date, page: @escaping @Sendable (URL) async -> String?) async -> [PickQuestion.Choice] {
        let found = await withTaskGroup(of: (Int, EventAttendance?).self) { group in
            for (index, choice) in choices.enumerated() where choice.candidate.kind == .event && EventPage.isReadable(choice.candidate.url) {
                let url = choice.candidate.url
                group.addTask { (index, await page(url).flatMap { EventPage.attendance(inHTML: $0, url: url) }) }
            }
            return await group.reduce(into: [Int: EventAttendance]()) { $0[$1.0] = $1.1 }
        }
        return choices.enumerated().compactMap { index, choice in
            guard let attendance = found[index] else { return choice }
            var choice = choice
            choice.candidate.going = attendance.going
            let skip = attendance.isReasonToSkip(startsAt: choice.candidate.startsAt, now: now, timeZone: choice.candidate.timeZone)
            return skip ? nil : choice
        }
    }

    /// A web page, asked for as any reader would. Nil for anything else.
    public static func page(at url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request), data.count < mostBytes,
              (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType?.contains("html") == true else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Asking

    /// Events and stories chosen side by side: five requests as a rule. A failure only
    /// when it left nothing to show. The city is where they'd go to an event a story
    /// invites them to; with none chosen, no story does.
    public static func choose(
        from candidates: [PickCandidate], taste: PickQuestion.Taste, city: CalendarFeed.City?, language: String, now: Date,
        log: @escaping @Sendable (String) -> Void = { _ in },
        page: @escaping @Sendable (URL) async -> String? = { await PickFinder.page(at: $0) },
        ask: @escaping @Sendable (String) async -> PickAnswer
    ) async -> Result<[PickQuestion.Choice], PickProblem> {
        // What they like is taken apart first, once for both kinds. Its answer now and then
        // can't be read, and asking again mends that.
        func takenApart() async -> Result<[PickQuestion.Like], PickProblem> {
            for _ in 0..<2 {
                let answer = await ask(PickQuestion.likesPrompt(taste.likes))
                guard case .answered(let text) = answer else { return .failure(problem(in: answer)) }
                if let likes = PickQuestion.likes(from: text) { return .success(likes) }
            }
            return .failure(.noAnswer)
        }
        guard !candidates.isEmpty else { return .success([]) }
        let likes: [PickQuestion.Like]
        switch await takenApart() {
        case .success(let found): likes = found
        case .failure(let problem): return .failure(problem)
        }

        func choose(_ kind: PickCandidate.Kind) async -> Result<[PickQuestion.Choice], PickProblem> {
            let candidates = candidates.filter { $0.kind == kind }
            guard !candidates.isEmpty else { return .success([]) }
            let question = PickQuestion(candidates: candidates)
            let first = await ask(question.prompt(kind: kind, taste: taste, city: city?.name, language: language, now: now))
            guard case .answered(let text) = first else { return .failure(problem(in: first)) }
            guard let choices = question.choices(from: text) else { return .failure(.noAnswer) }
            guard !choices.isEmpty else { return .success([]) }
            // The picks alone are asked about again: unchecked, near misses get through. A
            // story's title often doesn't say what it is, so its article is read first.
            let suggested = await withArticles(withAttendance(choices, now: now, page: page), page: page)
            if suggested.count < choices.count { log("picks: \(choices.count - suggested.count) events left out as full or nearly empty") }
            guard !suggested.isEmpty else { return .success([]) }
            let second = await ask(PickQuestion.checkPrompt(suggested, likes: likes, taste: taste, city: city?.name, language: language))
            guard case .answered(let answer) = second else { return .failure(problem(in: second)) }
            guard let passed = PickQuestion.passed(suggested, likes: likes, answer: answer) else { return .failure(.noAnswer) }
            log("picks: \(passed.count) of \(suggested.count) \(kind.rawValue) picks passed the check")
            return .success(Array(passed.prefix(PickQuestion.most)))
        }
        async let events = choose(.event)
        async let stories = choose(.story)
        let answers = await [events, stories]
        let choices = answers.compactMap { try? $0.get() }.flatMap { $0 }
        if choices.isEmpty {
            for case .failure(let problem) in answers { return .failure(problem) }
        }
        return .success(choices)
    }

    private static func problem(in answer: PickAnswer) -> PickProblem {
        if case .failed(let problem) = answer { return problem }
        return .noAnswer
    }
}
