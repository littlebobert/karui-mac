import CloudKit
import Foundation
import KaruiLinkKit

/// Pushes for what the iPhone changes, so the Mac hears at once instead of on its
/// next poll: a verdict sorted or changed (read, recategorized, deleted), and the
/// iPhone's sorting settings. A running Mac app gets CloudKit's silent pushes right
/// away; the polls stay, slower, for any that go missing.
/// Checked against iCloud at each launch, and any that's missing is saved again. They
/// were once saved a single time and trusted from then on, with a failure in iCloud's
/// per-subscription results unread. A new kind of subscription has to be made in
/// CloudKit's Development environment and deployed before Production takes it.
@MainActor
final class MacSubscriptions {
    nonisolated static let verdictsID = "mac-verdicts"
    nonisolated static let settingsID = "mac-sorting-settings"
    /// Those deleted and saved anew here, whatever iCloud said about them. Bump the
    /// version to renew them all once more, as when what one asks for changes.
    static let renewedKey = "subscriptions.renewed.v1"
    /// Before asking again when iCloud couldn't be reached, as at login, and how often.
    private static let retryDelay: Duration = .seconds(10 * 60)
    private static let attempts = 6

    private let database: CKDatabase?
    private let defaults: UserDefaults
    private var task: Task<Void, Never>?

    /// iCloud's side, apart so tests can stand in for it. Both changes return what
    /// failed, by subscription.
    struct Store {
        var existing: () async throws -> Set<String>
        var delete: ([String]) async throws -> [String: any Error]
        var save: ([CKSubscription]) async throws -> [String: any Error]
    }

    init(
        container: CKContainer? = CloudKitEntitlement.hasKaruiContainer
            ? CKContainer(identifier: DeepLinkSync.containerIdentifier) : nil,
        defaults: UserDefaults = .standard
    ) {
        database = container?.privateCloudDatabase
        self.defaults = defaults
    }

    func start() {
        guard task == nil, let database else { return }
        let store = Self.cloud(database)
        task = Task {
            for _ in 0..<Self.attempts {
                if await Self.ensure(Self.subscriptions(), in: store, defaults: defaults) { return }
                try? await Task.sleep(for: Self.retryDelay)
                if Task.isCancelled { return }
            }
        }
    }

    static func subscriptions() -> [CKSubscription] {
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        // Only answered verdicts have a sort time; the Mac's own requests don't wake it.
        let verdicts = CKQuerySubscription(
            recordType: VerdictRecordSchema.recordType,
            predicate: NSPredicate(format: "%K > %@", VerdictRecordSchema.triagedAt, Date.distantPast as NSDate),
            subscriptionID: verdictsID,
            options: [.firesOnRecordCreation, .firesOnRecordUpdate, .firesOnRecordDeletion]
        )
        verdicts.notificationInfo = info
        let settings = CKQuerySubscription(
            recordType: SortingSettingsRecordSchema.recordType,
            predicate: NSPredicate(value: true),
            subscriptionID: settingsID,
            options: [.firesOnRecordCreation, .firesOnRecordUpdate, .firesOnRecordDeletion]
        )
        settings.notificationInfo = info
        return [verdicts, settings]
    }

    /// Whether every one is on iCloud now. The polls carry on meanwhile.
    static func ensure(
        _ wanted: [CKSubscription],
        in store: Store,
        defaults: UserDefaults,
        log: (String) -> Void = { SafeDiagnosticLog.shared.record($0) }
    ) async -> Bool {
        do {
            let ids = Set(wanted.map(\.subscriptionID))
            let existing = try await store.existing()
            let missing = ids.subtracting(existing)
            var renewed = Set(defaults.stringArray(forKey: renewedKey) ?? [])
            let renewing = ids.subtracting(renewed)
            let saving = renewing.union(missing)
            let found = "pushes: iCloud had \(ids.count - missing.count) of \(ids.count)"
            guard !saving.isEmpty else {
                log(found)
                return true
            }
            let deleting = renewing.intersection(existing).sorted()
            // One that can't be deleted is saved over, and renewed again next time.
            let undeleted = deleting.isEmpty ? [:] : try await store.delete(deleting)
            // Any deleted and not saved is missing next time, and saved then.
            let unsaved = try await store.save(wanted.filter { saving.contains($0.subscriptionID) })
            renewed.formUnion(saving.subtracting(unsaved.keys).subtracting(undeleted.keys))
            defaults.set(renewed.sorted(), forKey: renewedKey)
            log("\(found); saved \(saving.count - unsaved.count) of \(saving.count)")
            for (id, error) in unsaved.sorted(by: { $0.key < $1.key }) {
                log("pushes: \(id) not saved: \(error.localizedDescription)")
            }
            return unsaved.isEmpty
        } catch {
            log("pushes: couldn't check with iCloud: \(error.localizedDescription)")
            return false
        }
    }

    private static func cloud(_ database: CKDatabase) -> Store {
        Store(
            existing: { Set(try await database.allSubscriptions().map(\.subscriptionID)) },
            delete: { ids in
                failures(try await database.modifySubscriptions(saving: [], deleting: ids).deleteResults)
                    // Gone already is as good as deleted.
                    .filter { ($0.value as? CKError)?.code != .unknownItem }
            },
            save: { failures(try await database.modifySubscriptions(saving: $0, deleting: []).saveResults) }
        )
    }

    /// A subscription that couldn't be changed is in the results; the call itself
    /// doesn't throw.
    static func failures<Success>(_ results: [String: Result<Success, any Error>]) -> [String: any Error] {
        results.compactMapValues { result in
            if case .failure(let error) = result { error } else { nil }
        }
    }

    /// The iPhone's alert pushes, which another Mac's records send: CloudKit sends every
    /// subscription's pushes to every device with this iCloud data, this Mac included,
    /// and here they'd show a banner with nothing to say (`HeldRelease` on the iPhone).
    private nonisolated static let iPhoneAlertIDs: Set<String> = ["held-release", "held-cancel"]

    nonisolated static func isIPhoneAlert(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let id = CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID else { return false }
        return iPhoneAlertIDs.contains(id)
    }

    enum Change: Sendable {
        case verdict(CKRecord.ID)
        case settings
    }

    /// What a remote notification says changed, when it's one of these.
    nonisolated static func change(in userInfo: [AnyHashable: Any]) -> Change? {
        guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKQueryNotification else {
            return nil
        }
        switch notification.subscriptionID {
        case verdictsID: return notification.recordID.map(Change.verdict)
        case settingsID: return .settings
        default: return nil
        }
    }
}
