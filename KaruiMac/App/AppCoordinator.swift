import AppKit
import KaruiLinkKit

@MainActor
final class AppCoordinator {
    let settings = AppSettings()
    let fullDiskAccess = FullDiskAccess()
    let loginItem = LoginItem()
    let inbox = DemoMode.isActive ? Inbox(defaults: UserDefaults(suiteName: "demo") ?? .standard, store: nil) : Inbox(store: InboxStore())
    let autoUpdates = AutoUpdateService()
    let sync = DeepLinkSync()
    let syncStatus = SyncStatus()
    private let presence = CompanionPresence()
    private let correspondents = CorrespondentSync(
        sources: [SparkCorrespondents(), MessagesCorrespondents()],
        companionIdentifier: CompanionPresence.identifier()
    )

    private let harvesters = HarvesterRegistry(harvesters: [
        SparkHarvester(),
        SlackHarvester(),
        DiscordHarvester(),
        MessagesHarvester()
    ])
    private let readWatcher = ReadWatcher()
    /// For links made from the iPhone's verdicts.
    private let sparkFromVerdicts = SparkHarvester()
    /// The verdicts looked up in Spark since launch, by fingerprint: how many times,
    /// and when last. A miss is looked up again later (see `linkFromVerdicts`).
    private var verdictLinkAttempts: [String: VerdictLinkAttempt] = [:]
    /// The iPhone's Discord notifications given their channel's link since launch.
    private var discordChannelsTried: Set<String> = []
    /// An app may announce an item before it has saved it, so a miss is tried again.
    private static let harvestRetryDelays: [Duration] = [.seconds(10), .seconds(60)]
    private lazy var verdicts = VerdictStore(
        awaiting: { [weak self] in await MainActor.run { self?.inbox.fingerprintsAwaitingVerdict() ?? [] } },
        found: { [weak self] verdicts in
            Task { @MainActor in
                guard let self else { return }
                let added = self.inbox.apply(verdicts)
                // Only the iPhone got these; it doesn't send its translations.
                for id in added { self.translations.translate(id, in: self.inbox) }
                self.linkFromVerdicts(verdicts)
                self.linkDiscordChannels(verdicts)
                self.holdDownBulkMail()
                self.noteVerdictsArrived(verdicts)
                self.bannerIfAtMac(added)
                self.repostIfFocused()
                self.banners.remove(items: self.inbox.items.filter { !$0.isUnread })
            }
        }
    )
    /// When Sync Now last asked the iPhone, so verdicts arriving soon after count as its answer.
    private var syncRequestedAt: Date?
    private let sortRequests = SortRequests()
    /// The iPhone's open deadline reminders, and the person's replies to them.
    private let reminderWatches = ReminderWatches()
    let sortingSettings = SortingSettingsStore()
    private let subscriptions = MacSubscriptions()
    private let presenceReporter = MacPresenceReporter()
    private let heldRelease = HeldReleaseSender()
    private let banners = MacBanners()
    let setupNudge = SetupNudge()
    private lazy var sorter = MacSorter(settings: sortingSettings)
    private lazy var translations = MacTranslations(settings: sortingSettings)
    /// When the newest verdict from the iPhone was sorted. Recent ones show it sends
    /// its History, which is how its answers to sort requests come back.
    private var newestVerdictAt: Date?
    private var sortRequestTask: Task<Void, Never>?
    /// How often the inbox is checked for notifications to ask the iPhone about.
    private static let sortRequestInterval: Duration = .seconds(60)
    private var watcher: NotificationDatabaseWatcher?
    private var watchTask: Task<Void, Never>?
    private var readPollTask: Task<Void, Never>?
    /// How often the apps' own data is checked for the items having been read.
    private static let readPollInterval: Duration = .seconds(10)
    private var hasStarted = false
    private lazy var inboxWindow = InboxWindowController(coordinator: self)
    private let aboutWindow = AboutWindowController()
    private(set) lazy var openedListings = OpenedListings(settings: settings)

    func showAbout() {
        aboutWindow.show()
    }

    var visibleInboxItems: [Inbox.Item] { inbox.visibleItems }

    /// The Dock icon's badge follows the unread count while the setting is on.
    /// Observation re-arms after each change, so this runs for the app's life.
    private func keepDockBadgeCurrent() {
        withObservationTracking {
            let count = settings.showsUnreadBadge ? inbox.unreadCount : 0
            NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
        } onChange: {
            Task { @MainActor [weak self] in self?.keepDockBadgeCurrent() }
        }
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        keepDockBadgeCurrent()
        if DemoMode.isActive {
            DemoMode.configure(inbox)
            showInbox()
            if let window = inboxWindow.window {
                window.setContentSize(DemoMode.windowSize)
                window.center()
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                if let file = DemoMode.windowFile {
                    try? "\(window.windowNumber)".write(toFile: file, atomically: true, encoding: .utf8)
                }
            }
            return
        }
        SafeDiagnosticLog.shared.record("app: start")
        // A banner goes where a double-click in the inbox does: its link, or a Messages
        // conversation found by the sender. With nowhere more exact, it's shown here.
        banners.open = { [weak self] id, fingerprint in
            guard let self else { return }
            bannerClickedAt = Date()
            let item = inbox.item(id: id) ?? fingerprint.flatMap { value in inbox.items.first { $0.fingerprint == value } }
            guard let item else {
                showInbox()
                return
            }
            // Opening it reads it, as a double-click does: with the preview, selecting
            // it reads it too, but open in full or in its app nothing else would.
            markRead([item.id])
            // macOS brings Karui forward for the click on its own time: a link opened
            // before that is covered by Karui again, so it waits until Karui is in front.
            Task { @MainActor [weak self] in
                let waited = await Self.untilActive()
                SafeDiagnosticLog.shared.record("banners: opening a click, Karui \(waited ? "came forward" : "still in back")")
                self?.open(item) { [weak self] item in
                    self?.showInbox()
                    self?.inbox.reveal(item.id)
                }
            }
        }
        openedListings.settingChanged(atLaunch: true)
        banners.start()
        // Read in its own app, or its notification cleared here: Karui's banner for it
        // goes too. The iPhone's alert, held or sent, goes by the silent push that the
        // read mark on its iCloud record sends.
        inbox.onRead = { [weak self] ids in
            guard let self else { return }
            let items = inbox.items.filter { ids.contains($0.id) }
            banners.remove(ids: Array(ids), items: items)
            reposted.subtract(ids)
        }
        refreshSetupNudge()
        // A Focus turning on catches up on the last few minutes' Important ones.
        focusWatcher.changed = { [weak self] _ in self?.repostIfFocused() }
        focusWatcher.start()
        fullDiskAccess.refresh()
        startWatchingIfPossible()
        autoUpdates.start()
        showInbox()
        let sync = sync
        let syncStatus = syncStatus
        let presence = presence
        let correspondents = correspondents
        Task {
            syncStatus.status = await sync.refreshStatus()
            await sync.deleteExpired()
            if syncStatus.status.isAvailable {
                await MainActor.run {
                    self.sortingSettings.start()
                    self.translateRecent()
                    NSApp.registerForRemoteNotifications()
                    let settings = self.settings
                    self.presenceReporter.isEnabled = { settings.reportsUse }
                    // Leaving: what the iPhone held meanwhile and is still unread goes to it now.
                    self.presenceReporter.left = { [weak self] in
                        guard let self else { return }
                        let heldRelease = self.heldRelease
                        Task { @MainActor in
                            // Read just now in an open conversation, the poll may not have seen it yet.
                            await self.readIPhoneOnlyMessages()
                            await heldRelease.send(readHere: self.inbox.fingerprintsReadHere())
                        }
                    }
                    self.presenceReporter.start()
                    // Banners need it, and once asked, the Dock badge needs it too.
                    if settings.reportsUse || settings.showsUnreadBadge { self.banners.requestPermission() }
                }
                self.subscriptions.start()
                await presence.start()
                // Messages' part needs its folder; Spark's works without it.
                await correspondents.start()
            }
        }
    }

    func refreshSyncStatus() {
        guard !DemoMode.isActive else { return }
        let sync = sync
        let syncStatus = syncStatus
        Task { syncStatus.status = await sync.refreshStatus() }
    }

    /// Asks for a folder macOS protects, then starts what was waiting for it.
    func allow(_ folder: ProtectedFolder) {
        guard fullDiskAccess.ask(for: folder) else { return }
        switch folder {
        case .notificationCenter:
            startWatchingIfPossible()
        case .messages:
            // Who the person writes to in Messages goes out daily; not a day late.
            let correspondents = correspondents
            if syncStatus.status.isAvailable { Task { await correspondents.send() } }
        case .focus:
            focusWatcher.start()
        case .safari:
            openedListings.settingChanged()
        }
    }

    /// From the inbox's card: the folder first, so canceling leaves the switch off and
    /// the card where it is.
    func turnOnSharingOpenedPicks() {
        Task {
            if ProtectedFolder.canBeChosen, !fullDiskAccess.ask(for: .safari) { return }
            settings.sharesOpenedPicks = true
            openedListings.settingChanged()
        }
    }

    /// Leaving out what was opened in Safari needs its history: asked for as the
    /// switch goes on, which goes back off if the person cancels.
    func sharesOpenedPicksChanged() {
        guard settings.sharesOpenedPicks, ProtectedFolder.canBeChosen else {
            openedListings.settingChanged()
            return
        }
        // Not from inside the switch's own update: the panel runs until it's closed.
        Task {
            if fullDiskAccess.ask(for: .safari) {
                openedListings.settingChanged()
            } else {
                // Its own change comes back here, off.
                settings.sharesOpenedPicks = false
            }
        }
    }

    /// Full Disk Access is granted in System Settings, so it's rechecked each time
    /// the person comes back to the app.
    func applicationDidBecomeActive() {
        guard !DemoMode.isActive else { return }
        refreshSetupNudge()
        // A Focus turning on catches up on the last few minutes' Important ones.
        focusWatcher.changed = { [weak self] _ in self?.repostIfFocused() }
        focusWatcher.start()
        fullDiskAccess.refresh()
        startWatchingIfPossible()
    }

    func showInbox() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        inboxWindow.present()
    }

    /// When a banner was last clicked: the reopen macOS may send for that click
    /// mustn't bring the inbox over the app the click went to.
    private var bannerClickedAt: Date?

    /// The Dock icon clicked, or the app opened again while it runs: the inbox shows,
    /// unless this is the reopen for a banner's click, which went where it goes.
    func handleReopen() {
        if let clicked = bannerClickedAt, Date().timeIntervalSince(clicked) < 2 {
            SafeDiagnosticLog.shared.record("banners: reopen for a click, inbox left as it is")
            return
        }
        showInbox()
    }

    /// Waits, up to a second, for Karui to be the active app, and a moment more for
    /// the activation to settle. False when it never came forward.
    private static func untilActive() async -> Bool {
        for _ in 0..<20 where !NSApp.isActive {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard NSApp.isActive else { return false }
        try? await Task.sleep(for: .milliseconds(100))
        return true
    }

    /// "Karui", or the name of what the inbox has open after it.
    func setInboxWindowTitle(_ title: String) {
        inboxWindow.window?.title = title
    }

    /// Deletes the notification open in full and goes back to the list, which it
    /// has left; Undo brings it back there.
    func deleteOpenItem() {
        guard let id = inbox.openItemID else { return }
        inbox.openItemID = nil
        delete([id])
    }

    func inboxWindowAppeared() {
        NSApp.setActivationPolicy(.regular)
    }

    /// Without a window the app drops out of the Dock when the person prefers that;
    /// it is still running, and the menu bar item or a relaunch brings it back.
    func inboxWindowClosed() {
        guard !settings.showsDockIcon else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: Sync Now

    /// Asks the iPhone to send its History and take the Mac's actions now, and
    /// fetches the day's verdicts here right away. The ask is a silent push, which
    /// iOS delivers when it sees fit, so the status line says what has happened.
    func syncNow() {
        guard !DemoMode.isActive else { return }
        inbox.syncNote = L10n.string("Asking your iPhone…")
        let presence = presence
        let verdicts = verdicts
        let sync = sync
        Task {
            let asked = await presence.requestSync()
            await MainActor.run {
                if asked {
                    self.syncRequestedAt = Date()
                    self.inbox.syncNote = L10n.format("Asked the iPhone at %@", Self.timeFormatter.string(from: Date()))
                } else {
                    self.inbox.syncNote = L10n.string("Could not reach iCloud")
                }
            }
            await sync.deleteExpired()
            await verdicts.fetch()
            await self.sortingSettings.refresh()
            await self.askIPhoneToSort()
        }
    }

    // MARK: Pushes

    /// A change on the iPhone, pushed by CloudKit: fetched now, not on the next poll.
    func handleRemoteNotification(_ userInfo: [String: Any]) {
        guard let change = MacSubscriptions.change(in: userInfo) else {
            // The iPhone's: every device with this iCloud data gets every push.
            SafeDiagnosticLog.shared.record("pushes: one for the iPhone, ignored")
            if MacSubscriptions.isIPhoneAlert(userInfo) { banners.removeIPhoneAlerts() }
            return
        }
        switch change {
        case .verdict: SafeDiagnosticLog.shared.record("pushes: a verdict changed")
        case .settings: SafeDiagnosticLog.shared.record("pushes: sorting settings changed")
        }
        let verdicts = verdicts
        let sortingSettings = sortingSettings
        Task {
            switch change {
            case .verdict(let recordID): await verdicts.fetch(recordID: recordID)
            case .settings: await sortingSettings.refresh()
            }
        }
    }

    // MARK: Banners

    func badgesAreBlocked() async -> Bool {
        await banners.badgesAreBlocked()
    }

    /// The person turned on quieting the iPhone: this Mac will show banners instead.
    func reportsUseChanged() {
        if settings.reportsUse { banners.requestPermission() }
        presenceReporter.refresh()
    }

    /// While the person is using this Mac the iPhone alerts quietly, so Important
    /// notifications only the iPhone received get a banner here. After a moment, in
    /// case this Mac's own copy arrives and takes the stand-in's place, and only:
    /// - for an app that isn't on this Mac, or one a Focus is keeping quiet here. An app
    ///   that's here shows its own banner, and when it didn't, macOS meant it not to,
    ///   as for the conversation open in Messages;
    /// - when iCloud doesn't say it was read meanwhile, on the iPhone or a Mac.
    private func bannerIfAtMac(_ ids: [String]) {
        guard settings.reportsUse, presenceReporter.isInUse else { return }
        let fresh = ids.filter { id in
            guard let item = inbox.item(id: id), let verdict = item.verdict else { return false }
            return verdict.category == "notifyNow" && item.isUnread
                && Date().timeIntervalSince(verdict.triagedAt) < MacBanners.freshness
        }
        guard !fresh.isEmpty else { return }
        let verdicts = verdicts
        Task { [weak self] in
            try? await Task.sleep(for: MacBanners.settleDelay)
            let focus = await Task.detached { MacFocusFiles.activeFocus() }.value
            let isKaruisFocus = MacRepost.isKaruisFocus(focus)
            for id in fresh {
                guard let self, let item = inbox.item(id: id), item.isUnread, item.category == "notifyNow" else { continue }
                if let appID = AppLauncher.installedBundleIdentifier(for: item.app),
                   !isKaruisFocus || focus?.allowedApps.contains(appID) == true {
                    SafeDiagnosticLog.shared.record("banners: none for \(item.app), its own app is on this Mac")
                    continue
                }
                if await verdicts.isRead(fingerprint: item.fingerprint) == true {
                    SafeDiagnosticLog.shared.record("banners: none for \(item.app), read meanwhile")
                    continue
                }
                guard inbox.item(id: id)?.isUnread == true else { continue }
                banners.post(item)
            }
        }
    }

    /// This Mac's own notifications given a banner during a Focus, by item ID.
    private var reposted = Set<String>()
    private let focusWatcher = MacFocusWatcher()

    /// During a Focus that lets Karui through, this Mac's apps are quiet: their Important
    /// notifications come again as Karui's. Whenever a verdict lands, this Mac's or
    /// the iPhone's, the recent ones are looked at again (`MacRepost`).
    private func repostIfFocused() {
        let now = Date()
        let candidates = inbox.items.filter {
            $0.id.hasPrefix("notification-") && (reposted.contains($0.id) || now.timeIntervalSince($0.deliveredAt) < MacRepost.window)
        }.map(\.id)
        guard !candidates.isEmpty else { return }
        Task { [weak self] in
            let focus = await Task.detached { MacFocusFiles.activeFocus() }.value
            // The filter, should macOS run it after all, is a second way to know.
            let isFiltering = MacRepost.isKaruisFocus(focus) ? true : await MacFocusState.isFiltering()
            guard let self else { return }
            for id in candidates {
                guard let item = inbox.item(id: id) else {
                    reposted.remove(id)
                    continue
                }
                switch MacRepost.action(for: item, isFiltering: isFiltering, allowedApps: focus?.allowedApps ?? [], isPosted: reposted.contains(id)) {
                case .post:
                    // Counted as posted while it waits, so it's never posted twice.
                    reposted.insert(id)
                    Task { [weak self] in await self?.repostUnlessRead(id) }
                case .withdraw:
                    reposted.remove(id)
                    banners.remove(items: [item])
                    SafeDiagnosticLog.shared.record("banners: withdrew one from \(item.app), read or no longer Important")
                case .none:
                    break
                }
            }
            // Past the window, a banner stays as it is.
            reposted = reposted.filter { inbox.item(id: $0).map { Date().timeIntervalSince($0.deliveredAt) < MacRepost.window * 4 } ?? false }
        }
    }

    /// Posts this Mac's own notification again as Karui's banner, unless it's read
    /// first: checked right before posting, and while its own app is in front, for a
    /// moment before that, in case the person opens it there.
    private func repostUnlessRead(_ id: String) async {
        guard let first = inbox.item(id: id) else { return }
        let hold = MacRepost.hold(for: first, frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        if hold > .zero {
            SafeDiagnosticLog.shared.record("banners: holding one from \(first.app), its app is in front")
        }
        let start = ContinuousClock.now
        while true {
            // Read or withdrawn meanwhile, or no longer Important.
            guard reposted.contains(id), let item = inbox.item(id: id), item.isUnread, item.category == "notifyNow" else {
                reposted.remove(id)
                return
            }
            if await isReadNow(item) {
                reposted.remove(id)
                SafeDiagnosticLog.shared.record("banners: none for \(item.app), read before its banner")
                return
            }
            if start.duration(to: .now) >= hold { break }
            try? await Task.sleep(for: MacRepost.readCheckInterval)
        }
        guard reposted.contains(id), let item = inbox.item(id: id), item.isUnread else { return }
        banners.post(item)
    }

    /// Whether it's read by now: here, in its app, or on the iPhone or another Mac. A
    /// read in its app is reported as the read poll reports it.
    private func isReadNow(_ item: Inbox.Item) async -> Bool {
        if let harvested = await readWatcher.checkNow(fingerprint: item.fingerprint, using: harvesters) {
            SafeDiagnosticLog.shared.record("read: \(harvested.link.app), in its app")
            inbox.markRead(fingerprint: harvested.link.fingerprint)
            await sync.markRead(fingerprint: harvested.link.fingerprint)
            return true
        }
        if await verdicts.isRead(fingerprint: item.fingerprint) == true { return true }
        return inbox.item(id: item.id)?.isUnread != true
    }

    // MARK: Sorting here

    /// Whether the Second Opinion Shortcut is here, for the inbox's setup step; on
    /// launch and each time the person comes back, as from the Shortcuts app.
    func refreshSetupNudge() {
        let nudge = setupNudge
        let name = settings.secondOpinionShortcutName
        Task { await nudge.refreshShortcut(name: name) }
        let openedListings = openedListings
        Task { await openedListings.checkIPhone() }
    }

    var setupStep: SetupNudge.Step? {
        guard !DemoMode.isActive else { return nil }
        return setupNudge.step(
            settings: settings, sorting: sortingSettings, canSort: canSortHere,
            refused: ProtectedFolder.canBeChosen ? fullDiskAccess.refused : [],
            picksAreOn: openedListings.isOnOnIPhone
        )
    }

    /// With the iPhone's settings, as the notification arrives.
    private func sortHere(_ itemID: String) {
        guard settings.sortsOnThisMac else { return }
        sorter.sort(itemID: itemID, in: inbox, shortcutName: settings.secondOpinionShortcutName) { [weak self] _ in
            self?.repostIfFocused()
        }
    }

    var canSortHere: Bool { sorter.canSort }

    private func translateRecent() {
        translations.translateRecent(in: inbox)
    }

    // MARK: Sorting on the iPhone

    /// Notifications only this Mac received go to the iPhone to sort, when the person has
    /// turned that on and the iPhone is sending its History, the way the answers
    /// come back. Without recent verdicts every notification here would look unsorted.
    private func askIPhoneToSort() async {
        guard settings.asksIPhoneToSort, syncStatus.status.isAvailable,
              let newestVerdictAt, Date().timeIntervalSince(newestVerdictAt) <= VerdictRecord.lifetime else { return }
        let requested = await sortRequests.requested()
        let items = inbox.itemsToSortOnIPhone(excluding: requested)
        guard !items.isEmpty else { return }
        await sortRequests.send(items.prefix(SortRequests.batchLimit).map(SortRequests.Request.init))
    }

    /// Sends a harvested link and watches for the item being read here.
    private func linkUp(_ harvested: HarvestedLink, from record: NotificationRecord) async {
        let link = harvested.link
        // Field lengths and the fingerprint's start, to compare with the iPhone's
        // developer readout when a lookup misses; never the fields themselves.
        SafeDiagnosticLog.shared.record(
            "harvest: \(link.app) \(link.opensExactContent ? "exact" : "conversation") · \(link.fingerprint.prefix(12))"
            + " · title \(record.title?.count ?? 0), subtitle \(record.subtitle?.count ?? 0), body \(record.body?.count ?? 0)"
        )
        inbox.setLink(link, for: record)
        if harvested.isBulkFromNewSender == true {
            inbox.markBulkFromNewSender(fingerprint: link.fingerprint, notificationID: Inbox.id(for: record))
            holdDownBulkMail()
        }
        let sent = await sync.send(link)
        if let readAt = sent?.readAt {
            inbox.markRead(fingerprint: link.fingerprint, at: readAt)
        } else {
            await readWatcher.track(harvested)
        }
        relinkMismatched()
    }

    /// Emails Spark here marks as bulk mail from a sender new to the person, which a
    /// model called Important (`BulkMailCap`): this Mac's own answer comes down, when
    /// the mark arrived after the sort, and the iPhone's is held down here and the
    /// iPhone told once, so it lowers its own and withdraws its alert. Run when a mark
    /// or the iPhone's verdicts arrive.
    private func holdDownBulkMail(now: Date = Date()) {
        guard let policy = sortingSettings.policy else { return }
        var lowered = 0
        var toTell = Set<String>()
        for item in inbox.items where item.isBulkFromNewSender && item.chosenCategory == nil
            && now.timeIntervalSince(item.deliveredAt) < MacBulkMail.reach {
            if let own = item.macVerdict, let capped = MacBulkMail.lowered(own, of: item, policy: policy) {
                inbox.setMacVerdict(capped, id: item.id)
                lowered += 1
            }
            // Asked once: not again by this Mac, and not after the iPhone's refusal.
            if let verdict = item.verdict, item.cappedCategory == nil, verdict.macCap != VerdictRecordSchema.macCapDeclined,
               MacBulkMail.holdsDown(verdict, of: item, policy: policy) {
                inbox.setCappedCategory("summary", id: item.id)
                toTell.insert(item.fingerprint)
            }
        }
        guard lowered > 0 || !toTell.isEmpty else { return }
        SafeDiagnosticLog.shared.record("bulk mail from a new sender: lowered \(lowered) here, told the iPhone about \(toTell.count)")
        if !toTell.isEmpty {
            let verdicts = verdicts
            Task { await verdicts.apply(.capBulkMail, to: Array(toTell)) }
        }
        repostIfFocused()
        banners.remove(items: inbox.items.filter { !$0.isUnread })
    }

    /// A link whose item took the iPhone's fingerprint in a loose match goes again
    /// under that fingerprint, which is what the iPhone looks up. Read here already,
    /// it goes read, so the iPhone clears its alert; read later, the read is reported
    /// under that fingerprint too.
    private func relinkMismatched() {
        let relinks = inbox.relinks()
        guard !relinks.isEmpty else { return }
        for relink in relinks { inbox.setLink(relink.link) }
        Task { [sync, verdicts, readWatcher] in
            for relink in relinks {
                let link = relink.link
                await readWatcher.rename(relink.previousFingerprint, to: link.fingerprint)
                let sent = await sync.send(link)
                SafeDiagnosticLog.shared.record("harvest: \(link.app) link sent again under the iPhone's fingerprint")
                if relink.readHere, let sent, sent.readAt == nil {
                    await sync.markRead(fingerprint: link.fingerprint)
                    await verdicts.apply(.read, to: [link.fingerprint])
                    SafeDiagnosticLog.shared.record("read: \(link.app), read here before the iPhone's copy matched")
                }
            }
        }
    }

    /// Spark can post its notification before the email is in its database, so a
    /// notification that found nothing is looked up again a little later, twice.
    private func retryHarvest(_ record: NotificationRecord) {
        guard let app = KnownApp(macBundleIdentifier: record.bundleIdentifier) else { return }
        let harvesters = harvesters
        let fingerprint = Inbox.fingerprint(for: record, as: app)
        Task { [weak self] in
            for delay in Self.harvestRetryDelays {
                try? await Task.sleep(for: delay)
                // Gone, replaced by another notification, or linked meanwhile.
                guard let self, let item = self.inbox.item(id: Inbox.id(for: record)),
                      item.fingerprint == fingerprint, item.link == nil else { return }
                if let harvested = await harvesters.harvest(record) {
                    SafeDiagnosticLog.shared.record("harvest: found on a retry, after \(delay)")
                    await self.linkUp(harvested, from: record)
                    return
                }
            }
        }
    }

    struct VerdictLinkAttempt: Equatable {
        var count: Int
        var lastAt: Date
    }

    /// How long after a miss the same email is looked up again, and how many times
    /// in all. Spark here may not have the email yet when the iPhone's verdict comes:
    /// a Mac asleep gets the verdicts in a dark wake, before Spark has fetched any
    /// mail, and an awake Mac's Spark can trail the iPhone by a minute. Verdicts come
    /// again with every pass and every push, so a miss is retried with the next one
    /// after this long.
    static let verdictLinkRetryInterval: TimeInterval = 2 * 60
    static let verdictLinkMaxAttempts = 12

    /// Whether to look up this verdict's email now: never tried, or missed and due again.
    static func shouldLookUp(_ attempt: VerdictLinkAttempt?, now: Date) -> Bool {
        guard let attempt else { return true }
        return attempt.count < verdictLinkMaxAttempts
            && now.timeIntervalSince(attempt.lastAt) >= verdictLinkRetryInterval
    }

    /// Spark links for the emails the iPhone notified about that have none: ones
    /// this Mac didn't announce, or whose harvest here missed. Spark here has every
    /// email, so the iPhone's subject and time find it. A miss is looked up again
    /// with later verdicts, a few minutes apart, for the day a link lasts. Then any
    /// link left under the Mac's fingerprint after a loose match goes again under
    /// the iPhone's.
    private func linkFromVerdicts(_ verdicts: [VerdictRecord], now: Date = Date()) {
        var wanted: [VerdictRecord] = []
        var retries = 0
        for verdict in verdicts where verdict.deletedAt == nil
            && Inbox.appName(verdict.app) == KnownApp.spark.rawValue
            && now.timeIntervalSince(verdict.triagedAt) < DeepLinkRecord.lifetime
            && verdict.subtitle?.isEmpty == false
            && Self.shouldLookUp(verdictLinkAttempts[verdict.fingerprint], now: now)
            && !inbox.items.contains(where: { $0.fingerprint == verdict.fingerprint && $0.link != nil }) {
            let previous = verdictLinkAttempts[verdict.fingerprint]
            if previous != nil { retries += 1 }
            verdictLinkAttempts[verdict.fingerprint] = VerdictLinkAttempt(count: (previous?.count ?? 0) + 1, lastAt: now)
            wanted.append(verdict)
        }
        relinkMismatched()
        guard !wanted.isEmpty else { return }
        let spark = sparkFromVerdicts
        Task { [weak self] in
            var found = 0
            for verdict in wanted {
                guard let self,
                      let harvested = spark.harvest(fingerprint: verdict.fingerprint, subject: verdict.subtitle ?? "", near: verdict.triagedAt)
                else { continue }
                found += 1
                self.inbox.setLink(harvested.link)
                if harvested.isBulkFromNewSender == true {
                    self.inbox.markBulkFromNewSender(fingerprint: harvested.link.fingerprint)
                    self.holdDownBulkMail()
                }
                let sent = await self.sync.send(harvested.link)
                if let readAt = sent?.readAt {
                    self.inbox.markRead(fingerprint: harvested.link.fingerprint, at: readAt)
                } else if verdict.isUnread, verdict.readAt == nil {
                    await self.readWatcher.track(harvested)
                }
            }
            // Retries that find nothing again aren't news.
            guard found > 0 || retries < wanted.count else { return }
            let again = retries == 0 ? "" : " (\(retries) looked up again)"
            SafeDiagnosticLog.shared.record("harvest: Spark from the iPhone's verdicts, \(found) of \(wanted.count) found\(again)")
        }
    }

    /// How long this Mac's own copy of a Discord message, or another Mac's link for it,
    /// gets to arrive before the iPhone's takes its channel's link instead.
    private static let discordChannelDelay: Duration = .seconds(30)

    /// Links to the channel for the Discord notifications only the iPhone got, as
    /// reactions are (`DiscordLink.channel`).
    private func linkDiscordChannels(_ verdicts: [VerdictRecord], now: Date = Date()) {
        let waiting = verdicts.filter {
            $0.deletedAt == nil && Inbox.appName($0.app) == KnownApp.discord.rawValue
                && now.timeIntervalSince($0.triagedAt) < DeepLinkRecord.lifetime
                && DiscordTitle($0.title).place != nil && !discordChannelsTried.contains($0.fingerprint)
        }
        guard !waiting.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.discordChannelDelay)
            guard let self else { return }
            var linked = 0
            for verdict in waiting {
                guard let item = self.inbox.items.first(where: { $0.fingerprint == verdict.fingerprint }), item.link == nil,
                      let channel = DiscordLink.channel(for: verdict.title, knownFrom: self.inbox.items),
                      self.discordChannelsTried.insert(verdict.fingerprint).inserted else { continue }
                if let link = await self.sync.fetchLink(fingerprint: verdict.fingerprint, deliveredNear: verdict.triagedAt) {
                    self.inbox.setLink(link)
                    continue
                }
                let link = DeepLinkRecord(
                    fingerprint: verdict.fingerprint, app: KnownApp.discord.rawValue, url: channel,
                    opensExactContent: false, deliveredAt: verdict.triagedAt
                )
                self.inbox.setLink(link)
                _ = await self.sync.send(link)
                linked += 1
            }
            if linked > 0 { SafeDiagnosticLog.shared.record("harvest: Discord, \(linked) linked to the channel, by an earlier message there") }
        }
    }

    private func noteVerdictsArrived(_ verdicts: [VerdictRecord]) {
        if let newest = verdicts.map(\.triagedAt).max(), newest > newestVerdictAt ?? .distantPast {
            newestVerdictAt = newest
        }
        guard let syncRequestedAt, Date().timeIntervalSince(syncRequestedAt) < 10 * 60 else { return }
        self.syncRequestedAt = nil
        inbox.syncNote = L10n.format("Synced at %@", Self.timeFormatter.string(from: Date()))
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    // MARK: Opening

    /// One level up: the list from an open notification, the groups from an open group.
    func goBack() {
        if inbox.openItemID != nil {
            inbox.openItemID = nil
        } else if inbox.openGroupID != nil {
            inbox.openGroupID = nil
        }
    }

    var canGoBack: Bool { inbox.openItemID != nil || inbox.openGroupID != nil }

    /// Return on a selection: one notification opens, one group opens.
    func openSelection() {
        let selected = inbox.selectedItems
        if selected.count == 1, let item = selected.first { open(item) }
    }

    /// Opens the item where it has somewhere to open, or shows it in full. One of
    /// Messages, Spark, or Slack without a link here takes another Mac's from iCloud
    /// when there is one. A Messages notification still without a link tries its
    /// conversation, by the
    /// sender, the way the iPhone does. With the preview pane showing it already,
    /// one with nowhere more exact opens its app instead.
    func open(_ item: Inbox.Item) {
        open(item, otherwise: openWithoutLink)
    }

    /// The Open button and Return on a notification already shown: the same, but
    /// with nowhere more exact it opens the app, since the item is already in view.
    func openInApp(_ item: Inbox.Item) {
        open(item) { AppLauncher.open($0.app) }
    }

    private func open(_ item: Inbox.Item, otherwise fallback: @escaping @MainActor (Inbox.Item) -> Void) {
        if let link = item.link {
            openLink(link, app: item.app)
            return
        }
        guard KnownApp(rawValue: item.app) != nil, !DemoMode.isActive else {
            fallback(item)
            return
        }
        let sync = sync
        Task { @MainActor in
            // Another Mac's link: one that was on when this one wasn't, or whose app
            // had the email or message first.
            if let link = await sync.fetchLink(fingerprint: item.fingerprint, deliveredNear: item.deliveredAt),
               Inbox.linkFits(link.url, app: item.app) {
                self.inbox.setLink(link)
                self.openLink(link, app: item.app)
                return
            }
            guard item.app == KnownApp.messages.rawValue else {
                fallback(item)
                return
            }
            if let url = await MessagesConversationFinder().url(sender: item.sender, subtitle: item.subtitle) {
                SafeDiagnosticLog.shared.record("messages: conversation found by the sender")
                NSWorkspace.shared.open(url)
            } else {
                fallback(item)
            }
        }
    }

    private func openLink(_ link: DeepLinkRecord, app: String) {
        let url = switch KnownApp(rawValue: app) {
        case .slack: SlackLink.macURL(for: link.url)
        case .discord: DiscordLink.macURL(for: link.url)
        default: link.url
        }
        NSWorkspace.shared.open(url)
    }

    private func openWithoutLink(_ item: Inbox.Item) {
        if inbox.showsPreview, AppLauncher.canOpen(item.app) {
            AppLauncher.open(item.app)
        } else {
            inbox.openItemID = item.id
        }
    }

    // MARK: Actions on the inbox, applied here at once and sent to the iPhone.

    /// Messages only the iPhone's notification brought here: with the conversation open
    /// in Messages, macOS posts nothing, so there's no notification of this Mac's to
    /// watch. Found in Messages' own database by their text and time, and read here,
    /// and on the iPhone, once Messages says so.
    private func readIPhoneOnlyMessages() async {
        let now = Date()
        let lookups = inbox.items.compactMap { item -> (id: String, text: String, at: Date)? in
            guard item.app == KnownApp.messages.rawValue, !item.id.hasPrefix("notification-"), item.isUnread,
                  now.timeIntervalSince(item.deliveredAt) < ReadWatcher.lifetime,
                  let body = item.body, !body.isEmpty else { return nil }
            return (item.id, body, item.deliveredAt)
        }
        guard !lookups.isEmpty else { return }
        let read = await Task.detached {
            lookups.filter { (try? ChatDatabase.standard.isRead(text: $0.text, near: $0.at)) == true }.map(\.id)
        }.value
        guard !read.isEmpty else { return }
        SafeDiagnosticLog.shared.record("read: \(read.count) Messages only the iPhone got, in Messages here")
        markRead(Set(read))
    }

    func markRead(_ ids: Set<String>) {
        let items = inbox.items.filter { ids.contains($0.id) && $0.isUnread }
        guard !items.isEmpty else { return }
        inbox.markRead(ids: ids)
        banners.remove(items: items)
        let sync = sync
        let verdicts = verdicts
        Task {
            for item in items where item.link != nil {
                await sync.markRead(fingerprint: item.fingerprint)
            }
            await verdicts.apply(.read, to: items.map(\.fingerprint))
        }
    }

    func setCategory(_ category: String, _ ids: Set<String>) {
        let items = inbox.items.filter { ids.contains($0.id) && $0.category != category }
        guard !items.isEmpty else { return }
        inbox.setCategory(category, ids: ids)
        let verdicts = verdicts
        Task { await verdicts.apply(.category(category), to: items.map(\.fingerprint)) }
    }

    /// How long a deletion waits before the iPhone is told, so Undo can take it back whole.
    private static let deleteGracePeriod: Duration = .seconds(5)
    private var pendingDeletes: [UUID: Task<Void, Never>] = [:]

    func delete(_ ids: Set<String>) {
        let removed = inbox.remove(ids: ids)
        guard !removed.isEmpty else { return }
        let token = UUID()
        let verdicts = verdicts
        let fingerprints = removed.map(\.fingerprint)
        pendingDeletes[token] = Task {
            try? await Task.sleep(for: Self.deleteGracePeriod)
            guard !Task.isCancelled else { return }
            await verdicts.apply(.delete, to: fingerprints)
            await MainActor.run { self.pendingDeletes.removeValue(forKey: token) }
        }
        inboxWindow.window?.undoManager?.registerUndo(withTarget: self) { coordinator in
            coordinator.undoDelete(token: token, removed: removed)
        }
        inboxWindow.window?.undoManager?.setActionName(L10n.string("Delete"))
        let toast = Inbox.Toast(message: L10n.format("%d deleted", removed.count)) { [weak self] in
            self?.inboxWindow.window?.undoManager?.undo()
        }
        inbox.toast = toast
        Task { [weak self] in
            try? await Task.sleep(for: Self.deleteGracePeriod)
            if self?.inbox.toast?.id == toast.id { self?.inbox.toast = nil }
        }
    }

    private func undoDelete(token: UUID, removed: [Inbox.Item]) {
        inbox.toast = nil
        inbox.restore(removed)
        if let pending = pendingDeletes.removeValue(forKey: token) {
            // Not yet sent: nothing to take back on iCloud.
            pending.cancel()
        } else {
            let verdicts = verdicts
            Task { await verdicts.apply(.undelete, to: removed.map(\.fingerprint)) }
        }
        inboxWindow.window?.undoManager?.registerUndo(withTarget: self) { coordinator in
            coordinator.delete(Set(removed.map(\.id)))
        }
    }

    /// While Notification Center's database is missing, the probe runs again every
    /// so often, and the watcher starts the moment macOS has made a new one.
    private var missingDatabaseTask: Task<Void, Never>?

    private func keepLookingForDatabase() {
        guard fullDiskAccess.isDatabaseMissing, missingDatabaseTask == nil else { return }
        missingDatabaseTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                fullDiskAccess.refresh()
                startWatchingIfPossible()
                if !fullDiskAccess.isDatabaseMissing { break }
            }
            self?.missingDatabaseTask = nil
        }
    }

    /// For the missing-database card: the watcher starts as soon as the new database
    /// is there, not at the next 30-second check.
    func restartNotificationCenter() async {
        await fullDiskAccess.restartNotificationCenter()
        startWatchingIfPossible()
    }

    private func startWatchingIfPossible() {
        keepLookingForDatabase()
        guard fullDiskAccess.isGranted, watcher == nil else { return }
        let watcher = NotificationDatabaseWatcher(
            database: .standard,
            bundleIdentifiers: harvesters.bundleIdentifiers,
            interval: .seconds(1)
        )
        self.watcher = watcher
        let harvesters = harvesters
        let inbox = inbox
        let sync = sync
        let readWatcher = readWatcher
        let verdicts = verdicts
        let reminderWatches = reminderWatches
        Task { await verdicts.start() }
        sortRequestTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.sortRequestInterval)
                await self?.askIPhoneToSort()
                await reminderWatches.check()
                // Picks up translation turned on, on the iPhone, and what came in meanwhile.
                await MainActor.run { self?.translateRecent() }
            }
        }
        watchTask = Task {
            for await event in watcher.events() {
                switch event {
                case .appeared(let record), .backfilled(let record):
                    if case .appeared = event {
                        SafeDiagnosticLog.shared.record("watcher: \(record.bundleIdentifier) appeared")
                    }
                    // Shown with or without a link; the verdict is the iPhone's to send.
                    if let app = KnownApp(macBundleIdentifier: record.bundleIdentifier) {
                        let isNew = inbox.add(record, as: app)
                        // New ones only: a launch's backfill would keep the model busy for
                        // minutes. Translated first, so the model reads the translation too.
                        if case .appeared = event, isNew {
                            let id = Inbox.id(for: record)
                            self.translations.translate(id, in: self.inbox) { self.sortHere(id) }
                        }
                    }
                    // Kept from before a relaunch: the link is on iCloud already, so
                    // only the read-watch is picked up again, when it's still unread.
                    if case .backfilled = event, let app = KnownApp(macBundleIdentifier: record.bundleIdentifier),
                       let kept = inbox.item(id: Inbox.id(for: record)), kept.link != nil,
                       kept.fingerprint == Inbox.fingerprint(for: record, as: app) {
                        if kept.readAt == nil, let harvested = await harvesters.harvest(record) {
                            await readWatcher.track(harvested)
                        }
                        continue
                    }
                    if let harvested = await harvesters.harvest(record) {
                        await self.linkUp(harvested, from: record)
                    } else if case .appeared = event {
                        self.retryHarvest(record)
                    }
                case .disappeared(let id):
                    // Cleared here, or removed by its app once read: seen either way.
                    // Unless its app says otherwise, which Discord takes a moment to.
                    let gone = await readWatcher.notificationDisappeared(id: id)
                    guard !gone.isEmpty else { continue }
                    Task {
                        for harvested in gone {
                            guard await harvesters.goneMeansRead(harvested) else {
                                SafeDiagnosticLog.shared.record("read: \(harvested.link.app), cleared by the app itself, still unread")
                                continue
                            }
                            SafeDiagnosticLog.shared.record("read: \(harvested.link.app), notification gone")
                            inbox.markRead(fingerprint: harvested.link.fingerprint)
                            await sync.markRead(fingerprint: harvested.link.fingerprint)
                        }
                    }
                }
            }
        }
        readPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.readPollInterval)
                for harvested in await readWatcher.poll(using: harvesters) {
                    SafeDiagnosticLog.shared.record("read: \(harvested.link.app), in its app")
                    inbox.markRead(fingerprint: harvested.link.fingerprint)
                    await sync.markRead(fingerprint: harvested.link.fingerprint)
                }
                await self?.readIPhoneOnlyMessages()
            }
        }
    }
}
