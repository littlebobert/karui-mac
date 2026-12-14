import Foundation

/// An Important alert read aloud in full by a voice on Tinfoil, when Karui Private
/// Cloud is on and the person asks for it. The iPhone seals the text to the enclave
/// itself (`KaruiPrivateCloud`) and the audio comes back sealed, so Karui's server
/// only passes both along.
public enum PrivateSpeech {
    public struct Voice: Equatable, Sendable {
        public let model: String
        public let name: String

        public init(model: String, name: String) {
            self.model = model
            self.name = name
        }
    }

    /// Justin's picks from all 29 (listening page, 2026-12-15). Voxtral has no Japanese.
    public static let neutralMale = Voice(model: "voxtral-tts", name: "neutral_male")
    public static let casualFemale = Voice(model: "voxtral-tts", name: "casual_female")
    public static let onoAnna = Voice(model: "qwen3-tts", name: "ono_anna")

    /// MP3: twenty seconds is about 150 KB, a seventh of the uncompressed audio, and
    /// an alert often goes out over cellular.
    public static func body(text: String, voice: Voice) -> [String: Any] {
        ["model": voice.model, "voice": voice.name, "input": text, "response_format": "mp3"]
    }

    public static func bodyData(text: String, voice: Voice) -> Data? {
        try? JSONSerialization.data(withJSONObject: body(text: text, voice: voice))
    }

    /// Whether these bytes are MP3 audio: an ID3 tag, or a frame's sync bits. An error
    /// sent with a 200 is never taken for a voice.
    public static func isAudio(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(3))
        guard head.count == 3 else { return false }
        return head == [0x49, 0x44, 0x33] || (head[0] == 0xFF && head[1] & 0xE0 == 0xE0)
    }

    public enum Outcome: Equatable, Sendable {
        /// MP3 audio.
        case spoken(Data, seconds: Double)
        /// Today's allowance is used up, the install's or everyone's.
        case limited(until: Date?)
        /// Karui's server didn't accept the credential.
        case turnedAway(revoked: Bool)
        case failed(String)
    }

    /// Reads what came back through Karui's server; its own refusals carry
    /// `Karui-Error` and `Karui-Resets`, as on the decisions route.
    public static func outcome(data: Data, status: Int, karuiError: String?, karuiResets: String?, seconds: Double) -> Outcome {
        if status == 200 {
            return isAudio(data) ? .spoken(data, seconds: seconds) : .failed("not audio")
        }
        switch PrivateDecision.outcome(data: data, status: status, karuiError: karuiError, karuiResets: karuiResets, seconds: seconds) {
        case .limited(let until): return .limited(until: until)
        case .turnedAway(let revoked): return .turnedAway(revoked: revoked)
        case .failed(let reason): return .failed(reason)
        case .decided, .refused: return .failed("HTTP \(status)")
        }
    }
}
