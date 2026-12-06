import Foundation
import KaruiPrivateCloud
import KaruiSorting

/// Karui Cloud Sorting on the Mac: while it's on in Karui on the iPhone, the iPhone
/// sends its invite with its sorting settings, and this Mac asks Karui's backend
/// (github.com/littlebobert/karui-backend) about what a model sorts, as the iPhone
/// does (`KaruiCloud` in the iPhone app): a decision model chooses the category,
/// with the same prompt as Private Cloud Compute. Answered, the Shortcut isn't run;
/// unanswered, the on-device answer stands.
///
/// The route is the iPhone's policy's. On the private route (`KaruiCloudRoute.private`,
/// which the iPhone moved everyone to), this Mac goes that way and never the standard
/// one: the request is sealed here to an open decision model inside an enclave this
/// Mac has verified, and the backend passes it along unread (`PrivateCloudClient`).
/// With no route in the policy, from an older Karui on the iPhone, it goes the
/// standard way: the backend sends it to OpenAI's decision model.
enum MacKaruiCloud {
    static let baseURL = URL(string: "https://karui-backend.vercel.app")!
    /// More than the iPhone's 4 s: nothing here waits on a Shortcut's time budget.
    static let timeout: TimeInterval = 10

    /// As the iPhone decides: only what a model sorted, rate-limited fallbacks
    /// included; never what the rules decided outright, nor a silenced sender.
    static func shouldAsk(about result: TriageResult, notification: NotificationInput, policy: TriagePolicy) -> Bool {
        guard result.engine == .onDeviceModel || result.isModelFallback else { return false }
        return !policy.isSilencedSender(notification.sender, in: notification.source)
    }

    struct Decision: Equatable, Sendable {
        let category: TriageCategory
        /// The probability of the category chosen.
        let probability: Double
    }

    enum Outcome: Equatable, Sendable {
        case decided(Decision, seconds: TimeInterval)
        case refused
        /// Not answered, with why; the on-device answer stands.
        case failed(String)
    }

    /// Reads the backend's `{ category, probabilities }`, or `{ refused: true }`.
    static func outcome(from data: Data, status: Int, seconds: TimeInterval) -> Outcome {
        struct Reply: Decodable {
            let category: String?
            let probabilities: [String: Double]?
            let refused: Bool?
            let error: String?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return .failed("HTTP \(status), unreadable") }
        guard status == 200 else { return .failed("HTTP \(status) \(reply.error ?? "")") }
        if reply.refused == true { return .refused }
        let categories: [String: TriageCategory] = ["Important": .notifyNow, "Neutral": .summary, "Spam": .silence]
        guard let name = reply.category, let category = categories[name] else { return .failed("unknown category") }
        return .decided(Decision(category: category, probability: reply.probabilities?[name] ?? 0), seconds: seconds)
    }

    static func ask(prompt: String, invite: String, session: URLSession = .shared) async -> Outcome {
        var request = URLRequest(url: baseURL.appending(path: "api/sort"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(invite)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONEncoder().encode(["prompt": prompt])
        let start = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return outcome(from: data, status: status, seconds: Date().timeIntervalSince(start))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// The private route's outcome as this Mac treats it. The Mac has no token of its
    /// own to renew and keeps no count: a limit or a refused credential is no answer,
    /// as on the standard route.
    static func outcome(from outcome: PrivateDecision.Outcome) -> Outcome {
        switch outcome {
        case .decided(let category, let probability, let seconds):
            .decided(Decision(category: category, probability: probability), seconds: seconds)
        case .refused: .refused
        case .limited: .failed("today's limit reached")
        case .turnedAway(let revoked): .failed(revoked ? "credential revoked" : "credential not accepted")
        case .failed(let reason): .failed(reason)
        }
    }

    /// Starts verifying the enclave when the private route is the one in use, so the
    /// first notification doesn't wait for it.
    static func warmIfPrivate(policy: TriagePolicy?, invite: String?) {
        guard policy?.karuiCloudRoute == .private, invite != nil else { return }
        PrivateCloudClient.shared.warm()
    }

    /// The cloud's category over the on-device answer, as on the iPhone: the on-device
    /// reason and tags stay when the two agree; otherwise the reason says what the cloud
    /// decided. Then the same steps as any model answer on this Mac.
    static func result(
        applying decision: Decision,
        seconds: TimeInterval,
        route: KaruiCloudRoute = .standard,
        to classifierResult: TriageResult,
        notification: NotificationInput,
        policy: TriagePolicy,
        environment: SortingEnvironment
    ) -> TriageResult {
        let agrees = classifierResult.engine == .onDeviceModel && !classifierResult.isModelFallback
            && classifierResult.category == decision.category
        let percent = Int((decision.probability * 100).rounded())
        var result = TriageResult(
            category: decision.category,
            confidence: decision.probability,
            reason: agrees
                ? classifierResult.reason
                : KaruiLocalization.formatted("Karui Cloud: %d%% likely %@.", percent, decision.category.title()),
            engine: .karuiCloud,
            engineDetail: route == .private
                ? "Sorted by Karui Cloud (private route), asked by Karui for Mac."
                : "Sorted by Karui Cloud, asked by Karui for Mac.",
            interest: classifierResult.interest
        )
        if agrees {
            result.tags = classifierResult.tags
            result.deadline = classifierResult.deadline
        }
        result.modelDuration = seconds
        result = SavedContacts.applying(to: result, for: notification, policy: policy)
        result = KnownCorrespondents.applying(to: result, for: notification, policy: policy, match: environment.correspondentMatch)
        result = QuietApps.applying(to: result, for: notification, policy: policy)
        result = environment.applyingCorrections(result, notification, policy)
        result = SilencedSenders.applying(to: result, for: notification, policy: policy)
        return result
    }

    /// The cloud's result, or nil to keep the on-device answer.
    static func sort(
        _ notification: NotificationInput,
        classifierResult: TriageResult,
        policy: TriagePolicy,
        invite: String,
        environment: SortingEnvironment,
        standard: ((_ prompt: String, _ invite: String) async -> Outcome)? = nil,
        private privately: ((_ prompt: String, _ invite: String) async -> PrivateDecision.Outcome)? = nil
    ) async -> TriageResult? {
        // What the on-device model found the person is expecting stands, like a rule's verdict.
        guard classifierResult.expectedItemID == nil,
              shouldAsk(about: classifierResult, notification: notification, policy: policy) else { return nil }
        let prompt = SecondOpinionPrompt.prompt(for: notification, policy: policy, correspondentMatch: environment.correspondentMatch)
        // One route or the other, as the iPhone's policy says. The private route never
        // falls back to the standard one: unanswered, the on-device answer stands.
        let route = policy.karuiCloudRoute
        // The two askers are only passed in by tests.
        let outcome: Outcome
        if route == .private {
            let answer = if let privately { await privately(prompt, invite) } else {
                await PrivateCloudClient.shared.ask(prompt: prompt, credential: invite, timeout: timeout)
            }
            outcome = Self.outcome(from: answer)
        } else if let standard {
            outcome = await standard(prompt, invite)
        } else {
            outcome = await ask(prompt: prompt, invite: invite)
        }
        let name = route == .private ? "karui cloud (private route)" : "karui cloud"
        switch outcome {
        case .decided(let decision, let seconds):
            SafeDiagnosticLog.shared.record("\(name): \(decision.category.rawValue) in \(String(format: "%.2f", seconds)) s")
            return result(applying: decision, seconds: seconds, route: route, to: classifierResult, notification: notification, policy: policy, environment: environment)
        case .refused:
            SafeDiagnosticLog.shared.record("\(name): declined; the on-device answer stands")
            return nil
        case .failed(let reason):
            SafeDiagnosticLog.shared.record("\(name): no answer (\(reason)); the on-device answer stands")
            return nil
        }
    }

    /// Whether this notification could be something the person is expecting, as the
    /// iPhone decides it: a model sorted it (never the rules outright, nor a silenced
    /// sender), and an item could be it. Only a cloud judges that: the on-device model
    /// took a trending post for a reply the person was waiting for.
    static func couldBeExpected(_ notification: NotificationInput, result: TriageResult, policy: TriagePolicy) -> Bool {
        guard result.engine == .onDeviceModel || result.engine == .karuiCloud || result.isModelFallback,
              !policy.isSilencedSender(notification.sender, in: notification.source) else { return false }
        return !ExpectedItems.candidates(for: notification, policy: policy).isEmpty
    }

    /// Expecting on the private route: the prompt Private Cloud Compute gets, sealed to
    /// the chat model in Tinfoil's enclave (`PrivateChat`), as the iPhone asks it. Its
    /// result only when it says this is something the person is expecting; otherwise
    /// nil, and `current` stands.
    static func expecting(
        _ notification: NotificationInput,
        current: TriageResult,
        policy: TriagePolicy,
        invite: String,
        environment: SortingEnvironment,
        chat: ((_ prompt: String, _ invite: String) async -> PrivateChat.Outcome)? = nil
    ) async -> TriageResult? {
        guard policy.karuiCloudRoute == .private,
              couldBeExpected(notification, result: current, policy: policy) else { return nil }
        let prompt = SecondOpinionPrompt.prompt(for: notification, policy: policy, correspondentMatch: environment.correspondentMatch)
        let answer = if let chat { await chat(prompt, invite) } else {
            await PrivateCloudClient.shared.chat(prompt: prompt, credential: invite, timeout: timeout)
        }
        guard case .answered(let text, let seconds) = answer, let parsed = SecondOpinionPrompt.parse(answer: text) else {
            // The reason, never the answer's text: this log leaves out notifications.
            let reason = switch answer {
            case .answered: "unreadable answer"
            case .limited: "today's limit reached"
            case .turnedAway: "turned away"
            case .failed(let why): why
            }
            SafeDiagnosticLog.shared.record("karui cloud expecting: no answer (\(reason)); nothing matched")
            return nil
        }
        var result = TriageResult(
            category: parsed.category,
            confidence: parsed.confidence,
            reason: parsed.reason.isEmpty ? current.reason : parsed.reason,
            engine: .karuiCloud,
            engineDetail: "Expecting checked by Karui Private Cloud, asked by Karui for Mac.",
            interest: parsed.interest ?? current.interest
        )
        result.tags = parsed.tags
        result.modelDuration = seconds
        result = ExpectedItems.applying(expected: parsed.expected, to: result, for: notification, policy: policy)
        guard let itemID = result.expectedItemID,
              let item = policy.activeExpectedItems(at: .now).first(where: { $0.id == itemID }) else {
            SafeDiagnosticLog.shared.record("karui cloud expecting: not an expected item, in \(String(format: "%.2f", seconds)) s")
            return nil
        }
        // The yes stands only when a second, short question agrees
        // (`ExpectedItemConfirmation`): no, unreadable or unanswered, nothing matches.
        let confirmation = ExpectedItemConfirmation.prompt(for: item, notification: notification)
        let confirmed = if let chat { await chat(confirmation, invite) } else {
            await PrivateCloudClient.shared.chat(prompt: confirmation, credential: invite, timeout: timeout)
        }
        guard case .answered(let check, let checkSeconds) = confirmed, ExpectedItemConfirmation.parse(answer: check) == true else {
            let reason = switch confirmed {
            case .answered(let check, _): ExpectedItemConfirmation.parse(answer: check) == false ? "no" : "unreadable answer"
            case .limited: "today's limit reached"
            case .turnedAway: "turned away"
            case .failed(let why): why
            }
            SafeDiagnosticLog.shared.record("karui cloud expecting: an expected item, not confirmed (\(reason)); nothing matched")
            return nil
        }
        result.modelDuration = seconds + checkSeconds
        result = SavedContacts.applying(to: result, for: notification, policy: policy)
        result = KnownCorrespondents.applying(to: result, for: notification, policy: policy, match: environment.correspondentMatch)
        result = QuietApps.applying(to: result, for: notification, policy: policy)
        result = environment.applyingCorrections(result, notification, policy)
        result = SilencedSenders.applying(to: result, for: notification, policy: policy)
        SafeDiagnosticLog.shared.record("karui cloud expecting: an expected item, in \(String(format: "%.2f", seconds)) s")
        return result
    }
}
