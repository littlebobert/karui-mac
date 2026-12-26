import SwiftUI

struct SettingsView: View {
    let coordinator: AppCoordinator
    /// Nil while checking.
    @State private var isShortcutInstalled: Bool?
    @State private var badgesAreBlocked = false

    private var sortingStatus: String {
        guard #available(macOS 26.0, *) else {
            return L10n.string("Needs macOS 26 or later, with Apple Intelligence turned on.")
        }
        guard coordinator.sortingSettings.policy != nil else {
            return L10n.string("Waiting for your iPhone’s settings. In Karui on your iPhone, turn on Show History on your Mac.")
        }
        guard let updatedAt = coordinator.sortingSettings.updatedAt else {
            return L10n.string("Sorts each notification as it arrives, with your iPhone’s settings. Nothing leaves this Mac for it.")
        }
        return L10n.format(
            "Sorts each notification as it arrives, with your iPhone’s settings from %@. Nothing leaves this Mac for it.",
            updatedAt.formatted(date: .abbreviated, time: .shortened)
        )
    }

    private func iPhoneDescription(sendsNotifications: Bool, sortsHere: Bool) -> String {
        guard sendsNotifications else {
            return L10n.string("Each link goes to your iPhone through your iCloud account, with a fingerprint of the notification. The notification's text never leaves this Mac.")
        }
        return sortsHere
            ? L10n.string("Each link goes to your iPhone through your iCloud account, with a fingerprint of the notification. When your iPhone hasn't sorted a notification after two minutes, this Mac sends it with its own verdict, end-to-end encrypted, so it shows in your iPhone's History and alerts you if it's Important. This needs Show History on your Mac turned on in Karui on your iPhone.")
            : L10n.string("Each link goes to your iPhone through your iCloud account, with a fingerprint of the notification. When your iPhone hasn't sorted a notification after two minutes, its text goes too, end-to-end encrypted, so Karui on your iPhone can sort it and alert you if it's Important. This needs Show History on your Mac turned on in Karui on your iPhone.")
    }

    private func checkShortcut() async {
        let name = coordinator.settings.secondOpinionShortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        isShortcutInstalled = name.isEmpty ? false : await MacSecondOpinion.isInstalled(name: name)
    }

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label(L10n.string("General"), systemImage: "gearshape") }
            iPhoneTab
                .tabItem { Label(L10n.string("iPhone"), systemImage: "iphone") }
            sortingTab
                .tabItem { Label(L10n.string("Sorting"), systemImage: "line.3.horizontal.decrease.circle") }
            accessTab
                .tabItem { Label(ProtectedFolder.canBeChosen ? L10n.string("Access") : L10n.string("Full Disk Access"), systemImage: "lock.shield") }
        }
        .onAppear {
            coordinator.loginItem.refresh()
            coordinator.fullDiskAccess.refresh()
            coordinator.refreshSyncStatus()
        }
    }

    private var generalTab: some View {
        @Bindable var settings = coordinator.settings
        return Form {
            Section {
                Toggle(L10n.string("Show in menu bar"), isOn: $settings.showsMenuBarItem)
                Toggle(L10n.string("Show in Dock"), isOn: $settings.showsDockIcon)
                Toggle(L10n.string("Badge with unread Important count"), isOn: $settings.showsUnreadBadge)
                if settings.showsUnreadBadge, badgesAreBlocked {
                    HStack {
                        Text(L10n.string("Badges are off for Karui in System Settings."))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.string("Open Notification Settings")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")!)
                        }
                    }
                }
                Toggle(
                    L10n.string("Start at login"),
                    isOn: Binding(
                        get: { coordinator.loginItem.isEnabled },
                        set: { coordinator.loginItem.setEnabled($0) }
                    )
                )
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: settings.showsUnreadBadge) { badgesAreBlocked = await coordinator.badgesAreBlocked() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { badgesAreBlocked = await coordinator.badgesAreBlocked() }
        }
    }

    private var iPhoneTab: some View {
        @Bindable var settings = coordinator.settings
        return Form {
            Section {
                // A status row, so it doesn't read as a heading.
                LabeledContent(L10n.string("Status")) {
                    switch coordinator.syncStatus.status {
                    case .unknown:
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(coordinator.syncStatus.description)
                        }
                    case .available:
                        Label(coordinator.syncStatus.description, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    default:
                        Label(coordinator.syncStatus.description, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
            Section {
                Toggle(L10n.string("Send notifications only this Mac received to your iPhone"), isOn: $settings.asksIPhoneToSort)
                Text(iPhoneDescription(sendsNotifications: settings.asksIPhoneToSort, sortsHere: settings.sortsOnThisMac && coordinator.canSortHere))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(L10n.string("Quiet your iPhone while you use this Mac"), isOn: $settings.reportsUse)
                    .onChange(of: settings.reportsUse) { coordinator.reportsUseChanged() }
                Text(L10n.string("While you're using this Mac, Karui on your iPhone sends its alerts without sound, and they wait in Notification Center. This Mac shows the Important ones it didn't receive itself. Only whether you're using the Mac goes to your iPhone, through your iCloud account. Wake Me and one-time codes still alert."))
                    .foregroundStyle(.secondary)
            }
            Section(L10n.string("Daily Picks")) {
                Toggle(L10n.string("Leave out what you’ve opened in Safari"), isOn: $settings.sharesOpenedPicks)
                    .onChange(of: settings.sharesOpenedPicks) { coordinator.sharesOpenedPicksChanged() }
                if settings.sharesOpenedPicks, coordinator.fullDiskAccess.refused.contains(.safari) {
                    folderRow(.safari)
                }
                Text(L10n.string("Helps Daily Picks in Karui on your iPhone. Karui compares the public listings it chooses from with Safari’s history here on this Mac, and tells your iPhone only which of those you’ve opened, end-to-end encrypted through iCloud. The rest of your history never leaves this Mac."))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sortingTab: some View {
        @Bindable var settings = coordinator.settings
        return Form {
            Section {
                Toggle(L10n.string("Sort notifications on this Mac"), isOn: $settings.sortsOnThisMac)
                Text(sortingStatus)
                    .foregroundStyle(.secondary)
            }
            if coordinator.sortingSettings.karuiCloudInvite != nil {
                Section(L10n.string("Karui Cloud")) {
                    // Which model, and how it gets there, is the iPhone's choice: the
                    // private route, unless its settings came from an older Karui.
                    Text(coordinator.sortingSettings.policy?.karuiCloudRoute == .private
                        ? L10n.string("Karui Cloud Sorting is on in Karui on your iPhone, so this Mac uses it too: an open model in a hardware enclave chooses the category of what Apple’s on-device model sorted here, with the same prompt your iPhone sends, encrypted on this Mac so that only the enclave can read it. When it doesn’t answer, Private Cloud Sorting is used as before. Turn it off in Karui on your iPhone.")
                        : L10n.string("Karui Cloud Sorting is on in Karui on your iPhone, so this Mac uses it too: OpenAI’s decision model chooses the category of what Apple’s on-device model sorted here, with the same prompt your iPhone sends. When it doesn’t answer, Private Cloud Sorting is used as before. Turn it off in Karui on your iPhone."))
                        .foregroundStyle(.secondary)
                }
            }
            Section(L10n.string("Private Cloud Sorting")) {
                TextField(L10n.string("Private Cloud Sorting Shortcut"), text: $settings.secondOpinionShortcutName)
                LabeledContent(L10n.string("Shortcut")) {
                    switch isShortcutInstalled {
                    case true?: Text(L10n.string("Installed"))
                    case false?:
                        Button(L10n.string("Get the Shortcut")) {
                            NSWorkspace.shared.open(MacSecondOpinion.shortcutURL)
                        }
                    case nil: ProgressView().controlSize(.small)
                    }
                }
                Text(L10n.string("When Private Cloud Sorting is on in Karui on your iPhone, this Mac asks Apple’s Private Cloud Compute through this Shortcut, with the same prompt your iPhone sends. The Shortcut takes text and returns what Use Model, set to Private Cloud Compute, answers."))
                    .foregroundStyle(.secondary)
            }
            Section(L10n.string("Translation")) {
                Text(L10n.string("When Translate notifications is on in Karui on your iPhone, this Mac translates notifications in languages you don’t read into its own language, here on this Mac with Apple’s Translation. For the fastest translations, download the languages in System Settings → General → Language & Region → Translation Languages."))
                    .foregroundStyle(.secondary)
            }
            if let policy = coordinator.sortingSettings.policy {
                IPhoneSortingSettingsSection(policy: policy, updatedAt: coordinator.sortingSettings.updatedAt, emojiHiding: coordinator.sortingSettings.emojiHiding)
            }
        }
        .formStyle(.grouped)
        // The iPhone's settings can run long; the tab scrolls past this.
        .frame(width: Self.width, height: 560)
        .task { await coordinator.sortingSettings.refresh() }
        // Again on each change of name, and when the person comes back from Shortcuts.
        .task(id: settings.secondOpinionShortcutName) { await checkShortcut() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await checkShortcut() }
        }
    }

    @ViewBuilder
    private var accessTab: some View {
        if ProtectedFolder.canBeChosen {
            foldersTab
        } else {
            fullDiskAccessTab
        }
    }

    private var foldersTab: some View {
        Form {
            Section {
                folderRow(.notificationCenter)
                folderRow(.messages)
                folderRow(.focus)
            } footer: {
                Text(L10n.string("Each one opens just that folder. If you gave Karui Full Disk Access, they’re all allowed already."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !coordinator.fullDiskAccess.stillRefused.isEmpty {
                Section(L10n.string("Full Disk Access")) {
                    Text(L10n.string("macOS still won’t let Karui read a folder you allowed. Full Disk Access lets it read them all: press + under the list, choose Karui, then Bypass System Protections."))
                        .foregroundStyle(.secondary)
                    Button(L10n.string("Open System Settings")) {
                        coordinator.fullDiskAccess.openSystemSettings()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func folderRow(_ folder: ProtectedFolder) -> some View {
        LabeledContent {
            if coordinator.fullDiskAccess.refused.contains(folder) {
                Button(L10n.string("Allow…")) { coordinator.allow(folder) }
            } else {
                Text(L10n.string("Allowed"))
            }
        } label: {
            Text(folder.name)
            Text(folder.purpose)
        }
    }

    private var fullDiskAccessTab: some View {
        Form {
            Section {
                LabeledContent(
                    L10n.string("Status"),
                    value: coordinator.fullDiskAccess.isGranted ? L10n.string("On") : L10n.string("Off")
                )
                Text(coordinator.fullDiskAccess.isGranted
                    ? L10n.string("Karui reads Notification Center's database to find where each notification opens. macOS keeps that database behind Full Disk Access.")
                    : FullDiskAccess.instructions)
                    .foregroundStyle(.secondary)
                Button(L10n.string("Open System Settings")) {
                    coordinator.fullDiskAccess.openSystemSettings()
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static let width: CGFloat = 480
}
