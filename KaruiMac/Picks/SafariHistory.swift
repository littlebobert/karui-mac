import Foundation
import KaruiPicks

/// Safari's history on this Mac, behind Full Disk Access like Notification Center's
/// database, and with iCloud the iPhone's too. Read only to leave out of Daily Picks
/// what the person has already opened: each page is compared here and forgotten. All
/// that's sent on is which of the public listings were opened (`OpenedListings`).
enum SafariHistory {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Safari")
    /// How far back a page counts as already seen.
    static let lookBack: TimeInterval = 180 * 86_400

    /// The candidates already opened, or nil when no history could be read.
    static func seen(among candidates: [PickCandidate], in folder: URL = folder, now: Date = .now) -> Set<String>? {
        var pages = SeenPages(candidates: candidates)
        var didRead = false
        for file in databases(in: folder) {
            do {
                let database = try SQLiteDatabase.opening(file)
                let since = SQLiteDatabase.Value.real(now.timeIntervalSinceReferenceDate - lookBack)
                for row in try database.rows("""
                    select distinct history_items.url from history_items
                    join history_visits on history_visits.history_item = history_items.id
                    where history_visits.visit_time > ?1
                    """, [since]) {
                    if let address = row[0].text { pages.visit(address: address) }
                }
                for row in try database.rows("select distinct title from history_visits where visit_time > ?1 and title is not null", [since]) {
                    if let title = row[0].text { pages.visit(title: title) }
                }
                didRead = true
            } catch {
                SafeDiagnosticLog.shared.record("picks: a Safari history couldn’t be read")
            }
        }
        return didRead ? pages.seen : nil
    }

    /// The main history, and one for each Safari profile.
    private static func databases(in folder: URL) -> [URL] {
        let profiles = (try? FileManager.default.contentsOfDirectory(at: folder.appending(path: "Profiles"), includingPropertiesForKeys: nil)) ?? []
        return ([folder] + profiles).map { $0.appending(path: "History.db") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}
