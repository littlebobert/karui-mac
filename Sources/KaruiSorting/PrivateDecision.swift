import Foundation

/// Karui Cloud's private route: what's asked of the decision model that Tinfoil runs
/// inside an enclave, and how its answer is read. The apps seal this request to the
/// enclave themselves (`KaruiPrivateCloud`), so Karui's server only passes it along
/// and the question, which the server adds on the standard route, is written here.
public enum PrivateDecision {
    /// The largest of Tinfoil's decision models, and the only one that matched the
    /// standard route's on the author's graded notifications (KN006).
    public static let model = "decision-large"

    /// A notification is Important when the model gives that at least this
    /// probability. Its top answer alone misses about half of what's Important; from
    /// about 0.15 to 0.20 it catches as many as the standard route's model does, at as
    /// many false alarms.
    public static let importantThreshold = 0.18

    static let choices: [(value: String, description: String, category: TriageCategory)] = [
        ("Important", "Alert the person now.", .notifyNow),
        ("Neutral", "Keep it for the summary.", .summary),
        ("Spam", "Silence it.", .silence),
    ]

    /// The request: the prompt Private Cloud Compute gets, and one question. The same
    /// question, word for word, as Karui's server asks on the standard route.
    public static func body(prompt: String, model: String = model) -> [String: Any] {
        [
            "model": model,
            "input": prompt,
            "questions": [[
                "type": "choice",
                "name": "category",
                "instructions": "Following the instructions in the input, which category does this notification belong in?",
                "choices": choices.map { ["value": $0.value, "description": $0.description] },
            ]],
        ]
    }

    public static func bodyData(prompt: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: body(prompt: prompt))
    }

    public enum Reading: Equatable, Sendable {
        /// The category, and the probability the model gave it.
        case decided(TriageCategory, probability: Double)
        case refused
        case unreadable
    }

    /// Reads a reply. Important at `importantThreshold` or more; otherwise the
    /// likelier of Neutral and Spam. A reply with no probabilities is taken at its
    /// choice.
    public static func read(_ data: Data, importantThreshold: Double = importantThreshold) -> Reading {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answer = (object["answers"] as? [[String: Any]])?.first else { return .unreadable }
        if answer["type"] as? String == "refusal" { return .refused }
        guard let choice = answer["choice"] as? String,
              let chosen = choices.first(where: { $0.value == choice }) else { return .unreadable }
        var probabilities: [String: Double] = [:]
        for entry in answer["probabilities"] as? [[String: Any]] ?? [] {
            guard let value = entry["value"] as? String,
                  let probability = (entry["probability"] as? NSNumber)?.doubleValue else { continue }
            probabilities[value] = probability
        }
        guard !probabilities.isEmpty else {
            return .decided(chosen.category, probability: (answer["confidence"] as? NSNumber)?.doubleValue ?? 0)
        }
        let decision = decision(probabilities: probabilities, importantThreshold: importantThreshold)
        return .decided(decision.category, probability: decision.probability)
    }

    /// The rule on its own, for the eval: the category and the probability the model
    /// gave it. A category the reply left out counts as 0.
    public static func decision(
        probabilities: [String: Double],
        importantThreshold: Double = importantThreshold
    ) -> (category: TriageCategory, probability: Double) {
        let important = probabilities["Important"] ?? 0
        let neutral = probabilities["Neutral"] ?? 0
        let spam = probabilities["Spam"] ?? 0
        if important >= importantThreshold { return (.notifyNow, important) }
        return spam > neutral ? (.silence, spam) : (.summary, neutral)
    }

    /// How one ask over the private route ended.
    public enum Outcome: Equatable, Sendable {
        case decided(TriageCategory, probability: Double, seconds: Double)
        /// The model declined to answer about this notification.
        case refused
        /// Today's allowance is used up, the install's or everyone's.
        case limited(until: Date?)
        /// Karui's server didn't accept the credential.
        case turnedAway(revoked: Bool)
        case failed(String)
    }

    /// Reads what came back through Karui's server. `karuiError` and `karuiResets`
    /// are its `Karui-Error` and `Karui-Resets` headers, which only its own refusals
    /// carry: an error status without them is Tinfoil's, and says nothing about the
    /// install's credential.
    public static func outcome(data: Data, status: Int, karuiError: String?, karuiResets: String?, seconds: Double) -> Outcome {
        if status == 200 {
            switch read(data) {
            case .decided(let category, let probability): return .decided(category, probability: probability, seconds: seconds)
            case .refused: return .refused
            case .unreadable: return .failed("unreadable answer")
            }
        }
        guard let karuiError else { return .failed("HTTP \(status)") }
        if status == 429, karuiError == "daily-limit" || karuiError == "busy-today" {
            return .limited(until: karuiResets.flatMap(date(fromISO:)))
        }
        if status == 401 || status == 403 { return .turnedAway(revoked: karuiError == "revoked") }
        return .failed("HTTP \(status) \(karuiError)")
    }

    private static func date(fromISO text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// The category's name as the decision models write it.
    public static func name(of category: TriageCategory) -> String? {
        choices.first { $0.category == category }?.value
    }
}
