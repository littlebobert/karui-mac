import Foundation

/// Why there's no new list.
public enum PickProblem: String, Codable, Error, Sendable {
    case needsPrivateCloud, needsLikes, nothingToRead, noAnswer, limited
}

/// The day's picks, and what is remembered between days.
public struct PickList: Codable, Equatable, Sendable {
    public struct Pick: Codable, Equatable, Identifiable, Sendable {
        public var id: String { candidate.id }
        public var candidate: PickCandidate
        public var reason: String
        public var mark: Mark?

        public init(candidate: PickCandidate, reason: String, mark: Mark? = nil) {
            self.candidate = candidate
            self.reason = reason
            self.mark = mark
        }
    }

    public enum Mark: String, Codable, Sendable { case more, less, known }

    public var picks: [Pick] = []
    public var chosenAt: Date?
    /// What was shown before, and when, so nothing comes twice.
    public var shown: [String: Date] = [:]
    /// Titles of marked picks, newest first.
    public var liked: [String] = []
    public var disliked: [String] = []
    /// Calendars that didn't answer or weren't calendars, as typed in Settings.
    public var failedCalendars: [String]?
    /// How many were left out as opened before; nil when nothing could say.
    public var openedBefore: Int?

    /// How long something shown stays out of later lists.
    static let memory: TimeInterval = 180 * 86_400

    public init(picks: [Pick] = [], chosenAt: Date? = nil) {
        self.picks = picks
        self.chosenAt = chosenAt
    }

    /// Whether today's list is still to be made, from this hour on.
    public static func isDue(now: Date, chosenAt: Date?, from hour: Int, calendar: Calendar = .current) -> Bool {
        guard calendar.component(.hour, from: now) >= hour else { return false }
        return chosenAt.map { !calendar.isDate($0, inSameDayAs: now) } ?? true
    }

    /// What hasn't been shown yet. The unmarked part of today's own list may come again
    /// when asked for anew.
    public func unshown(of candidates: [PickCandidate], now: Date, calendar: Calendar = .current) -> [PickCandidate] {
        let isToday = chosenAt.map { calendar.isDate($0, inSameDayAs: now) } ?? false
        let again = Set(isToday ? picks.filter { $0.mark == nil }.map(\.id) : [])
        return candidates.filter { shown[$0.id] == nil || again.contains($0.id) }
    }

    public mutating func replace(with choices: [PickQuestion.Choice], now: Date) {
        picks = choices.map { Pick(candidate: $0.candidate, reason: $0.reason) }
        chosenAt = now
        shown = shown.filter { now.timeIntervalSince($0.value) < Self.memory }
        for choice in choices { shown[choice.candidate.id] = now }
    }

    /// Marks a pick, or takes the mark back when it's the same one again.
    public mutating func mark(_ id: String, _ mark: Mark) {
        guard let index = picks.firstIndex(where: { $0.id == id }) else { return }
        let title = picks[index].candidate.title
        let new = picks[index].mark == mark ? nil : mark
        picks[index].mark = new
        liked.removeAll { $0 == title }
        disliked.removeAll { $0 == title }
        if new == .more { liked.insert(title, at: 0) }
        if new == .less { disliked.insert(title, at: 0) }
        liked = Array(liked.prefix(30))
        disliked = Array(disliked.prefix(30))
    }
}
