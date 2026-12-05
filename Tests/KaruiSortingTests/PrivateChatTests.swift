import Foundation
import Testing
@testable import KaruiSorting

struct PrivateChatTests {
    @Test func asksDeepSeekWithoutReasoning() throws {
        let body = PrivateChat.body(prompt: "Is this it?")
        #expect(body["model"] as? String == "deepseek-v4-1-flash")
        #expect(body["reasoning_effort"] as? String == "none")
        #expect(body["temperature"] as? Int == 0)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [["role": "user", "content": "Is this it?"]])
        #expect(PrivateChat.bodyData(prompt: "Is this it?") != nil)
    }

    @Test func readsTheAnswerText() {
        let reply = #"{"choices":[{"message":{"role":"assistant","content":"  wake: yes\nreason: a missed call  "},"finish_reason":"stop"}]}"#
        #expect(PrivateChat.read(Data(reply.utf8)) == "wake: yes\nreason: a missed call")
    }

    @Test func refusesACutShortEmptyOrRefusedAnswer() {
        let cut = #"{"choices":[{"message":{"content":"wake: y"},"finish_reason":"length"}]}"#
        let empty = #"{"choices":[{"message":{"content":"  "},"finish_reason":"stop"}]}"#
        let refused = #"{"choices":[{"message":{"content":null,"refusal":"No."},"finish_reason":"stop"}]}"#
        #expect(PrivateChat.read(Data(cut.utf8)) == nil)
        #expect(PrivateChat.read(Data(empty.utf8)) == nil)
        #expect(PrivateChat.read(Data(refused.utf8)) == nil)
        #expect(PrivateChat.read(Data("not json".utf8)) == nil)
    }

    @Test func readsKaruisOwnRefusalsLikeTheDecisionsRoute() {
        let ok = #"{"choices":[{"message":{"content":"yes"},"finish_reason":"stop"}]}"#
        #expect(PrivateChat.outcome(data: Data(ok.utf8), status: 200, karuiError: nil, karuiResets: nil, seconds: 1)
            == .answered("yes", seconds: 1))
        let limited = PrivateChat.outcome(data: Data(), status: 429, karuiError: "daily-limit",
                                          karuiResets: "2026-12-06T00:00:00.000Z", seconds: 0)
        #expect(limited == .limited(until: ISO8601DateFormatter().date(from: "2026-12-06T00:00:00Z")))
        #expect(PrivateChat.outcome(data: Data(), status: 403, karuiError: "revoked", karuiResets: nil, seconds: 0)
            == .turnedAway(revoked: true))
        // Tinfoil's own 429 carries no Karui-Error, and isn't the install's limit.
        #expect(PrivateChat.outcome(data: Data(), status: 429, karuiError: nil, karuiResets: nil, seconds: 0)
            == .failed("HTTP 429"))
    }
}
