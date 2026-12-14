import Foundation
import KaruiSorting
import Tinfoil

/// Karui Cloud's private route, from the device's side. It verifies the enclave that
/// runs the decision model (Tinfoil's attestation, checked on this device), seals each
/// request to that enclave's key, and sends it through Karui's server, which adds the
/// API key and counts the sort but can't read what passes.
///
/// A verification lasts as long as the process: the first ask after launch waits for
/// it (about a second and a half), so `warm()` starts it early. It is never saved.
public actor PrivateCloudClient {
    public static let shared = PrivateCloudClient()

    /// Karui's server's routes for this: the two attestation relays and the proxy.
    public static let defaultBase = URL(string: "https://karui-backend.vercel.app/api/tinfoil")!

    private let base: URL
    /// The one verification in flight or done; nil until asked for, or after a failure.
    private var connecting: Task<RouterHTTPClient, any Error>?

    public init(base: URL = PrivateCloudClient.defaultBase) {
        self.base = base
    }

    /// Starts verifying the enclave, if that hasn't been done, without waiting for it.
    public nonisolated func warm() {
        Task { _ = try? await self.router() }
    }

    /// Asks the decision model about one prompt. Verification and the request share
    /// `timeout`; past it the answer is `.failed`, and a verification still under way
    /// carries on for the next ask.
    public func ask(prompt: String, credential: String, timeout: TimeInterval) async -> PrivateDecision.Outcome {
        guard let body = PrivateDecision.bodyData(prompt: prompt) else { return .failed("unencodable prompt") }
        let start = Date()
        return await withTimeout(timeout, else: .failed("timed out")) {
            switch await self.post(path: "v1/decisions", body: body, credential: credential, timeout: timeout) {
            case .reply(let data, let status, let error, let resets):
                return PrivateDecision.outcome(data: data, status: status, karuiError: error, karuiResets: resets,
                                               seconds: Date().timeIntervalSince(start))
            case .failed(let reason):
                return .failed(reason)
            }
        }
    }

    /// Asks the chat model (`PrivateChat`) one prompt: Expecting, Wake Me and
    /// deadlines. The same verification, sealing and timeout as `ask`.
    public func chat(prompt: String, credential: String, timeout: TimeInterval) async -> PrivateChat.Outcome {
        guard let body = PrivateChat.bodyData(prompt: prompt) else { return .failed("unencodable prompt") }
        let start = Date()
        return await withTimeout(timeout, else: .failed("timed out")) {
            switch await self.post(path: "v1/chat/completions", body: body, credential: credential, timeout: timeout) {
            case .reply(let data, let status, let error, let resets):
                return PrivateChat.outcome(data: data, status: status, karuiError: error, karuiResets: resets,
                                           seconds: Date().timeIntervalSince(start))
            case .failed(let reason):
                return .failed(reason)
            }
        }
    }

    /// Has a voice (`PrivateSpeech`) read `text` aloud. The same verification, sealing
    /// and timeout as `ask`.
    public func speech(text: String, voice: PrivateSpeech.Voice, credential: String, timeout: TimeInterval) async -> PrivateSpeech.Outcome {
        guard let body = PrivateSpeech.bodyData(text: text, voice: voice) else { return .failed("unencodable text") }
        let start = Date()
        return await withTimeout(timeout, else: .failed("timed out")) {
            switch await self.post(path: "v1/audio/speech", body: body, credential: credential, timeout: timeout) {
            case .reply(let data, let status, let error, let resets):
                return PrivateSpeech.outcome(data: data, status: status, karuiError: error, karuiResets: resets,
                                             seconds: Date().timeIntervalSince(start))
            case .failed(let reason):
                return .failed(reason)
            }
        }
    }

    private enum Reply: Sendable {
        case reply(Data, status: Int, karuiError: String?, karuiResets: String?)
        case failed(String)
    }

    /// Whichever comes first: `work`'s answer, or `fallback` after `timeout`.
    private func withTimeout<T: Sendable>(
        _ timeout: TimeInterval, else fallback: T, _ work: @escaping @Sendable () async -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            let once = Once(continuation)
            let task = Task { once.resume(await work()) }
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                once.resume(fallback)
                task.cancel()
            }
        }
    }

    private func post(path: String, body: Data, credential: String, timeout: TimeInterval) async -> Reply {
        let router: RouterHTTPClient
        do {
            router = try await self.router()
        } catch {
            return .failed("verification: \(error)")
        }
        // Timed out while verifying: nobody is waiting for this answer, so it isn't
        // asked for (or counted). The verification stays for the next ask.
        if Task.isCancelled { return .failed("timed out") }
        // Built on the router's own base URL: a path with a leading slash would drop
        // the proxy's path.
        var request = URLRequest(url: router.baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        do {
            let (data, response) = try await router.data(for: request)
            return .reply(data, status: response.statusCode,
                          karuiError: response.value(forHTTPHeaderField: "Karui-Error"),
                          karuiResets: response.value(forHTTPHeaderField: "Karui-Resets"))
        } catch {
            if Task.isCancelled { return .failed("timed out") }
            // Whatever went wrong, the next ask verifies afresh rather than trusting
            // a connection that just failed.
            await drop(router)
            return .failed("request: \(error)")
        }
    }

    private func router() async throws -> RouterHTTPClient {
        if let connecting { return try await connecting.value }
        let base = base
        let task = Task {
            try await RouterHTTPClient(options: RouterOptions(
                transport: .ehbp(proxyURL: base.appendingPathComponent("proxy")),
                fetchAttestation: .relay(base),
                fetchRouterAttestation: .relay(base)
            ))
        }
        connecting = task
        do {
            return try await task.value
        } catch {
            if connecting == task { connecting = nil }
            throw error
        }
    }

    private func drop(_ router: RouterHTTPClient) async {
        connecting = nil
        await router.close()
    }
}

/// Resumes a continuation with whichever comes first, the answer or the timeout.
private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: T) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
    }
}
