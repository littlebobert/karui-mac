import Foundation
import KaruiSorting

/// Gives the inbox's notifications their translations (`MacTranslator`): each new one
/// as it arrives, before this Mac sorts it, and the last two days' when translation
/// is turned on or a language becomes available. Each item is tried once a launch.
@MainActor
final class MacTranslations {
    /// How long sorting a new notification waits for its translation; one that takes
    /// longer still lands in the inbox when it's done.
    static let arrivalDeadline: Duration = .seconds(5)
    static let recentWindow: TimeInterval = 2 * 24 * 60 * 60
    static let batchLimit = 30

    /// One notification, whatever its ID. Notification Center gives a cleared
    /// notification's ID to a later one, which then counted as tried already and was
    /// never translated.
    struct Key: Hashable, Sendable {
        let fingerprint: String
        let deliveredAt: Date

        init(_ item: Inbox.Item) {
            fingerprint = item.fingerprint
            deliveredAt = item.deliveredAt
        }
    }

    typealias Translate = @Sendable (TranslatableFields, TriagePolicy) async -> NotificationTranslation?

    private let policy: @MainActor () -> TriagePolicy?
    private let translator: Translate
    private var attempted = Set<Key>()
    private var isTranslatingRecent = false

    convenience init(settings: SortingSettingsStore) {
        self.init(policy: { settings.policy }) { fields, policy in
            guard #available(macOS 26.4, *) else { return nil }
            return await MacTranslator.translate(fields, policy: policy)
        }
    }

    init(policy: @escaping @MainActor () -> TriagePolicy?, translator: @escaping Translate) {
        self.policy = policy
        self.translator = translator
    }

    /// Translates a new notification, then calls `then` once it's done or after
    /// `arrivalDeadline`, whichever comes first; at once when there's nothing to do.
    func translate(_ id: String, in inbox: Inbox, then: @escaping @MainActor () -> Void = {}) {
        guard let (key, work) = start(id, in: inbox) else { return then() }
        Task { [weak inbox] in
            let early = await MacTranslator.value(of: work, within: Self.arrivalDeadline)
            if let early { inbox?.setTranslation(early, for: key) }
            then()
            if early == nil, let late = await work.value { inbox?.setTranslation(late, for: key) }
        }
    }

    /// The recent notifications not tried yet, one at a time.
    func translateRecent(in inbox: Inbox) {
        guard !isTranslatingRecent, policy()?.translateNotifications == true else { return }
        let since = Date().addingTimeInterval(-Self.recentWindow)
        let ids = inbox.items
            .filter { $0.deliveredAt >= since && $0.translation == nil && !attempted.contains(Key($0)) }
            .prefix(Self.batchLimit)
            .map(\.id)
        guard !ids.isEmpty else { return }
        isTranslatingRecent = true
        Task { [weak self, weak inbox] in
            defer { self?.isTranslatingRecent = false }
            for id in ids {
                guard let self, let inbox, let (key, work) = start(id, in: inbox) else { continue }
                if let translation = await work.value { inbox.setTranslation(translation, for: key) }
            }
        }
    }

    private func start(_ id: String, in inbox: Inbox) -> (Key, Task<NotificationTranslation?, Never>)? {
        guard let policy = policy(), policy.translateNotifications,
              let item = inbox.item(id: id), item.translation == nil,
              attempted.insert(Key(item)).inserted else { return nil }
        let fields = TranslatableFields(
            title: item.title ?? "",
            subtitle: item.subtitle,
            body: item.body ?? "",
            // On the Mac the title is usually who it's from.
            sender: item.knownSenderName ?? item.title
        )
        return (Key(item), Task { [translator] in await translator(fields, policy) })
    }
}
