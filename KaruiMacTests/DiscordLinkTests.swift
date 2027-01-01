import KaruiLinkKit
import XCTest
@testable import KaruiMac

/// Discord's notifications carry a link to the message. IDs here are made up.
final class DiscordLinkTests: XCTestCase {
    private func record(userInfo: [String: String]) -> NotificationRecord {
        NotificationRecord(
            id: 7, bundleIdentifier: "com.hnc.discord", deliveredAt: Date(timeIntervalSince1970: 1_798_800_000),
            title: "Sam", subtitle: nil, body: "Are you coming tonight?", identifier: "333333333333333333", userInfo: userInfo
        )
    }

    func testLinksTheMessageByItsWebAddress() async {
        let harvested = await DiscordHarvester().harvest(record(userInfo: [
            "fallbackDeepLink": "discord://discord.com/channels/111111111111111111/222222222222222222/333333333333333333",
        ]))
        XCTAssertEqual(
            harvested?.link.url.absoluteString,
            "https://discord.com/channels/111111111111111111/222222222222222222/333333333333333333"
        )
        XCTAssertEqual(harvested?.link.app, "Discord")
        XCTAssertEqual(harvested?.link.opensExactContent, true)
        XCTAssertEqual(harvested?.notificationID, 7)
        let fits = await Inbox.linkFits(URL(string: "https://discord.com/channels/@me/22/33")!, app: "Discord")
        XCTAssertTrue(fits, "kept at the next launch")
    }

    func testADirectMessageHasNoServer() {
        XCTAssertEqual(
            DiscordLink.message(link: "discord://discord.com/channels/@me/222222222222222222/333333333333333333"),
            DiscordLink.Message(server: "@me", channelID: "222222222222222222", messageID: "333333333333333333")
        )
    }

    /// Discord also notifies about calls, friend requests, and games.
    func testAnythingElseMakesNoLink() async {
        let none = await DiscordHarvester().harvest(record(userInfo: [:]))
        XCTAssertNil(none)
        for link in [
            "discord://discord.com/channels/@me",
            "discord://discord.com/channels/@me/222222222222222222",
            "https://example.com/channels/1/2/3",
            "https://discord.com.example.com/channels/1/2/3",
            "discord://discord.com/channels/1/2/3?next=https://example.com",
        ] {
            XCTAssertNil(DiscordLink.message(link: link), link)
        }
    }

    func testOpensInDiscordOnTheMac() {
        XCTAssertEqual(
            DiscordLink.macURL(for: URL(string: "https://discord.com/channels/@me/22/33")!).absoluteString,
            "discord://discord.com/channels/@me/22/33"
        )
        let other = URL(string: "https://example.com/")!
        XCTAssertEqual(DiscordLink.macURL(for: other), other)
    }

    /// A reaction reaches only the iPhone: it opens the channel, once a message there
    /// has been linked.
    @MainActor
    func testAReactionTakesItsChannelFromAnEarlierMessage() {
        func item(_ app: String, _ title: String, url: String, exact: Bool = true) -> Inbox.Item {
            let date = Date(timeIntervalSince1970: 1_798_800_000)
            var item = Inbox.Item(id: url, app: app, fingerprint: url, title: "Mika (#random, Text Channels)", subtitle: nil, body: "Hi", deliveredAt: date)
            item.link = DeepLinkRecord(fingerprint: url, app: app, url: URL(string: url)!, opensExactContent: exact, deliveredAt: date)
            item.verdict = VerdictRecord(fingerprint: url, app: app, category: "summary", interest: nil, reason: "", triagedAt: date, isUnread: false, title: title, body: "Hi")
            return item
        }
        let items = [
            item("Discord", "Mika (#random, Book Club)", url: "https://discord.com/channels/99/98/97"),
            item("Discord", "Mika (#random, Hiking Club)", url: "https://discord.com/channels/11/22", exact: false),
            item("Discord", "Mika (#random, Hiking Club)", url: "https://discord.com/channels/11/22/33"),
        ]
        XCTAssertEqual(
            DiscordLink.channel(for: "Ken (#random, Hiking Club)", knownFrom: items)?.absoluteString,
            "https://discord.com/channels/11/22"
        )
        XCTAssertNil(DiscordLink.channel(for: "Ken (#general, Hiking Club)", knownFrom: items))
        XCTAssertNil(DiscordLink.channel(for: "Ken", knownFrom: items))
        XCTAssertEqual(
            DiscordLink.macURL(for: URL(string: "https://discord.com/channels/11/22")!).absoluteString, "discord://discord.com/channels/11/22"
        )
    }

    // MARK: A notification leaving Notification Center

    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    func testFindsTheLastLoadInTheLog() {
        let log = """
        [2027-01-01 09:00:00.100] [info]  [default] [BUILD INFO] Release Channel: stable, Build Number: 1
        [2027-01-01 09:00:01.000] [info]  [GatewaySocket] [READY] took 900ms
        [2027-01-01 17:10:00.070] [info]  [default] [BUILD INFO] Release Channel: stable, Build Number: 2
        [2027-01-01 17:10:02.000] [info]  [GatewaySocket] [READY] took 900ms
        """
        XCTAssertEqual(DiscordLog.lastLoad(in: log, timeZone: tokyo), ISO8601DateFormatter().date(from: "2027-01-01T08:10:00Z"))
        XCTAssertNil(DiscordLog.lastLoad(in: "[2027-01-01 17:10:02.000] [info]  hello", timeZone: tokyo))
    }

    private func gone(loadedAgo: TimeInterval?, launchedAgo: TimeInterval?, log: Bool = true) async throws -> Bool {
        let now = Date(timeIntervalSince1970: 1_798_800_000)
        let folder = FileManager.default.temporaryDirectory.appending(path: "DiscordLinkTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "renderer_js.log")
        if log {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let line = loadedAgo.map { "[\(formatter.string(from: now.addingTimeInterval(-$0))).070] [info]  [default] [BUILD INFO] x\n" } ?? ""
            try Data(line.utf8).write(to: url)
        }
        let launched = launchedAgo.map { now.addingTimeInterval(-$0) }
        return await DiscordHarvester(logURL: url, launchedAt: { launched }, logDelay: .zero).goneMeansRead(now: { now })
    }

    func testGoneMeansReadWhileDiscordKeepsRunning() async throws {
        let read = try await gone(loadedAgo: 3600, launchedAgo: 3600)
        XCTAssertTrue(read)
    }

    /// Discord clears every notification as it loads; what was unread still is.
    func testGoneAsDiscordLoadsIsNotRead() async throws {
        let reloaded = try await gone(loadedAgo: 5, launchedAgo: 3600)
        XCTAssertFalse(reloaded, "reloaded, in the same process")
        let opened = try await gone(loadedAgo: nil, launchedAgo: 5)
        XCTAssertFalse(opened, "opened or updated")
        let unknown = try await gone(loadedAgo: nil, launchedAgo: nil, log: false)
        XCTAssertFalse(unknown, "no log to tell by, so the alert stays")
    }

    func testOtherAppsStillCountAsReadWhenGone() async {
        let registry = HarvesterRegistry(harvesters: [SparkHarvester(), DiscordHarvester()])
        let link = DeepLinkRecord(
            fingerprint: "f", app: "Spark", url: URL(string: "readdle-spark://x")!, opensExactContent: true, deliveredAt: Date()
        )
        let read = await registry.goneMeansRead(HarvestedLink(link: link, readProbe: nil, notificationID: 1))
        XCTAssertTrue(read)
    }

    /// The iPhone waits for a link, and quiets its alert, for each app named here.
    @MainActor
    func testDiscordIsOfferedOnlyWhereItIsInstalled() {
        XCTAssertTrue(CompanionPresence.apps(isInstalled: { _ in true }).contains("Discord"))
        XCTAssertEqual(CompanionPresence.apps(isInstalled: { _ in false }), ["Messages", "Spark", "Slack"])
    }
}
