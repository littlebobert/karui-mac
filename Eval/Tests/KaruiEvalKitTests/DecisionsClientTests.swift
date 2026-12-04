import Foundation
import KaruiSorting
import XCTest
@testable import KaruiEvalKit

/// The Decisions API answers with a choice and probabilities, not text; they're
/// written back as answer lines the Second Opinion parser reads.
final class DecisionsClientTests: XCTestCase {
    func testAChoiceBecomesAnswerLinesWithItsProbabilities() throws {
        let reply = Data("""
        {"answers":[{"type":"choice","name":"category","choice":"Important","confidence":0.82,
          "probabilities":[{"value":"Important","probability":0.88},{"value":"Neutral","probability":0.12},{"value":"Spam","probability":0}]}],
         "model":"gpt-6-luna"}
        """.utf8)
        let answer = try XCTUnwrap(DecisionsClient.answer(from: reply))
        XCTAssertEqual(answer, "Category: Important\nConfidence: 0.820\nProbabilities: Important=0.8800 Neutral=0.1200 Spam=0.0000")
        XCTAssertEqual(SecondOpinionPrompt.parse(answer: answer)?.category, .notifyNow)
    }

    func testARefusalIsKeptAsANote() {
        let reply = Data(#"{"answers":[{"type":"refusal","name":"category"}]}"#.utf8)
        XCTAssertEqual(DecisionsClient.answer(from: reply), "[Decisions declined]")
    }

    func testOnlyTheGatewayAsksForZeroRetention() {
        let gateway = DecisionsClient.body(model: "openai/gpt-6-luna-decisions", prompt: "p", zeroRetention: true)
        XCTAssertEqual((gateway["providerOptions"] as? [String: [String: Bool]])?["gateway"]?["zeroDataRetention"], true)
        XCTAssertNil(DecisionsClient.body(model: "gpt-6-luna", prompt: "p", zeroRetention: false)["providerOptions"])
        let question = (gateway["questions"] as? [[String: Any]])?.first
        XCTAssertEqual((question?["choices"] as? [[String: String]])?.map { $0["value"] }, ["Important", "Neutral", "Spam"])
    }

    func testTinfoilServesItsOwnDecisionModels() {
        let client = DecisionsClient(provider: .tinfoil)
        XCTAssertEqual(client.model, "decision-medium")
        XCTAssertEqual(client.via, "Tinfoil")
        XCTAssertEqual(Backend.decisions(DecisionsClient(model: "decision-large", provider: .tinfoil)).cacheNamespace, "decisions:decision-large")
    }

    func testATinfoilChatReplyIsReadWithoutItsReasoning() {
        let reply = Data(#"{"choices":[{"message":{"role":"assistant","reasoning_content":"thinking","content":"Category: Spam\nConfidence: 0.9\nReason: An ad."}}]}"#.utf8)
        XCTAssertEqual(TinfoilClient.answer(from: reply), "Category: Spam\nConfidence: 0.9\nReason: An ad.")
        XCTAssertNil(TinfoilClient.answer(from: Data(#"{"choices":[{"message":{"content":""}}]}"#.utf8)))
        XCTAssertNil(TinfoilClient.body(model: "gpt-oss-120b", prompt: "p", effort: nil)["reasoning_effort"])
        XCTAssertEqual(TinfoilClient.body(model: "gpt-oss-120b", prompt: "p", effort: "low")["reasoning_effort"] as? String, "low")
        XCTAssertEqual(Backend.tinfoil(TinfoilClient(model: "gpt-oss-120b")).cacheNamespace, "tinfoil:gpt-oss-120b:default")
    }

    /// With a threshold the eval decides as Karui's private route does: Important
    /// from that probability up, whatever the model's top answer.
    func testAThresholdDecidesAsThePrivateRouteDoes() throws {
        let reply = try JSONSerialization.data(withJSONObject: ["answers": [[
            "type": "choice", "choice": "Neutral", "confidence": 0.62,
            "probabilities": [["value": "Important", "probability": 0.37], ["value": "Neutral", "probability": 0.62], ["value": "Spam", "probability": 0.01]],
        ]]])
        XCTAssertEqual(DecisionsClient.answer(from: reply)?.split(separator: "\n").first, "Category: Neutral")
        XCTAssertEqual(DecisionsClient.answer(from: reply, importantThreshold: 0.18)?.split(separator: "\n").first, "Category: Important")
        XCTAssertEqual(DecisionsClient.answer(from: reply, importantThreshold: 0.5)?.split(separator: "\n").first, "Category: Neutral")
        let client = DecisionsClient(model: "decision-large", provider: .tinfoil, importantThreshold: 0.18)
        XCTAssertEqual(Backend.decisions(client).cacheNamespace, "decisions:decision-large:important-from-0.18")
        XCTAssertEqual(Backend.decisions(DecisionsClient(model: "decision-large", provider: .tinfoil)).cacheNamespace, "decisions:decision-large")
    }
}
