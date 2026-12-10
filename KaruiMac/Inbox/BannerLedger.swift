import Foundation

/// Which of Karui's banners went for which notification, so one notification gets
/// one banner. Two ways post one: the stand-in for a verdict only the iPhone had
/// (`AppCoordinator.bannerIfAtMac`), and the repost of this Mac's own copy during a
/// Focus (`MacRepost`). When this Mac's copy arrives after the stand-in went, the
/// two merge into one item under another ID, and without this both would post.
struct BannerLedger {
    /// A banner within this long for the same text is for the same notification: as
    /// long as an iPhone's copy and this Mac's are told apart elsewhere
    /// (`DeepLinkSync.deliveryTolerance`).
    static let sameNotification: TimeInterval = DeepLinkSync.deliveryTolerance
    /// Kept this long, so a read long after still takes the banner from
    /// Notification Center.
    static let kept: TimeInterval = 24 * 60 * 60

    struct Entry: Equatable {
        /// Every ID it went under or was asked for under: the banner's own request is
        /// one of them.
        var ids: Set<String>
        var postedAt: Date
    }

    private(set) var entries: [String: Entry] = [:]

    /// Whether to post a banner for it: not when one went for the same notification
    /// already. Either way the ID is noted, so taking this item's banner away takes
    /// the one that went.
    mutating func claim(id: String, fingerprint: String, now: Date = Date()) -> Bool {
        entries = entries.filter { now.timeIntervalSince($0.value.postedAt) < Self.kept }
        if var entry = entries[fingerprint], now.timeIntervalSince(entry.postedAt) < Self.sameNotification {
            entry.ids.insert(id)
            entries[fingerprint] = entry
            return false
        }
        entries[fingerprint] = Entry(ids: [id], postedAt: now)
        return true
    }

    /// The banner requests to take away for these: the IDs given, and every ID of a
    /// banner that went for one of the items, which may be under the ID the item had
    /// before a merge. Only a banner posted near the item's delivery is its own: an
    /// older notification with the same text, read now, leaves a newer one's banner.
    mutating func takeAway(ids: [String], items: [(fingerprint: String, deliveredAt: Date)] = []) -> [String] {
        var removed = Set(ids)
        for item in items {
            guard let entry = entries[item.fingerprint],
                  abs(entry.postedAt.timeIntervalSince(item.deliveredAt)) < Self.sameNotification
            else { continue }
            removed.formUnion(entry.ids)
            entries[item.fingerprint] = nil
        }
        return removed.sorted()
    }
}
