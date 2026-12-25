import Foundation

/// Daily Picks on the iPhone, helped by Karui for Mac. Two kinds of record of one type:
///
/// - The iPhone's, while Daily Picks is on there: which public listings it reads, so
///   the Mac reads the same ones. Not what the person likes.
/// - One from each Mac allowed to help: which of those listings were already opened in
///   Safari. Only their IDs; the rest of the history never leaves the Mac.
///
/// Both are end-to-end encrypted.
public enum DailyPicksRecordSchema {
    public static let recordType = "DailyPicks"
    public static let sourcesRecordName = "daily-picks-sources"
    /// JSON of `PickAddresses`. Encrypted.
    public static let sources = "sources"
    /// JSON array of listing IDs (`PickCandidate.id`). Encrypted.
    public static let opened = "opened"
    public static let updatedAt = "updatedAt"
    /// A Mac's list counts for this long: one that's gone stops being asked for.
    public static let openedLifetime: TimeInterval = 7 * 24 * 60 * 60

    public static func openedRecordName(companionID: String) -> String { "daily-picks-opened-\(companionID)" }
}
