import Foundation
import Observation

@MainActor
@Observable
final class AppSettings {
    private enum Key {
        static let showsMenuBarItem = "showsMenuBarItem"
        static let showsDockIcon = "showsDockIcon"
        static let showsUnreadBadge = "showsUnreadBadge"
        static let asksIPhoneToSort = "asksIPhoneToSort"
        static let sortsOnThisMac = "sortsOnThisMac"
        static let reportsUse = "reportsUse"
        static let secondOpinionShortcutName = "secondOpinionShortcutName"
        static let sharesOpenedPicks = "sharesOpenedPicks"
    }

    private let defaults: UserDefaults

    var showsMenuBarItem: Bool {
        didSet {
            defaults.set(showsMenuBarItem, forKey: Key.showsMenuBarItem)
            // With neither icon there'd be no way back into the app short of launching it again.
            if !showsMenuBarItem, !showsDockIcon { showsDockIcon = true }
        }
    }

    var showsDockIcon: Bool {
        didSet {
            defaults.set(showsDockIcon, forKey: Key.showsDockIcon)
            if !showsDockIcon, !showsMenuBarItem { showsMenuBarItem = true }
        }
    }

    /// The unread count on the Dock icon and beside the menu bar item.
    var showsUnreadBadge: Bool {
        didSet { defaults.set(showsUnreadBadge, forKey: Key.showsUnreadBadge) }
    }

    /// Notifications only this Mac received go to the iPhone, text and all, to sort or,
    /// when this Mac sorted them already, to file with its verdict; off
    /// until the person turns it on, since it's the one thing that sends text
    /// from this Mac.
    var asksIPhoneToSort: Bool {
        didSet { defaults.set(asksIPhoneToSort, forKey: Key.asksIPhoneToSort) }
    }

    /// Sorts each notification here as it arrives, with the iPhone's settings. Nothing
    /// leaves the Mac for it, so on unless turned off.
    var sortsOnThisMac: Bool {
        didSet { defaults.set(sortsOnThisMac, forKey: Key.sortsOnThisMac) }
    }

    /// Tells the iPhone when the person is using this Mac, so Karui there alerts
    /// quietly meanwhile. Only whether, and when last; on unless turned off.
    var reportsUse: Bool {
        didSet { defaults.set(reportsUse, forKey: Key.reportsUse) }
    }

    /// The Shortcut that asks Private Cloud Compute, when the iPhone's Second Opinion
    /// setting calls for it.
    var secondOpinionShortcutName: String {
        didSet { defaults.set(secondOpinionShortcutName, forKey: Key.secondOpinionShortcutName) }
    }

    /// Tells Daily Picks on the iPhone which listings were opened in Safari here
    /// (`OpenedListings`). Off until the person turns it on.
    var sharesOpenedPicks: Bool {
        didSet { defaults.set(sharesOpenedPicks, forKey: Key.sharesOpenedPicks) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsMenuBarItem = defaults.bool(forKey: Key.showsMenuBarItem)
        showsDockIcon = defaults.object(forKey: Key.showsDockIcon) as? Bool ?? true
        showsUnreadBadge = defaults.object(forKey: Key.showsUnreadBadge) as? Bool ?? true
        asksIPhoneToSort = defaults.bool(forKey: Key.asksIPhoneToSort)
        sortsOnThisMac = defaults.object(forKey: Key.sortsOnThisMac) as? Bool ?? true
        reportsUse = defaults.object(forKey: Key.reportsUse) as? Bool ?? true
        secondOpinionShortcutName = defaults.string(forKey: Key.secondOpinionShortcutName) ?? MacSecondOpinion.defaultShortcutName
        sharesOpenedPicks = defaults.bool(forKey: Key.sharesOpenedPicks)
    }
}
