import Foundation
import KaruiLinkKit

/// How to tell, later, that the person read the item on this Mac: where to look in
/// the app's own data.
enum ReadProbe: Equatable, Sendable {
    case spark(messagePrimaryKey: Int64)
    /// `thread` is the first message of the thread a reply is in; nil for a post
    /// outside a thread.
    case slack(teamID: String, channelID: String, timestamp: String, thread: String?)
    case messages(guid: String)
}

/// A link for the iPhone, with what's needed to notice the item being read here.
struct HarvestedLink: Sendable {
    let link: DeepLinkRecord
    let readProbe: ReadProbe?
    /// The Notification Center record it came from; its disappearance also means
    /// read. Nil for a link made from the iPhone's verdict.
    let notificationID: Int64?
    /// An email its app marks as bulk mail from a sender new to the person, which a
    /// model's word doesn't make Important (`BulkMailCap`). Nil when the app doesn't say.
    var isBulkFromNewSender: Bool? = nil
}

/// Turns one app's notification into the link that opens it on the iPhone, from
/// whatever that app leaves on the Mac. One per app; see Experiments/FINDINGS.md
/// for what each app offers.
protocol NotificationHarvester: Sendable {
    /// Lowercased bundle identifiers of the Mac app whose notifications this reads.
    var bundleIdentifiers: Set<String> { get }
    func harvest(_ record: NotificationRecord) async -> HarvestedLink?
    /// Whether the item was read on this Mac; nil for another app's probe, or when
    /// the app's data can't say.
    func isRead(_ probe: ReadProbe) async -> Bool?
    /// Whether a notification of this app's that just left Notification Center was
    /// seen: cleared by the person, or taken away by its app once read. Not when the
    /// app clears them all for reasons of its own.
    func goneMeansRead(now: @Sendable () -> Date) async -> Bool
}

extension NotificationHarvester {
    func goneMeansRead(now: @Sendable () -> Date) async -> Bool { true }
}

struct HarvesterRegistry: Sendable {
    let harvesters: [any NotificationHarvester]

    var bundleIdentifiers: Set<String> {
        harvesters.reduce(into: []) { $0.formUnion($1.bundleIdentifiers) }
    }

    func harvest(_ record: NotificationRecord) async -> HarvestedLink? {
        guard let harvester = harvesters.first(where: { $0.bundleIdentifiers.contains(record.bundleIdentifier) }) else {
            return nil
        }
        return await harvester.harvest(record)
    }

    func isRead(_ probe: ReadProbe) async -> Bool? {
        for harvester in harvesters {
            if let answer = await harvester.isRead(probe) { return answer }
        }
        return nil
    }

    /// Whether a link's notification, just gone from Notification Center, was seen.
    func goneMeansRead(_ harvested: HarvestedLink) async -> Bool {
        let identifiers = KnownApp(rawValue: harvested.link.app)?.macBundleIdentifiers ?? []
        guard let harvester = harvesters.first(where: { !$0.bundleIdentifiers.isDisjoint(with: identifiers) }) else { return true }
        return await harvester.goneMeansRead(now: { Date() })
    }
}

extension NotificationRecord {
    /// Dated by the notification, unless the app knows better when its item arrived.
    func deepLink(as app: KnownApp, url: URL, opensExactContent: Bool, deliveredAt itemDate: Date? = nil) -> DeepLinkRecord {
        DeepLinkRecord(
            fingerprint: NotificationFingerprint.make(app: app.rawValue, title: title, subtitle: subtitle, body: body),
            app: app.rawValue,
            url: url,
            opensExactContent: opensExactContent,
            deliveredAt: itemDate ?? deliveredAt ?? Date()
        )
    }
}
