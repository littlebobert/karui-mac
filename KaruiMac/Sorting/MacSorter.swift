import Foundation
import KaruiLinkKit
import KaruiSorting

/// This Mac's own verdict on a notification, sorted with the iPhone's settings. Shown
/// in the inbox until the iPhone's verdict arrives; sent with a sort request, so the
/// iPhone files it instead of sorting again in the background.
struct MacVerdict: Codable, Equatable, Sendable {
    var category: String
    var reason: String
    var confidence: Double
    var interest: Int?
    /// `ClassificationEngine`'s raw value.
    var engine: String
    /// The rules stood in for the model; such a verdict stays here, and the iPhone sorts it.
    var isModelFallback: Bool

    init(_ result: TriageResult) {
        category = result.category.rawValue
        reason = result.reason
        confidence = result.confidence
        interest = result.interest
        engine = result.engine.rawValue
        isModelFallback = result.isModelFallback
    }
}

/// A hidden setting for what this Mac's on-device model is asked, to match the
/// iPhone's developer choice while a short sort is being tried there:
/// `defaults write com.justin.henry.karui.mac OnDeviceSort yesNo` (or `twoQuestion`),
/// and `defaults delete com.justin.henry.karui.mac OnDeviceSort` for the long prompt
/// again. The iPhone's choice isn't among the settings it sends, so each Mac is told.
@available(macOS 26.0, *)
enum MacOnDeviceSort {
    static let key = "OnDeviceSort"

    static func current(in defaults: UserDefaults = .standard) -> FoundationModelClassifier.Sort {
        defaults.string(forKey: key).flatMap(FoundationModelClassifier.Sort.init(rawValue:)) ?? .long
    }
}

/// Sorts each notification as it arrives, with the iPhone's settings and Apple's
/// on-device model on this Mac, so the inbox has a category at once and the iPhone
/// needn't sort what only the Mac received. Then, while Karui Cloud Sorting is on on
/// the iPhone, asks Karui Cloud about what a model sorted; and when that didn't answer
/// and the iPhone's Second Opinion setting calls for it, asks Private Cloud Compute
/// through the person's Shortcut.
/// One at a time: the model answers one request at a time anyway.
@MainActor
final class MacSorter {
    private let settings: SortingSettingsStore
    private var queue: Task<Void, Never>?
    /// Checked now and then, not before each notification.
    private var shortcutCheck: (name: String, isInstalled: Bool, at: Date)?
    private var backoff: SecondOpinionBackoff {
        didSet { if backoff != oldValue { backoff.save(to: defaults) } }
    }
    private let defaults: UserDefaults
    /// Whether the mail app marks an email as bulk mail from a sender new to the
    /// person, for one the harvest hasn't found yet: nil when the app doesn't say.
    var looksUpBulkMail: @MainActor (Inbox.Item) -> Bool? = { item in
        guard let subject = item.subtitle, !subject.isEmpty else { return nil }
        return SparkHarvester().email(subject: subject, near: item.deliveredAt, logsMiss: false)?.isBulkFromNewSender
    }

    init(settings: SortingSettingsStore, defaults: UserDefaults = .standard) {
        self.settings = settings
        self.defaults = defaults
        backoff = SecondOpinionBackoff.load(from: defaults)
    }

    /// Whether this Mac can sort: macOS 26 or later, and the iPhone's settings here.
    var canSort: Bool {
        guard #available(macOS 26.0, *) else { return false }
        return settings.policy != nil
    }

    /// `sorted` follows the verdict, for a banner during a Focus (`MacRepost`).
    func sort(itemID: String, in inbox: Inbox, shortcutName: String, sorted: @escaping @MainActor (String) -> Void = { _ in }) {
        guard #available(macOS 26.0, *), let policy = settings.policy,
              let item = inbox.item(id: itemID), item.macVerdict == nil else { return }
        var notification = NotificationInput.fromMac(
            app: item.app, title: item.title, subtitle: item.subtitle, body: item.body, receivedAt: item.deliveredAt
        )
        // The on-device model reads it as the iPhone's does: the original, then this.
        notification.translation = item.translation
        let previous = queue
        queue = Task { [weak self] in
            await previous?.value
            // Read each time, so the hidden setting takes effect without a relaunch.
            var classifier = FoundationModelClassifier(environment: .mac)
            classifier.sort = MacOnDeviceSort.current()
            // Only a cloud judges what the person is expecting, as on the iPhone.
            classifier.checksExpectedItems = false
            var result = await classifier.classify(notification, policy: policy)
            // As on the iPhone: answered by Karui Cloud, Private Cloud Compute isn't asked.
            if let invite = self?.settings.karuiCloudInvite {
                if let cloud = await MacKaruiCloud.sort(
                    notification, classifierResult: result, policy: policy, invite: invite, environment: .mac
                ) {
                    result = cloud
                }
                if let expected = await MacKaruiCloud.expecting(
                    notification, current: result, policy: policy, invite: invite, environment: .mac
                ) {
                    result = expected
                }
            }
            if self?.backoff.takeEndedPause(at: Date()) == true {
                SafeDiagnosticLog.shared.record("second opinion: pause over, asking again; PCC quota: \(PrivateCloudComputeQuota.describe())")
            }
            // Asked about what the person is expecting too, in any mode, as the iPhone
            // does; asked only for that, the answer counts only when it's a match.
            let asksForCategory = MacSecondOpinion.shouldAsk(about: result, policy: policy)
            let asksForExpecting = policy.secondOpinionEnabled
                && MacKaruiCloud.couldBeExpected(notification, result: result, policy: policy)
            if result.engine != .karuiCloud, asksForCategory || asksForExpecting,
               self?.backoff.isPaused(at: Date()) == false,
               await self?.isShortcutInstalled(shortcutName) == true {
                if let cloud = await MacSecondOpinion.ask(about: notification, policy: policy, shortcutName: shortcutName, environment: .mac) {
                    if asksForCategory || cloud.expectedItemID != nil { result = cloud }
                    if self?.backoff.recordAnswer() == true {
                        SafeDiagnosticLog.shared.record("second opinion: answering again, asking each time; PCC quota: \(PrivateCloudComputeQuota.describe())")
                    }
                } else if let pause = self?.backoff.recordFailure(at: Date()) {
                    SafeDiagnosticLog.shared.record("second opinion: paused for \(Int(pause / 60)) min after failing; the on-device model's answers stand; PCC quota: \(PrivateCloudComputeQuota.describe())")
                }
            }
            // Last, so it holds whichever model answered: no model can tell bulk mail
            // from a person writing by a notification's first lines.
            var cappedNote = ""
            if let self, result.category == .notifyNow, item.app == KnownApp.spark.rawValue,
               inbox.item(id: itemID)?.isBulkFromNewSender == true || self.looksUpBulkMail(item) == true {
                inbox.markBulkFromNewSender(fingerprint: item.fingerprint, notificationID: itemID)
                let capped = MacBulkMail.capped(result, for: notification, policy: policy)
                if capped.category != result.category {
                    result = capped
                    cappedNote = ", lowered: bulk mail from a new sender"
                }
            }
            inbox.setMacVerdict(MacVerdict(result), id: itemID)
            sorted(itemID)
            SafeDiagnosticLog.shared.record("sorted here: \(item.app) \(result.category.rawValue) by \(result.engine.rawValue)\(result.isModelFallback ? " (rules stood in)" : "")\(classifier.sort == .long ? "" : ", on-device sort \(classifier.sort.rawValue)")\(cappedNote)")
        }
    }

    private func isShortcutInstalled(_ name: String) async -> Bool {
        if let check = shortcutCheck, check.name == name, Date().timeIntervalSince(check.at) < 10 * 60 {
            return check.isInstalled
        }
        let isInstalled = await MacSecondOpinion.isInstalled(name: name)
        shortcutCheck = (name, isInstalled, Date())
        return isInstalled
    }
}
