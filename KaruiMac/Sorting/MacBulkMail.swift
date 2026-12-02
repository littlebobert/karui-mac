import Foundation
import KaruiLinkKit
import KaruiSorting

/// `BulkMailCap` as this Mac applies it: to its own answer, and to the iPhone's, for
/// an email Spark here marks as bulk mail from a sender new to the person.
enum MacBulkMail {
    /// How far back an email's verdict is still held down or sent to the iPhone: the
    /// iPhone applies what a Mac asks for a day (`MacReadSync`).
    static let reach: TimeInterval = 24 * 60 * 60

    static func capped(_ result: TriageResult, for notification: NotificationInput, policy: TriagePolicy) -> TriageResult {
        BulkMailCap.applying(
            to: result, for: notification, policy: policy,
            isKnownCorrespondent: isKnownCorrespondent(notification, policy: policy)
        )
    }

    /// This Mac's own verdict lowered, when the mark arrived after the sort; nil when
    /// it stands as it is.
    static func lowered(_ verdict: MacVerdict, of item: Inbox.Item, policy: TriagePolicy) -> MacVerdict? {
        guard let category = TriageCategory(rawValue: verdict.category) else { return nil }
        var result = TriageResult(
            category: category, confidence: verdict.confidence, reason: verdict.reason,
            engine: ClassificationEngine(rawValue: verdict.engine) ?? .unknown, interest: verdict.interest
        )
        result.isModelFallback = verdict.isModelFallback
        let capped = capped(result, for: notification(of: item), policy: policy)
        return capped.category == result.category ? nil : MacVerdict(capped)
    }

    /// Whether the iPhone's verdict on the item is one to hold down: a model's
    /// Important, as far as this Mac can tell. The iPhone checks again with what only
    /// it knows (something Expected, a VIP it resolved) before it lowers anything.
    static func holdsDown(_ verdict: VerdictRecord, of item: Inbox.Item, policy: TriagePolicy) -> Bool {
        guard let category = TriageCategory(rawValue: verdict.category) else { return false }
        let result = TriageResult(
            category: category, confidence: 0, reason: verdict.reason,
            engine: verdict.engine.flatMap(ClassificationEngine.init(rawValue:)) ?? .unknown
        )
        let notification = notification(of: item)
        return BulkMailCap.applies(
            to: result, for: notification, policy: policy,
            isKnownCorrespondent: isKnownCorrespondent(notification, policy: policy)
        )
    }

    private static func notification(of item: Inbox.Item) -> NotificationInput {
        NotificationInput.fromMac(
            app: item.app, title: item.title, subtitle: item.subtitle, body: item.body, receivedAt: item.deliveredAt
        )
    }

    private static func isKnownCorrespondent(_ notification: NotificationInput, policy: TriagePolicy) -> Bool {
        KnownCorrespondents.name(for: notification, policy: policy, match: SortingEnvironment.mac.correspondentMatch) != nil
    }
}
