// The decisions about hidden pages that need no browser: what one may load, how long a job on one may take and how
// its result is read. The browser itself is the CEF build's (Editor/CEF/CEFHiddenPages.swift).
import Foundation

/// What a hidden page may do: load its own document once, and ask for what lies on that document's origin. Everything
/// else is refused, whatever the page's own security policy says.
final class HiddenPageRule: @unchecked Sendable {
    /// The most requests one page may make. Each is asked of the document service, so a page that asks without end
    /// must run out.
    static let maxRequests = 5000

    let url: String
    private let host: String
    /// Whether the document was navigated to. Only the main thread reads or writes it.
    private var navigated = false

    /// Nil for a URL no hidden page is made for: anything but `https` on a plain host name.
    init?(url: String) {
        guard let parts = URLComponents(string: url), parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        self.url = url
        self.host = host
    }

    /// Safe on any thread. `data:` and `blob:` hold what the page made itself and reach nothing.
    func mayRequest(_ url: String, method: String) -> Bool {
        if url.hasPrefix("data:") || url.hasPrefix("blob:") { return true }
        guard method == "GET", let parts = URLComponents(string: url) else { return false }
        return parts.scheme == "https" && parts.host == host && parts.port == nil && parts.user == nil && parts.password == nil
    }

    /// The page's own document, the first time: it cannot go anywhere else, nor load itself again, and has no frames.
    func mayNavigate(_ url: String, isMainFrame: Bool) -> Bool {
        guard isMainFrame, !navigated, url == self.url else { return false }
        navigated = true
        return true
    }
}

/// A value that arrives exactly once: from whoever settles it first, which may be a deadline or a cancelled wait.
/// What settles it later is ignored.
@MainActor
final class HiddenPageJob<Value: Sendable> {
    private var result: Value?
    private var waiting: [CheckedContinuation<Value, Never>] = []

    func settle(_ value: Value) {
        guard result == nil else { return }
        result = value
        let continuations = waiting
        waiting = []
        for continuation in continuations { continuation.resume(returning: value) }
    }

    /// The value, once there is one. Without one after `timeout` the job settles as `expired`, and if the task that
    /// waits is cancelled, as `cancelled`.
    func value(within timeout: Duration? = nil, expired: Value? = nil, cancelled: Value) async -> Value {
        let deadline = timeout.map { timeout in
            Task { [weak self] in
                do { try await Task.sleep(for: timeout) } catch { return }
                self?.settle(expired ?? cancelled)
            }
        }
        defer { deadline?.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let result { continuation.resume(returning: result) }
                else if Task.isCancelled { settle(cancelled); continuation.resume(returning: cancelled) }
                else { waiting.append(continuation) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.settle(cancelled) }
        }
    }
}

/// The deadline and the size a job asked for, within what the app gives any job.
struct HiddenPageLimits: Equatable {
    let timeout: Duration
    /// In UTF-16 code units, as JavaScript counts a string.
    let maxLength: Int

    init(timeoutMs: Int, maxLength: Int) {
        timeout = .milliseconds(min(max(timeoutMs, 1), 600_000))
        self.maxLength = min(max(maxLength, 0), 64 * 1024 * 1024)
    }
}

extension HiddenPageReply {
    static let timedOut = HiddenPageReply(failure: "timeout", message: "The page did not finish in time.")
    static let closed = HiddenPageReply(failure: "closed", message: "The page is closed.")
    static let tooLarge = HiddenPageReply(failure: "too-large", message: "The page's result is too large.")
    static func failed(_ message: String) -> HiddenPageReply { HiddenPageReply(failure: "failed", message: message) }
}

/// A job's script and its result, as DevTools' Runtime.evaluate carries them.
enum HiddenPageEvaluation {
    /// The script, wrapped so that the page itself answers a value over the limit with its length alone, and an
    /// error with the start of its text alone: DevTools would send what the page throws at any size, and the app
    /// would hold it all before it could refuse it. The page could get round this, so `maxBytes` is what the app
    /// holds it to.
    static func wrap(_ script: String, maxLength: Int) -> String {
        "(async () => { try { const value = await (\(script)\n); return typeof value !== 'string' ? null"
            + " : value.length <= \(maxLength) ? value : value.length; }"
            + " catch (error) { try { return { error: String((error && error.stack) || error).slice(0, \(maxError)) }; }"
            + " catch { return { error: 'The script failed.' }; } } })()"
    }

    /// How much of a thrown error's text is kept.
    static let maxError = 2000

    /// The most bytes the result of a value within the limit takes: a code unit is at most six in JSON (`\u0000`).
    static func maxBytes(maxLength: Int) -> Int { maxLength * 6 + 4096 }

    private struct Result: Decodable {
        struct Value: Decodable { var value: String? }
        var result: Value
    }

    /// What the wrapper answers for a script that threw.
    private struct Thrown: Decodable {
        struct Value: Decodable {
            struct Caught: Decodable { var error: String }
            var value: Caught
        }
        var result: Value
    }

    /// The parts of a result that say what it is, whatever its value holds.
    private struct Outcome: Decodable {
        struct Value: Decodable { var type: String }
        struct Exception: Decodable {
            struct Thrown: Decodable { var description: String? }
            var text: String?
            var exception: Thrown?
        }
        var result: Value?
        var exceptionDetails: Exception?
    }

    /// Reads a result that fits in `maxBytes`. Not for the main thread: it can be large.
    static func reply(_ json: Data, maxLength: Int) -> HiddenPageReply {
        let decoder = JSONDecoder()
        guard let outcome = try? decoder.decode(Outcome.self, from: json) else { return .failed("The page's result cannot be read.") }
        // First: a thrown error comes with a value too, an empty object.
        if let exception = outcome.exceptionDetails {
            return .failed(String((exception.exception?.description ?? exception.text ?? "The script failed.").prefix(maxError)))
        }
        if outcome.result?.type == "object", let thrown = (try? decoder.decode(Thrown.self, from: json))?.result.value.error {
            return .failed(String(thrown.prefix(maxError)))
        }
        // A number is the length of a value the page found too long.
        if outcome.result?.type == "number" { return .tooLarge }
        guard outcome.result?.type == "string", let value = (try? decoder.decode(Result.self, from: json))?.result.value
        else { return .failed("The page gave no text.") }
        return value.utf16.count <= maxLength ? HiddenPageReply(value: value) : .tooLarge
    }
}
