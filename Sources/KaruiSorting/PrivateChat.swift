import Foundation

/// The questions Karui asks a chat model on Tinfoil when Karui Private Cloud is on:
/// whether a notification is something the person is expecting, whether it's worth
/// waking them for, and whether it holds a deadline. The prompts are the ones Private
/// Cloud Compute gets; the apps seal the request to the enclave themselves
/// (`KaruiPrivateCloud`), so Karui's server only passes it along.
public enum PrivateChat {
    /// DeepSeek V4.1 Flash with no reasoning: on Karui's own prompts it answered
    /// in about a second, where any reasoning took three to twelve (eval, 2026-12-05).
    public static let model = "deepseek-v4-1-flash"
    public static let reasoningEffort = "none"
    /// Room for the longest answer these prompts ask for (a deadline's fields and a
    /// reason); a reply cut short is read as unreadable rather than half-read.
    public static let maxTokens = 400

    public static func body(prompt: String, model: String = model) -> [String: Any] {
        [
            "model": model,
            "messages": [["role": "user", "content": prompt]],
            "temperature": 0,
            "reasoning_effort": reasoningEffort,
            "max_tokens": maxTokens,
        ]
    }

    public static func bodyData(prompt: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: body(prompt: prompt))
    }

    /// The answer's text, from an OpenAI-style chat completion. Nil for anything else,
    /// a refusal, an empty answer, or one cut short by `maxTokens`.
    public static func read(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (object["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any] else { return nil }
        if choice["finish_reason"] as? String == "length" { return nil }
        if let refusal = message["refusal"] as? String, !refusal.isEmpty { return nil }
        guard let content = message["content"] as? String else { return nil }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// How one chat over the private route ended.
    public enum Outcome: Equatable, Sendable {
        case answered(String, seconds: Double)
        /// Today's allowance is used up, the install's or everyone's.
        case limited(until: Date?)
        /// Karui's server didn't accept the credential.
        case turnedAway(revoked: Bool)
        case failed(String)

        public var answer: String? {
            if case .answered(let text, _) = self { return text }
            return nil
        }
    }

    /// Reads what came back through Karui's server; its own refusals carry
    /// `Karui-Error` and `Karui-Resets`, as on the decisions route.
    public static func outcome(data: Data, status: Int, karuiError: String?, karuiResets: String?, seconds: Double) -> Outcome {
        if status == 200 {
            guard let text = read(data) else { return .failed("unreadable answer") }
            return .answered(text, seconds: seconds)
        }
        switch PrivateDecision.outcome(data: data, status: status, karuiError: karuiError, karuiResets: karuiResets, seconds: seconds) {
        case .limited(let until): return .limited(until: until)
        case .turnedAway(let revoked): return .turnedAway(revoked: revoked)
        case .failed(let reason): return .failed(reason)
        case .decided, .refused: return .failed("HTTP \(status)")
        }
    }
}
