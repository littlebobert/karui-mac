import Foundation
import KaruiLinkKit

/// Bulk mail from a sender new to the person is never Important on a model's word.
///
/// A model sees a notification's first lines, where a mass mailing written like a
/// personal note reads as a person writing. The mail app knows better: Spark on the
/// Mac marks an email that carries an unsubscribe header, and one whose sender the
/// person hasn't accepted yet. On Justin's 830 graded notifications (2026-12-02) the
/// two marks together removed 17 of the on-device long prompt's false alarms and 30 of
/// the yes/no sort's, and cost no Important. The unsubscribe header alone would have
/// cost the "someone messaged you" emails that LinkedIn and Reddit send, so it isn't
/// used alone.
///
/// Whoever calls this knows the email carries both marks; nothing here reads Spark.
public enum BulkMailCap {
    /// What Karui for Mac writes in the verdict's `macCap` field to have the iPhone
    /// lower its own answer.
    public static let marker = VerdictRecordSchema.macCapBulkMail

    /// Whether a result for such an email is lowered: a model called it Important, and
    /// nothing the person set up says it should alert. Rules, VIPs and the person's own
    /// correction stand.
    public static func applies(
        to result: TriageResult,
        for notification: NotificationInput,
        policy: TriagePolicy,
        isKnownCorrespondent: Bool
    ) -> Bool {
        guard result.category == .notifyNow, isModel(result.engine),
              // An expected item alerts however it arrives.
              result.expectedItemID == nil,
              !isKnownCorrespondent else {
            return false
        }
        return !QuietApps.isExempt(result, notification: notification, policy: policy)
    }

    /// The result lowered to Neutral where `applies`, and as it was otherwise.
    public static func applying(
        to result: TriageResult,
        for notification: NotificationInput,
        policy: TriagePolicy,
        isKnownCorrespondent: Bool,
        locale: Locale = .current
    ) -> TriageResult {
        guard applies(to: result, for: notification, policy: policy, isKnownCorrespondent: isKnownCorrespondent) else {
            return result
        }
        var capped = TriageResult(
            category: .summary,
            confidence: 0.7,
            reason: reason(locale: locale),
            engine: result.engine,
            engineDetail: result.engineDetail,
            interest: result.interest
        )
        capped.isModelFallback = result.isModelFallback
        capped.rateLimitResetDate = result.rateLimitResetDate
        capped.tags = result.tags
        capped.modelDuration = result.modelDuration
        return capped
    }

    public static func reason(locale: Locale = .current) -> String {
        KaruiLocalization.string("Bulk mail from a new sender.", locale: locale)
    }

    private static func isModel(_ engine: ClassificationEngine) -> Bool {
        switch engine {
        case .onDeviceModel, .privateCloudCompute, .karuiCloud: true
        case .deterministicRules, .person, .unknown: false
        }
    }
}
