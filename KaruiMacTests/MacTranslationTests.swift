import KaruiSorting
import XCTest
@testable import KaruiMac

final class MacTranslationTests: XCTestCase {
    /// As on the iPhone: kana is Japanese, hangul Korean, and handles don't count.
    func testDetectsTheLanguage() {
        XCTAssertEqual(NotificationLanguageDetector.languageCode(for: "明日の会議は10時からです。よろしくお願いします。"), "ja")
        XCTAssertEqual(NotificationLanguageDetector.languageCode(for: "내일 회의는 10시에 시작합니다."), "ko")
        XCTAssertEqual(NotificationLanguageDetector.languageCode(for: "Kannst du mir bitte die Unterlagen bis morgen schicken?"), "de")
        XCTAssertNil(NotificationLanguageDetector.languageCode(for: "ok"))
        XCTAssertNil(NotificationLanguageDetector.languageCode(for: "@darai #internal-kotoba-app-tech"))
    }

    /// Only while the iPhone's setting is on, and never a language the person reads
    /// or the one translations go into.
    func testTranslatesOnlyWhatThePersonDoesntRead() {
        var policy = TriagePolicy.standard
        policy.readLanguages = ["en"]
        policy.translateNotifications = false
        XCTAssertFalse(MacTranslator.shouldTranslate("ja", policy: policy, target: "en"))
        policy.translateNotifications = true
        XCTAssertTrue(MacTranslator.shouldTranslate("ja", policy: policy, target: "en"))
        XCTAssertFalse(MacTranslator.shouldTranslate("en", policy: policy, target: "en"))
        XCTAssertFalse(MacTranslator.shouldTranslate(nil, policy: policy, target: "en"))
        policy.readLanguages = ["en", "ja"]
        XCTAssertFalse(MacTranslator.shouldTranslate("ja", policy: policy, target: "en"))
    }

    /// A sender's name in the title stays; the body follows the notification's language.
    func testLeavesNamesAlone() {
        let fields = TranslatableFields(title: "Yuki Tanaka", subtitle: nil, body: "明日の会議は10時からです。よろしくお願いします。", sender: "Yuki Tanaka")
        XCTAssertEqual(fields.languageCode, "ja")
        XCTAssertEqual(MacTranslator.fieldsNeedingTranslation(fields, from: "ja").map(\.identifier), ["body"])
    }

    /// The translation is what's shown and searched; the original stays on the item.
    func testShowsAndSearchesTheTranslation() {
        var item = Inbox.Item(id: "notification-1", app: "Slack", fingerprint: "f", title: "Yuki", subtitle: "#general", body: "明日の会議は10時からです。", deliveredAt: Date())
        item.translation = NotificationTranslation(sourceLanguage: "ja", targetLanguage: "en", subtitle: "#general", body: "Tomorrow's meeting starts at 10.", translatedAt: Date(), quality: .fast)
        XCTAssertEqual(item.shownTitle, "Yuki")
        XCTAssertEqual(item.shownBody, "Tomorrow's meeting starts at 10.")
        XCTAssertEqual(item.body, "明日の会議は10時からです。")
        XCTAssertEqual(item.compactLine, "#general · Tomorrow's meeting starts at 10.")
        XCTAssertTrue(item.matches("meeting"))
        XCTAssertTrue(item.matches("会議"))
    }
}

/// Notification Center gives a cleared notification's ID to a later one. A Japanese
/// email that got one wasn't translated: its ID had been tried already (2026-12-28).
@MainActor
final class ReusedIDTranslationTests: XCTestCase {
    private let suite = "ReusedIDTranslationTests.\(UUID().uuidString)"
    private lazy var inbox = Inbox(defaults: UserDefaults(suiteName: suite)!, store: nil)
    private let translator = Translator()

    /// Holds a body in `held` until it's resumed; answers the rest at once.
    @MainActor
    private final class Translator {
        var held: String?
        private(set) var asked: [String] = []
        private(set) var waiting: CheckedContinuation<Void, Never>?

        func translate(_ body: String) async -> NotificationTranslation {
            asked.append(body)
            if body == held { await withCheckedContinuation { waiting = $0 } }
            return NotificationTranslation(sourceLanguage: "ja", targetLanguage: "en", body: "EN \(body)", translatedAt: .now)
        }
    }

    override func tearDown() async throws {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private func email(_ id: Int64, _ body: String, minutesAgo: Double) -> NotificationRecord {
        NotificationRecord(
            id: id, bundleIdentifier: "com.readdle.sparkdesktop", deliveredAt: Date(timeIntervalSinceNow: -minutesAgo * 60),
            title: "Travel", subtitle: nil, body: body, identifier: nil, userInfo: [:]
        )
    }

    private func translations() -> MacTranslations {
        var policy = TriagePolicy.standard
        policy.translateNotifications = true
        return MacTranslations(policy: { policy }, translator: { [translator] fields, _ in await translator.translate(fields.body) })
    }

    private func wait(for condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    private func translation(of body: String) -> String? {
        inbox.items.first { $0.body == body }?.translation?.body
    }

    func testANewNotificationUnderAReusedIDIsTranslated() async throws {
        let translations = translations()
        inbox.add(email(1, "first", minutesAgo: 30), as: .spark)
        translations.translate("notification-1", in: inbox)
        try await wait(for: { self.translation(of: "first") != nil })

        inbox.add(email(1, "second", minutesAgo: 1), as: .spark)
        translations.translate("notification-1", in: inbox)
        try await wait(for: { self.translation(of: "second") != nil })
        XCTAssertEqual(translation(of: "second"), "EN second")
        XCTAssertEqual(translation(of: "first"), "EN first")
    }

    func testALateTranslationGoesToTheNotificationItIsOf() async throws {
        translator.held = "first"
        let translations = translations()
        inbox.add(email(1, "first", minutesAgo: 30), as: .spark)
        translations.translate("notification-1", in: inbox)
        try await wait(for: { self.translator.waiting != nil })

        inbox.add(email(1, "second", minutesAgo: 1), as: .spark)
        translator.waiting?.resume()
        try await wait(for: { self.translation(of: "first") != nil })
        XCTAssertNil(translation(of: "second"))
    }

    func testTheSameNotificationIsTriedOnce() async throws {
        let translations = translations()
        inbox.add(email(1, "first", minutesAgo: 30), as: .spark)
        translations.translate("notification-1", in: inbox)
        translations.translate("notification-1", in: inbox)
        translations.translateRecent(in: inbox)
        try await wait(for: { self.translation(of: "first") != nil })
        XCTAssertEqual(translator.asked, ["first"])
    }
}
