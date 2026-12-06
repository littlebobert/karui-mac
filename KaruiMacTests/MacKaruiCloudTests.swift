import KaruiSorting
import XCTest
@testable import KaruiMac

final class MacKaruiCloudTests: XCTestCase {
    private let notification = NotificationInput.fromMac(
        app: "Mail", title: "Vercel", subtitle: "Your deployment failed", body: "The build for karui-backend failed.", receivedAt: Date()
    )

    /// The backend's reply, read as the iPhone reads it.
    func testReadsTheBackendsReply() {
        let decided = MacKaruiCloud.outcome(
            from: Data(#"{"category":"Important","probabilities":{"Important":0.82,"Neutral":0.15,"Spam":0.03}}"#.utf8),
            status: 200, seconds: 0.6
        )
        XCTAssertEqual(decided, .decided(.init(category: .notifyNow, probability: 0.82), seconds: 0.6))
        XCTAssertEqual(MacKaruiCloud.outcome(from: Data(#"{"refused":true}"#.utf8), status: 200, seconds: 1), .refused)
        guard case .failed = MacKaruiCloud.outcome(from: Data(#"{"error":"revoked"}"#.utf8), status: 403, seconds: 1) else {
            return XCTFail("a revoked invite isn't an answer")
        }
        guard case .failed = MacKaruiCloud.outcome(from: Data(#"{"category":"Urgent"}"#.utf8), status: 200, seconds: 1) else {
            return XCTFail("an unknown category isn't an answer")
        }
    }

    /// Only what a model sorted goes, never what the rules decided or a silenced sender.
    func testAsksOnlyAboutWhatAModelSorted() {
        let policy = TriagePolicy.standard
        let model = TriageResult(category: .summary, confidence: 0.7, reason: "", engine: .onDeviceModel)
        XCTAssertTrue(MacKaruiCloud.shouldAsk(about: model, notification: notification, policy: policy))

        var fallback = TriageResult(category: .summary, confidence: 0.5, reason: "", engine: .deterministicRules)
        fallback.isModelFallback = true
        XCTAssertTrue(MacKaruiCloud.shouldAsk(about: fallback, notification: notification, policy: policy))

        let rule = TriageResult(category: .notifyNow, confidence: 1, reason: "", engine: .deterministicRules)
        XCTAssertFalse(MacKaruiCloud.shouldAsk(about: rule, notification: notification, policy: policy))

        var silenced = policy
        silenced.addSilencedSender("Vercel", in: "Mail")
        XCTAssertFalse(MacKaruiCloud.shouldAsk(about: model, notification: notification, policy: silenced))
    }

    /// Agreeing keeps the on-device reason; disagreeing says what the cloud decided.
    func testTheCloudsCategoryOverTheOnDeviceAnswer() {
        let policy = TriagePolicy.standard
        let onDevice = TriageResult(category: .summary, confidence: 0.7, reason: "A build notice.", engine: .onDeviceModel)

        let agreeing = MacKaruiCloud.result(
            applying: .init(category: .summary, probability: 0.9), seconds: 0.5,
            to: onDevice, notification: notification, policy: policy, environment: .mac
        )
        XCTAssertEqual(agreeing.engine, .karuiCloud)
        XCTAssertEqual(agreeing.category, .summary)
        XCTAssertEqual(agreeing.reason, "A build notice.")
        XCTAssertEqual(agreeing.modelDuration, 0.5)

        let disagreeing = MacKaruiCloud.result(
            applying: .init(category: .notifyNow, probability: 0.82), seconds: 0.5,
            to: onDevice, notification: notification, policy: policy, environment: .mac
        )
        XCTAssertEqual(disagreeing.engine, .karuiCloud)
        XCTAssertEqual(disagreeing.category, .notifyNow)
        XCTAssertTrue(disagreeing.reason.contains("82"), disagreeing.reason)
    }

    /// The route is the iPhone's policy's. On the private route a failure leaves the
    /// on-device answer: the notification never goes the standard way instead.
    func testThePrivateRouteNeverFallsBackToTheStandardOne() async {
        let onDevice = TriageResult(category: .summary, confidence: 0.7, reason: "A build notice.", engine: .onDeviceModel)
        let asked = Asked()
        var policy = TriagePolicy.standard

        let standard = await MacKaruiCloud.sort(
            notification, classifierResult: onDevice, policy: policy, invite: "k2.token", environment: .mac,
            standard: { _, _ in await asked.note("standard"); return .decided(.init(category: .notifyNow, probability: 0.9), seconds: 0.2) },
            private: { _, _ in await asked.note("private"); return .failed("unused") }
        )
        XCTAssertEqual(standard?.engineDetail, "Sorted by Karui Cloud, asked by Karui for Mac.")

        policy.karuiCloudRoute = .private
        let answered = await MacKaruiCloud.sort(
            notification, classifierResult: onDevice, policy: policy, invite: "k2.token", environment: .mac,
            standard: { _, _ in await asked.note("standard"); return .failed("unused") },
            private: { prompt, invite in
                await asked.note("private \(invite) \(prompt.contains("Notification:"))")
                return .decided(.notifyNow, probability: 0.38, seconds: 0.4)
            }
        )
        XCTAssertEqual(answered?.category, .notifyNow)
        XCTAssertEqual(answered?.engine, .karuiCloud)
        XCTAssertEqual(answered?.engineDetail, "Sorted by Karui Cloud (private route), asked by Karui for Mac.")

        for failure in [PrivateDecision.Outcome.failed("timed out"), .limited(until: nil), .turnedAway(revoked: false), .refused] {
            let unanswered = await MacKaruiCloud.sort(
                notification, classifierResult: onDevice, policy: policy, invite: "k2.token", environment: .mac,
                standard: { _, _ in await asked.note("standard"); return .decided(.init(category: .notifyNow, probability: 0.9), seconds: 0.2) },
                private: { _, _ in await asked.note("private"); return failure }
            )
            XCTAssertNil(unanswered)
        }
        let all = await asked.all
        XCTAssertEqual(all, ["standard", "private k2.token true", "private", "private", "private", "private"])
    }
}

private actor Asked {
    private(set) var all: [String] = []
    func note(_ what: String) { all.append(what) }

    /// Karui Private Cloud's yes that a notification is something expected stands
    /// only when a second, short question about the item and the notification agrees.
    func testAnExpectedItemIsConfirmedBeforeItMatches() async throws {
        var expectingPolicy = TriagePolicy.standard
        expectingPolicy.karuiCloudRoute = .private
        let item = try XCTUnwrap(expectingPolicy.addExpectedItem("a reply on my Reddit post in r/Shortcuts", lasting: .untilArrival))
        let policy = expectingPolicy
        let comment = NotificationInput.fromMac(
            app: "Reddit", title: "Apple_Employees:", subtitle: nil, body: "Well that didn’t last long.", receivedAt: Date()
        )
        let sorted = TriageResult(category: .summary, confidence: 0.9, reason: "A comment.", engine: .karuiCloud)
        let yes = "Category: Neutral\nExpected: \(item.number)\nConfidence: 0.6\nInterest: 3\nReason: A Reddit comment, not a direct reply to the user's post."
        final class Asked: @unchecked Sendable { var prompts: [String] = [] }
        func expecting(confirmation: PrivateChat.Outcome) async -> (TriageResult?, [String]) {
            let asked = Asked()
            let result = await MacKaruiCloud.expecting(
                comment, current: sorted, policy: policy, invite: "invite", environment: .mac,
                chat: { prompt, _ in
                    asked.prompts.append(prompt)
                    return asked.prompts.count == 1 ? .answered(yes, seconds: 1) : confirmation
                }
            )
            return (result, asked.prompts)
        }

        let (no, prompts) = await expecting(confirmation: .answered("reason: A comment in another subreddit.\nanswer: no", seconds: 0.7))
        XCTAssertNil(no, "the second question says no: nothing matches")
        XCTAssertEqual(prompts.count, 2)
        XCTAssertTrue(prompts[1].contains("The person is waiting for: a reply on my Reddit post in r/Shortcuts"))
        XCTAssertFalse(prompts[1].contains("Category"), "the item and the notification alone")

        let (unanswered, _) = await expecting(confirmation: .failed("timed out"))
        XCTAssertNil(unanswered, "unconfirmed isn't a match")
        let (unreadable, _) = await expecting(confirmation: .answered("Maybe.", seconds: 0.7))
        XCTAssertNil(unreadable)

        let (confirmed, _) = await expecting(confirmation: .answered("**Reason:** A reply to the post.\n**Answer:** Yes", seconds: 0.7))
        XCTAssertEqual(confirmed?.expectedItemID, item.id)
        XCTAssertEqual(confirmed?.category, .notifyNow)
        XCTAssertEqual(confirmed?.modelDuration, 1.7)
    }
}
