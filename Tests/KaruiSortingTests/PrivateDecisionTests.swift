import XCTest
@testable import KaruiSorting

final class PrivateDecisionTests: XCTestCase {
    private func reply(choice: String, important: Double, neutral: Double, spam: Double) -> Data {
        let object: [String: Any] = ["model": "decision-large", "answers": [[
            "type": "choice", "name": "category", "choice": choice, "confidence": max(important, neutral, spam),
            "probabilities": [
                ["value": "Important", "probability": important],
                ["value": "Neutral", "probability": neutral],
                ["value": "Spam", "probability": spam],
            ],
        ]]]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    /// The same question Karui's server asks on the standard route, of the largest model.
    func testAsksTheOneQuestionOfTheLargeModel() throws {
        let body = PrivateDecision.body(prompt: "Classify one notification…")
        XCTAssertEqual(body["model"] as? String, "decision-large")
        XCTAssertEqual(body["input"] as? String, "Classify one notification…")
        let question = try XCTUnwrap((body["questions"] as? [[String: Any]])?.first)
        XCTAssertEqual(question["type"] as? String, "choice")
        XCTAssertEqual(question["name"] as? String, "category")
        XCTAssertEqual((question["choices"] as? [[String: String]])?.compactMap { $0["value"] }, ["Important", "Neutral", "Spam"])
        XCTAssertNil(body["providerOptions"])
        XCTAssertNotNil(PrivateDecision.bodyData(prompt: "x"))
    }

    /// The model's top answer misses about half of what's Important, so a
    /// notification it calls Neutral is Important from the threshold up.
    func testImportantFromTheThresholdUpWhateverTheTopAnswer() {
        XCTAssertEqual(PrivateDecision.read(reply(choice: "Neutral", important: 0.18, neutral: 0.80, spam: 0.02)), .decided(.notifyNow, probability: 0.18))
        XCTAssertEqual(PrivateDecision.read(reply(choice: "Neutral", important: 0.38, neutral: 0.62, spam: 0)), .decided(.notifyNow, probability: 0.38))
        XCTAssertEqual(PrivateDecision.read(reply(choice: "Important", important: 0.89, neutral: 0.11, spam: 0)), .decided(.notifyNow, probability: 0.89))
    }

    func testBelowTheThresholdTheLikelierOfNeutralAndSpam() {
        XCTAssertEqual(PrivateDecision.read(reply(choice: "Neutral", important: 0.17, neutral: 0.80, spam: 0.03)), .decided(.summary, probability: 0.80))
        XCTAssertEqual(PrivateDecision.read(reply(choice: "Spam", important: 0.01, neutral: 0.30, spam: 0.69)), .decided(.silence, probability: 0.69))
        // A tie is the gentler of the two.
        XCTAssertEqual(PrivateDecision.read(reply(choice: "Neutral", important: 0, neutral: 0.5, spam: 0.5)), .decided(.summary, probability: 0.5))
        // Another threshold, as the eval tries.
        XCTAssertEqual(PrivateDecision.read(reply(choice: "Neutral", important: 0.38, neutral: 0.62, spam: 0), importantThreshold: 0.5), .decided(.summary, probability: 0.62))
    }

    func testReadsARefusalAndAReplyItCannotRead() {
        let refusal = try! JSONSerialization.data(withJSONObject: ["answers": [["type": "refusal", "name": "category"]]])
        XCTAssertEqual(PrivateDecision.read(refusal), .refused)
        XCTAssertEqual(PrivateDecision.read(Data("{\"error\":\"daily-limit\"}".utf8)), .unreadable)
        XCTAssertEqual(PrivateDecision.read(Data([0, 1, 2, 250])), .unreadable)
        let stranger = try! JSONSerialization.data(withJSONObject: ["answers": [["type": "choice", "choice": "Urgent"]]])
        XCTAssertEqual(PrivateDecision.read(stranger), .unreadable)
    }

    func testAReplyWithoutProbabilitiesIsTakenAtItsChoice() {
        let bare = try! JSONSerialization.data(withJSONObject: ["answers": [["type": "choice", "choice": "Spam", "confidence": 0.7]]])
        XCTAssertEqual(PrivateDecision.read(bare), .decided(.silence, probability: 0.7))
    }

    func testReadsWhatCameBackThroughKaruisServer() {
        let answer = reply(choice: "Neutral", important: 0.38, neutral: 0.62, spam: 0)
        XCTAssertEqual(PrivateDecision.outcome(data: answer, status: 200, karuiError: nil, karuiResets: nil, seconds: 0.4), .decided(.notifyNow, probability: 0.38, seconds: 0.4))
        XCTAssertEqual(PrivateDecision.outcome(data: Data([1, 2, 3]), status: 200, karuiError: nil, karuiResets: nil, seconds: 0.4), .failed("unreadable answer"))

        let midnight = Date(timeIntervalSince1970: 1_796_428_800)
        XCTAssertEqual(PrivateDecision.outcome(data: Data(), status: 429, karuiError: "daily-limit", karuiResets: "2026-12-05T00:00:00.000Z", seconds: 0), .limited(until: midnight))
        XCTAssertEqual(PrivateDecision.outcome(data: Data(), status: 429, karuiError: "busy-today", karuiResets: nil, seconds: 0), .limited(until: nil))
        XCTAssertEqual(PrivateDecision.outcome(data: Data(), status: 401, karuiError: "expired", karuiResets: nil, seconds: 0), .turnedAway(revoked: false))
        XCTAssertEqual(PrivateDecision.outcome(data: Data(), status: 403, karuiError: "revoked", karuiResets: nil, seconds: 0), .turnedAway(revoked: true))
        XCTAssertEqual(PrivateDecision.outcome(data: Data(), status: 503, karuiError: "not-configured", karuiResets: nil, seconds: 0), .failed("HTTP 503 not-configured"))
    }

    /// An error status without Karui's header is Tinfoil's own: it must never turn
    /// Karui Cloud off or set the daily limit, as a refusal of the install would.
    func testTinfoilsOwnErrorsSayNothingAboutTheInstall() {
        for status in [401, 403, 429, 500] {
            XCTAssertEqual(PrivateDecision.outcome(data: Data("{\"error\":\"revoked\"}".utf8), status: status, karuiError: nil, karuiResets: nil, seconds: 0), .failed("HTTP \(status)"))
        }
    }

    /// The route rides in the policy the iPhone already sends the Mac. A policy saved
    /// before it, or naming a route this build doesn't know, means the standard route,
    /// and the standard route isn't written, so everyone else's policy is unchanged.
    func testTheRouteTravelsInThePolicyAndDefaultsToStandard() throws {
        var policy = TriagePolicy.standard
        XCTAssertEqual(policy.karuiCloudRoute, .standard)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(policy)) as? [String: Any])
        XCTAssertNil(object["karuiCloudRoute"])
        XCTAssertEqual(try JSONDecoder().decode(TriagePolicy.self, from: JSONSerialization.data(withJSONObject: object)).karuiCloudRoute, .standard)

        policy.karuiCloudRoute = .private
        let data = try JSONEncoder().encode(policy)
        XCTAssertEqual(try JSONDecoder().decode(TriagePolicy.self, from: data).karuiCloudRoute, .private)

        object["karuiCloudRoute"] = "somewhere-new"
        XCTAssertEqual(try JSONDecoder().decode(TriagePolicy.self, from: JSONSerialization.data(withJSONObject: object)).karuiCloudRoute, .standard)
    }
}
