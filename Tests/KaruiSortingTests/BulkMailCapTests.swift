import XCTest
@testable import KaruiSorting

final class BulkMailCapTests: XCTestCase {
    private let email = NotificationInput(
        source: "Spark",
        title: "Riverside University Athletics - Sam Coach",
        body: "Riverside University Athletics\nAlex, We are always interested in learning more about the athletes we are evaluating.",
        sender: "Riverside University Athletics - Sam Coach"
    )

    private func important(by engine: ClassificationEngine) -> TriageResult {
        var result = TriageResult(
            category: .notifyNow, confidence: 0.8, reason: "It looked like something that needs you now.",
            engine: engine, engineDetail: "Yes/no sort: yes.", interest: 4
        )
        result.tags = ["recruiting"]
        result.modelDuration = 0.5
        return result
    }

    private func capped(_ result: TriageResult, policy: TriagePolicy = .standard, notification: NotificationInput? = nil, known: Bool = false) -> TriageResult {
        BulkMailCap.applying(
            to: result, for: notification ?? email, policy: policy, isKnownCorrespondent: known,
            locale: Locale(identifier: "en_US")
        )
    }

    /// Whichever model called it Important, it comes down to Neutral and says why.
    func testAModelsImportantIsLoweredToNeutral() {
        for engine in [ClassificationEngine.onDeviceModel, .privateCloudCompute, .karuiCloud] {
            let result = capped(important(by: engine))
            XCTAssertEqual(result.category, .summary, engine.rawValue)
            XCTAssertEqual(result.reason, "Bulk mail from a new sender.")
            XCTAssertEqual(result.engine, engine)
            XCTAssertEqual(result.engineDetail, "Yes/no sort: yes.")
            XCTAssertEqual(result.interest, 4)
            XCTAssertEqual(result.tags, ["recruiting"])
            XCTAssertEqual(result.modelDuration, 0.5)
        }
    }

    /// Rules and the person's own correction decided on something other than how the
    /// email read, so they stand.
    func testRulesAndThePersonsCorrectionStand() {
        for engine in [ClassificationEngine.deterministicRules, .person, .unknown] {
            XCTAssertEqual(capped(important(by: engine)).category, .notifyNow, engine.rawValue)
        }
    }

    func testNeutralAndSpamAreLeftAsTheyAre() {
        for category in [TriageCategory.summary, .silence] {
            let result = TriageResult(category: category, confidence: 0.6, reason: "As sorted.", engine: .onDeviceModel)
            XCTAssertEqual(capped(result), result)
        }
    }

    func testSomethingExpectedStillAlerts() {
        var expected = important(by: .onDeviceModel)
        expected.expectedItemID = UUID()
        XCTAssertEqual(capped(expected).category, .notifyNow)
    }

    /// A saved result keeps only the detail an expected match wrote, not the item.
    func testAnExpectedMatchIsKnownByItsDetail() {
        var policy = TriagePolicy.standard
        let item = policy.addExpectedItem("the offer letter", lasting: .week)
        let english = Locale(identifier: "en_US")
        let matched = ExpectedItems.marking(important(by: .onDeviceModel), as: item!, locale: english)
        XCTAssertTrue(ExpectedItems.isMatchDetail(matched.engineDetail, locales: [english]))
        XCTAssertFalse(ExpectedItems.isMatchDetail("Yes/no sort: yes.", locales: [english]))
        XCTAssertFalse(ExpectedItems.isMatchDetail(nil, locales: [english]))
    }

    func testSomeoneThePersonHasWrittenToStillAlerts() {
        XCTAssertEqual(capped(important(by: .onDeviceModel), known: true).category, .notifyNow)
    }

    func testAVIPStillAlerts() {
        let vip = TriageResult(
            category: .notifyNow, confidence: 0.9, reason: "From a VIP.", engine: .onDeviceModel,
            resolvedVIPIdentityID: UUID(), resolvedVIPDisplayName: "Sam Coach"
        )
        XCTAssertEqual(capped(vip).category, .notifyNow)
    }

    func testAnUrgentTermStillAlerts() {
        var policy = TriagePolicy.standard
        policy.urgentKeywords = "athletes"
        XCTAssertEqual(capped(important(by: .onDeviceModel), policy: policy).category, .notifyNow)
    }

    func testAMentionOfThePersonStillAlerts() {
        var policy = TriagePolicy.standard
        policy.userNames = "Justin"
        let mention = NotificationInput(source: "Spark", title: "Project list", body: "@Justin can you look at this today?")
        XCTAssertEqual(capped(important(by: .onDeviceModel), policy: policy, notification: mention).category, .notifyNow)
    }

    func testAOneTimeCodeStillAlerts() {
        let code = NotificationInput(source: "Spark", title: "Your sign-in code", body: "Your verification code is 482913.")
        XCTAssertEqual(capped(important(by: .onDeviceModel), notification: code).category, .notifyNow)
    }
}
