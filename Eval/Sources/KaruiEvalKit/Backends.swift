import Foundation
import KaruiSorting
import FoundationModels

/// Where a prompt is sent. Private Cloud Compute is the one that counts; the others
/// stand in for it where Apple's limit makes it slow to ask, and are only worth
/// using once `agree` shows they answer as it does.
public enum Backend: Sendable {
    case pcc(ShortcutClient)
    case ollama(OllamaClient)
    case onDevice(OnDeviceClient)
    case claude(ClaudeClient)
    case openAI(OpenAIClient)
    case decisions(DecisionsClient)
    case tinfoil(TinfoilClient)
    /// Answers from outside the tool, such as from Claude, brought in with
    /// `import-answers`; never asked from here.
    case external(String)

    public var name: String {
        switch self {
        case .pcc(let client): "Private Cloud Compute (Shortcut “\(client.name)”)"
        case .ollama(let client): "Ollama \(client.model)"
        case .onDevice: "Apple’s on-device model"
        case .claude(let client): "Claude API \(client.model), effort \(client.effort)"
        case .openAI(let client): "OpenAI API \(client.model), effort \(client.effort)"
        case .decisions(let client): "Decisions API \(client.model) via \(client.via)"
        case .tinfoil(let client): "Tinfoil \(client.model)" + (client.effort.map { ", effort \($0)" } ?? "")
        case .external(let name): name
        }
    }

    public var shortName: String {
        switch self {
        case .pcc: "PCC"
        case .ollama(let client): client.model
        case .onDevice: "on-device"
        case .claude(let client): client.model
        case .openAI(let client): client.model
        case .decisions(let client): client.model
        case .tinfoil(let client): client.model
        case .external(let name): name
        }
    }

    /// Kept apart in the cache: nil for Private Cloud Compute, whose answers were
    /// cached before there were other backends. The on-device model comes with the
    /// OS, so its answers are kept by OS version.
    public var cacheNamespace: String? {
        switch self {
        case .pcc: nil
        case .ollama(let client): "ollama:\(client.model)"
        case .onDevice: "on-device:\(ProcessInfo.processInfo.operatingSystemVersionString)"
        case .claude(let client): "claude:\(client.model):\(client.effort)"
        case .openAI(let client): "openai:\(client.model):\(client.effort)"
        case .decisions(let client): "decisions:\(client.model)" + (client.importantThreshold.map { ":important-from-\($0)" } ?? "")
        case .tinfoil(let client): "tinfoil:\(client.model):\(client.effort ?? "default")"
        case .external(let name): "external:\(name)"
        }
    }

    public func check() throws {
        switch self {
        case .pcc(let client):
            guard client.isInstalled() else {
                throw EvalError("There's no Shortcut named “\(client.name)”. Karui for Mac's Settings can add it, or pass --shortcut.")
            }
        case .ollama(let client): try client.check()
        case .onDevice(let client): try client.check()
        case .claude(let client): try client.check()
        case .openAI(let client): try client.check()
        case .decisions(let client): try client.check()
        case .tinfoil(let client): try client.check()
        case .external: return
        }
    }

    public func ask(_ prompt: String) -> (answer: String, seconds: Double)? {
        switch self {
        case .pcc(let client): client.ask(prompt)
        case .ollama(let client): client.ask(prompt)
        case .onDevice(let client): client.ask(prompt)
        case .claude(let client): client.ask(prompt)
        case .openAI(let client): client.ask(prompt)
        case .decisions(let client): client.ask(prompt)
        case .tinfoil(let client): client.ask(prompt)
        case .external: nil
        }
    }
}

/// A model run by Ollama on this Mac, sent the prompt as it is.
public struct OllamaClient: Sendable {
    public let model: String
    public let host: URL
    public let deadline: TimeInterval

    public init(model: String, host: URL = URL(string: "http://localhost:11434")!, deadline: TimeInterval = 300) {
        self.model = model
        self.host = host
        self.deadline = deadline
    }

    public func check() throws {
        guard let data = Self.send(URLRequest(url: host.appending(path: "api/tags")), deadline: 5) else {
            throw EvalError("Ollama isn't answering at \(host.absoluteString). Start it with `ollama serve`.")
        }
        struct Tags: Decodable { struct Model: Decodable { let name: String }; let models: [Model] }
        let names = (try? JSONDecoder().decode(Tags.self, from: data))?.models.map(\.name) ?? []
        guard names.contains(model) || names.contains("\(model):latest") else {
            throw EvalError("Ollama doesn't have \(model). Installed: \(names.joined(separator: ", ")). `ollama pull \(model)` adds it.")
        }
    }

    public func ask(_ prompt: String) -> (answer: String, seconds: Double)? {
        var request = URLRequest(url: host.appending(path: "api/generate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // No thinking out loud first: Qwen 3.5 spent 2,000 tokens and a minute on a one-word
        // answer, which Karui's sort can't afford.
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "prompt": prompt, "stream": false, "think": false])
        let start = Date()
        struct Reply: Decodable { let response: String }
        guard let data = Self.send(request, deadline: deadline),
              let reply = try? JSONDecoder().decode(Reply.self, from: data),
              !reply.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (reply.response, Date().timeIntervalSince(start))
    }

    private static func send(_ request: URLRequest, deadline: TimeInterval) -> Data? {
        var request = request
        request.timeoutInterval = deadline
        let box = ResultBox<Data?>(nil)
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { box.value = data }
            done.signal()
        }.resume()
        done.wait()
        return box.value
    }
}

/// Apple's on-device model on this Mac, sent the Second Opinion prompt as one
/// message with no instructions of its own: the same text Private Cloud Compute
/// gets. (Karui's own on-device sort is something else, its instructions as the
/// session's with structured output.)
public struct OnDeviceClient: Sendable {
    public init() {}

    public func check() throws {
        switch SystemLanguageModel.default.availability {
        case .available: return
        case .unavailable(let reason): throw EvalError("Apple’s on-device model isn't available on this Mac: \(reason).")
        }
    }

    /// The answer, or for a refusal or a prompt too long, a note saying so that's
    /// kept as an unreadable answer: asking again would get the same. Nil only for
    /// what may pass, such as the model's own rate limit.
    public func ask(_ prompt: String) -> (answer: String, seconds: Double)? {
        let box = ResultBox<(answer: String, seconds: Double)?>(nil)
        let done = DispatchSemaphore(value: 0)
        let start = Date()
        // Detached: the caller blocks the main thread until this is done.
        Task.detached {
            do {
                let response = try await LanguageModelSession().respond(to: prompt)
                box.value = (response.content, Date().timeIntervalSince(start))
            } catch let error as LanguageModelSession.GenerationError {
                switch error {
                case .rateLimited, .concurrentRequests, .assetsUnavailable: break
                default: box.value = ("[on-device model error: \(error)]", Date().timeIntervalSince(start))
                }
            } catch {}
            done.signal()
        }
        done.wait()
        return box.value
    }
}

/// Claude through the Messages API, sent the prompt as the one user message, with
/// your own credentials: `ANTHROPIC_API_KEY`, or an OAuth token in
/// `ANTHROPIC_AUTH_TOKEN`. There's no Swift SDK, so this is the API's plain HTTP.
public struct ClaudeClient: Sendable {
    public let model: String
    /// Thinking can't be turned off on current models, and sampling settings such as
    /// temperature are refused; effort is how much it thinks.
    public let effort: String
    public let deadline: TimeInterval

    public init(model: String = "claude-opus-5-5", effort: String = "medium", deadline: TimeInterval = 120) {
        self.model = model
        self.effort = effort
        self.deadline = deadline
    }

    private enum Credential {
        case apiKey(String)
        case oauthToken(String)
    }

    private var credential: Credential? {
        let environment = ProcessInfo.processInfo.environment
        if let key = environment["ANTHROPIC_API_KEY"], !key.isEmpty { return .apiKey(key) }
        if let token = environment["ANTHROPIC_AUTH_TOKEN"], !token.isEmpty { return .oauthToken(token) }
        return nil
    }

    public func check() throws {
        guard ["low", "medium", "high", "xhigh", "max"].contains(effort) else {
            throw EvalError("--effort is low, medium, high, xhigh, or max.")
        }
        guard credential != nil else {
            throw EvalError("No Claude credentials: export ANTHROPIC_API_KEY (from platform.claude.com) in the terminal that runs this.")
        }
    }

    /// The answer's text. A refusal is kept as a note, read as unreadable, since asking
    /// again would get the same; nil for what may pass (a rate limit, an overload, the
    /// network) and for a request the API turned down, whose reason is printed.
    public func ask(_ prompt: String) -> (answer: String, seconds: Double)? {
        guard let credential else { return nil }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = deadline
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        // A refusal is retried on the model the API picks for it, in the same call.
        var betas = ["server-side-fallback-2026-07-01"]
        switch credential {
        case .apiKey(let key): request.setValue(key, forHTTPHeaderField: "x-api-key")
        case .oauthToken(let token):
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            betas.append("oauth-2025-04-20")
        }
        request.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model,
            // Covers the thinking as well as the few answer lines.
            "max_tokens": 16000,
            "output_config": ["effort": effort],
            "fallbacks": "default",
            "messages": [["role": "user", "content": prompt]],
        ] as [String: Any])

        struct Reply: Decodable {
            struct Block: Decodable { let type: String; let text: String? }
            let model: String?
            let content: [Block]
            let stop_reason: String?
        }
        let start = Date()
        for attempt in 0..<3 {
            let box = ResultBox<(Data?, HTTPURLResponse?)>((nil, nil))
            let done = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: request) { data, response, _ in
                box.value = (data, response as? HTTPURLResponse)
                done.signal()
            }.resume()
            done.wait()
            let (data, response) = box.value
            guard let data, let response else { return nil }
            switch response.statusCode {
            case 200:
                guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
                if let served = reply.model, served != model {
                    FileHandle.standardError.write(Data("\n\(served) answered in place of \(model) after a refusal.\n".utf8))
                }
                if reply.stop_reason == "refusal" {
                    return ("[Claude declined]", Date().timeIntervalSince(start))
                }
                let text = reply.content.filter { $0.type == "text" }.compactMap(\.text).joined()
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return (text, Date().timeIntervalSince(start))
            case 429, 500..., 408:
                // Wait as asked, then try again; past the third try it counts as failed.
                let wait = response.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? Double(5 << attempt)
                Thread.sleep(forTimeInterval: min(wait, 60))
            default:
                FileHandle.standardError.write(Data("\nClaude API \(response.statusCode): \(String(decoding: data, as: UTF8.self))\n".utf8))
                return nil
            }
        }
        return nil
    }
}

/// An OpenAI model through the Responses API, sent the prompt as the one input, with
/// `OPENAI_API_KEY` from the environment. Nothing is stored at OpenAI (`store: false`).
public struct OpenAIClient: Sendable {
    public let model: String
    /// The reasoning effort, as for Claude: how much it thinks before answering.
    public let effort: String
    public let deadline: TimeInterval

    public init(model: String = "gpt-6.1-sol", effort: String = "medium", deadline: TimeInterval = 180) {
        self.model = model
        self.effort = effort
        self.deadline = deadline
    }

    private var key: String? {
        ProcessInfo.processInfo.environment["OPENAI_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
    }

    public func check() throws {
        guard key != nil else {
            throw EvalError("No OpenAI key: export OPENAI_API_KEY in the terminal that runs this.")
        }
    }

    /// The answer's text. A refusal is kept as a note, read as unreadable; nil for what
    /// may pass (a rate limit, an overload, the network) and for a request the API
    /// turned down, whose reason is printed.
    public func ask(_ prompt: String) -> (answer: String, seconds: Double)? {
        guard let key else { return nil }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.timeoutInterval = deadline
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model,
            "store": false,
            "reasoning": ["effort": effort],
            "input": prompt,
        ] as [String: Any])

        let start = Date()
        for attempt in 0..<3 {
            let box = ResultBox<(Data?, HTTPURLResponse?)>((nil, nil))
            let done = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: request) { data, response, _ in
                box.value = (data, response as? HTTPURLResponse)
                done.signal()
            }.resume()
            done.wait()
            let (data, response) = box.value
            guard let data, let response else { return nil }
            switch response.statusCode {
            case 200:
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let output = object["output"] as? [[String: Any]] else { return nil }
                let parts = output.filter { $0["type"] as? String == "message" }
                    .flatMap { $0["content"] as? [[String: Any]] ?? [] }
                if parts.contains(where: { $0["type"] as? String == "refusal" }) {
                    return ("[OpenAI declined]", Date().timeIntervalSince(start))
                }
                let text = parts.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined()
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return (text, Date().timeIntervalSince(start))
            case 429, 500..., 408:
                let wait = response.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? Double(5 << attempt)
                Thread.sleep(forTimeInterval: min(wait, 60))
            default:
                FileHandle.standardError.write(Data("\nOpenAI API \(response.statusCode): \(String(decoding: data, as: UTF8.self))\n".utf8))
                return nil
            }
        }
        return nil
    }
}

/// OpenAI's Decisions API, a model that picks from fixed answers and gives each a
/// probability instead of writing text. It's sent the Second Opinion prompt as the
/// input and asked one choice question: Important, Neutral, or Spam. The answer is
/// written back as answer lines, with the probabilities on a line of their own so a
/// report can try other thresholds later.
///
/// Through Vercel's AI Gateway when `AI_GATEWAY_API_KEY` is set (model
/// `openai/gpt-6-luna-decisions`), otherwise OpenAI directly with `OPENAI_API_KEY`
/// (model `gpt-6-luna`). Through the gateway every request asks for zero data retention.
///
/// Tinfoil serves the same API from its enclaves, with open-weight decision models
/// (`decision-small`, `decision-medium`, `decision-large`) and `TINFOIL_API_KEY`. This
/// calls it over plain HTTPS, which doesn't check the enclave's attestation as
/// Tinfoil's SDKs do: fine for scoring a model, not what an app should ship.
public struct DecisionsClient: Sendable {
    public enum Provider: Sendable { case openAI, tinfoil }

    public let model: String
    public let deadline: TimeInterval
    private let endpoint: URL
    private let key: String?
    public let via: String
    /// With a threshold, the category is decided the way Karui's private route
    /// decides it (`PrivateDecision`): Important from this probability up, whatever
    /// the model's top answer. Nil takes the top answer.
    public let importantThreshold: Double?

    public init(model: String? = nil, provider: Provider = .openAI, importantThreshold: Double? = nil, deadline: TimeInterval = 120) {
        self.importantThreshold = importantThreshold
        let environment = ProcessInfo.processInfo.environment
        if provider == .tinfoil {
            key = environment["TINFOIL_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            endpoint = URL(string: "https://inference.tinfoil.sh/v1/decisions")!
            via = "Tinfoil"
            self.model = model ?? "decision-medium"
        } else if let gateway = environment["AI_GATEWAY_API_KEY"], !gateway.isEmpty {
            key = gateway
            endpoint = URL(string: "https://ai-gateway.vercel.sh/v1/decisions")!
            via = "Vercel AI Gateway"
            self.model = model ?? "openai/gpt-6-luna-decisions"
        } else {
            key = environment["OPENAI_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            endpoint = URL(string: "https://api.openai.com/v1/decisions")!
            via = "OpenAI"
            self.model = model ?? "gpt-6-luna"
        }
        self.deadline = deadline
    }

    public func check() throws {
        guard key != nil else {
            throw EvalError(via == "Tinfoil"
                ? "No Tinfoil key: export TINFOIL_API_KEY in the terminal that runs this."
                : "No key: export AI_GATEWAY_API_KEY for Vercel's AI Gateway, or OPENAI_API_KEY for OpenAI.")
        }
    }

    static let choices: [(value: String, description: String)] = [
        ("Important", "Alert the person now."),
        ("Neutral", "Keep it for the summary."),
        ("Spam", "Silence it."),
    ]

    /// Through the gateway, zero retention is asked for on every request: the gateway
    /// refuses a request it can't serve that way rather than sending it elsewhere.
    static func body(model: String, prompt: String, zeroRetention: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "input": prompt,
            "questions": [[
                "type": "choice",
                "name": "category",
                "instructions": "Following the instructions in the input, which category does this notification belong in?",
                "choices": choices.map { ["value": $0.value, "description": $0.description] },
            ]],
        ]
        if zeroRetention { body["providerOptions"] = ["gateway": ["zeroDataRetention": true]] }
        return body
    }

    /// The answer lines for a Decisions reply, or a note for a refusal; nil if it
    /// can't be read.
    static func answer(from data: Data, importantThreshold: Double? = nil) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answer = (object["answers"] as? [[String: Any]])?.first else { return nil }
        if answer["type"] as? String == "refusal" { return "[Decisions declined]" }
        guard let choice = answer["choice"] as? String else { return nil }
        let probabilities = (answer["probabilities"] as? [[String: Any]] ?? []).compactMap { entry -> (String, Double)? in
            guard let value = entry["value"] as? String, let probability = (entry["probability"] as? NSNumber)?.doubleValue else { return nil }
            return (value, probability)
        }
        var category = choice
        if let importantThreshold, !probabilities.isEmpty {
            let decided = PrivateDecision.decision(probabilities: Dictionary(probabilities, uniquingKeysWith: { first, _ in first }), importantThreshold: importantThreshold)
            category = PrivateDecision.name(of: decided.category) ?? choice
        }
        var lines = ["Category: \(category)"]
        if let confidence = (answer["confidence"] as? NSNumber)?.doubleValue {
            lines.append("Confidence: \(String(format: "%.3f", confidence))")
        }
        lines.append("Probabilities: " + probabilities.map { "\($0.0)=\(String(format: "%.4f", $0.1))" }.joined(separator: " "))
        return lines.joined(separator: "\n")
    }

    public func ask(_ prompt: String) -> (answer: String, seconds: Double)? {
        guard let key else { return nil }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = deadline
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        // Tinfoil is asked exactly what the apps' private route asks.
        let body = via == "Tinfoil"
            ? PrivateDecision.body(prompt: prompt, model: model)
            : Self.body(model: model, prompt: prompt, zeroRetention: via == "Vercel AI Gateway")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let start = Date()
        for attempt in 0..<3 {
            let box = ResultBox<(Data?, HTTPURLResponse?)>((nil, nil))
            let done = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: request) { data, response, _ in
                box.value = (data, response as? HTTPURLResponse)
                done.signal()
            }.resume()
            done.wait()
            let (data, response) = box.value
            guard let data, let response else { return nil }
            switch response.statusCode {
            case 200:
                guard let answer = Self.answer(from: data, importantThreshold: importantThreshold) else {
                    FileHandle.standardError.write(Data("\nDecisions reply not understood: \(String(decoding: data.prefix(500), as: UTF8.self))\n".utf8))
                    return nil
                }
                return (answer, Date().timeIntervalSince(start))
            case 429, 500..., 408:
                let wait = response.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? Double(5 << attempt)
                Thread.sleep(forTimeInterval: min(wait, 60))
            default:
                FileHandle.standardError.write(Data("\nDecisions API \(response.statusCode): \(String(decoding: data, as: UTF8.self))\n".utf8))
                return nil
            }
        }
        return nil
    }
}

/// An open-weight chat model in one of Tinfoil's enclaves, through its OpenAI-style
/// chat completions API, sent the prompt as the one user message, with
/// `TINFOIL_API_KEY` from the environment. Over plain HTTPS, so the enclave's
/// attestation isn't checked, as for its decision models above.
public struct TinfoilClient: Sendable {
    public let model: String
    /// The reasoning effort, for the models that take one; nil leaves the model's default.
    public let effort: String?
    public let deadline: TimeInterval

    public init(model: String, effort: String? = nil, deadline: TimeInterval = 300) {
        self.model = model
        self.effort = effort
        self.deadline = deadline
    }

    private var key: String? {
        ProcessInfo.processInfo.environment["TINFOIL_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
    }

    public func check() throws {
        guard key != nil else {
            throw EvalError("No Tinfoil key: export TINFOIL_API_KEY in the terminal that runs this.")
        }
    }

    static func body(model: String, prompt: String, effort: String?) -> [String: Any] {
        var body: [String: Any] = ["model": model, "messages": [["role": "user", "content": prompt]]]
        if let effort { body["reasoning_effort"] = effort }
        return body
    }

    /// The answer's text, without the model's reasoning; nil if there is none.
    static func answer(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = (object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let text = message["content"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    public func ask(_ prompt: String) -> (answer: String, seconds: Double)? {
        guard let key else { return nil }
        var request = URLRequest(url: URL(string: "https://inference.tinfoil.sh/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = deadline
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: Self.body(model: model, prompt: prompt, effort: effort))

        let start = Date()
        for attempt in 0..<3 {
            let box = ResultBox<(Data?, HTTPURLResponse?)>((nil, nil))
            let done = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: request) { data, response, _ in
                box.value = (data, response as? HTTPURLResponse)
                done.signal()
            }.resume()
            done.wait()
            let (data, response) = box.value
            guard let data, let response else { return nil }
            switch response.statusCode {
            case 200:
                guard let answer = Self.answer(from: data) else {
                    FileHandle.standardError.write(Data("\nTinfoil reply not understood: \(String(decoding: data.prefix(500), as: UTF8.self))\n".utf8))
                    return nil
                }
                return (answer, Date().timeIntervalSince(start))
            case 429, 500..., 408:
                let wait = response.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? Double(5 << attempt)
                Thread.sleep(forTimeInterval: min(wait, 60))
            default:
                FileHandle.standardError.write(Data("\nTinfoil API \(response.statusCode): \(String(decoding: data, as: UTF8.self))\n".utf8))
                return nil
            }
        }
        return nil
    }
}

final class ResultBox<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
