import Foundation
import Testing
@testable import KaruiSorting

struct PrivateSpeechTests {
    @Test func asksForMP3InTheChosenVoice() {
        let body = PrivateSpeech.body(text: "Hi.", voice: PrivateSpeech.neutralMale) as? [String: String]
        #expect(body == ["model": "voxtral-tts", "voice": "neutral_male", "input": "Hi.", "response_format": "mp3"])
        #expect(PrivateSpeech.onoAnna.model == "qwen3-tts")
    }

    @Test func takesOnlyAudioForAVoice() {
        let tagged = Data([0x49, 0x44, 0x33, 4]), frame = Data([0xFF, 0xF3, 0x84, 0])
        #expect(PrivateSpeech.outcome(data: tagged, status: 200, karuiError: nil, karuiResets: nil, seconds: 1) == .spoken(tagged, seconds: 1))
        #expect(PrivateSpeech.outcome(data: frame, status: 200, karuiError: nil, karuiResets: nil, seconds: 1) == .spoken(frame, seconds: 1))
        for other in [Data(), Data(#"{"error":"x"}"#.utf8)] {
            #expect(PrivateSpeech.outcome(data: other, status: 200, karuiError: nil, karuiResets: nil, seconds: 1) == .failed("not audio"))
        }
    }

    @Test func readsKaruisOwnRefusalsLikeTheDecisionsRoute() {
        #expect(PrivateSpeech.outcome(data: Data(), status: 429, karuiError: "daily-limit", karuiResets: "2026-12-16T00:00:00.000Z", seconds: 0)
            == .limited(until: ISO8601DateFormatter().date(from: "2026-12-16T00:00:00Z")))
        #expect(PrivateSpeech.outcome(data: Data(), status: 403, karuiError: "revoked", karuiResets: nil, seconds: 0) == .turnedAway(revoked: true))
        #expect(PrivateSpeech.outcome(data: Data(), status: 429, karuiError: nil, karuiResets: nil, seconds: 0) == .failed("HTTP 429"))
    }
}
