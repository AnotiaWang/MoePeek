import Foundation
import Synchronization

/// Transport-layer parsing and framing errors emitted by streaming LLM transports.
enum StreamTransportError: LocalizedError, Sendable, Equatable {
    case unexpectedContentType(String)
    case malformedSSEFrame(detail: String)
    case invalidJSONPayload(detail: String)

    var errorDescription: String? {
        switch self {
        case let .unexpectedContentType(contentType):
            return String(localized: "Unexpected response Content-Type: \(contentType)")
        case let .malformedSSEFrame(detail):
            return String(localized: "Malformed streaming frame: \(detail)")
        case let .invalidJSONPayload(detail):
            return String(localized: "Invalid JSON response: \(detail)")
        }
    }
}

/// Main-actor streaming text pipeline that decouples token-by-token network deltas from
/// SwiftUI `@Observable` updates via leading + trailing throttling, enforces a terminal atomic
/// lock, sanitizes completed output, preserves partial output on user stop, and tolerates
/// non-standard trailing format errors once enough valid content has been received.
@MainActor
final class StreamTextPipeline {
    struct Configuration: Sendable, Equatable {
        let sourceText: String
        let throttleInterval: Duration
        let trailingErrorMinContentLength: Int

        init(
            sourceText: String,
            throttleInterval: Duration = .milliseconds(200),
            trailingErrorMinContentLength: Int = 8
        ) {
            self.sourceText = sourceText
            self.throttleInterval = throttleInterval
            self.trailingErrorMinContentLength = max(0, trailingErrorMinContentLength)
        }
    }

    struct Snapshot: Sendable, Equatable {
        let content: String
        let reasoning: String
        let contentStarted: Bool
    }

    enum Update: Sendable {
        case streaming(Snapshot)
        case completed(text: String)
        case stopped(partial: String)
        case truncated(partial: String)
        case failed(any Error)
    }

    let configuration: Configuration

    private let clock: @Sendable () -> ContinuousClock.Instant
    private let sleep: @Sendable (Duration) async throws -> Void
    private let onUpdate: @MainActor (Update) -> Void

    /// Nonisolated task handle so `deinit` can cancel any pending throttle sleep without `unsafe`.
    private let flushTaskHandle = Mutex<Task<Void, Never>?>(nil)

    private var rawContent = ""
    private var rawReasoning = ""
    private var hasContentStarted = false
    private var hasUnflushedDelta = false
    private var lastPublishedAt: ContinuousClock.Instant?
    private var flushToken: UInt64 = 0
    private(set) var isTerminated = false

    init(
        configuration: Configuration,
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onUpdate: @escaping @MainActor (Update) -> Void
    ) {
        self.configuration = configuration
        self.clock = clock
        self.sleep = sleep
        self.onUpdate = onUpdate
    }

    convenience init(
        sourceText: String,
        throttleInterval: Duration = .milliseconds(200),
        onUpdate: @escaping @MainActor (Update) -> Void
    ) {
        self.init(
            configuration: Configuration(
                sourceText: sourceText,
                throttleInterval: throttleInterval
            ),
            onUpdate: onUpdate
        )
    }

    deinit {
        flushTaskHandle.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    // MARK: - Pipeline Inputs

    /// Appends a streaming delta (`.reasoning` or `.content`). Ignored once terminated.
    func append(_ event: TranslationStreamEvent) {
        guard !isTerminated else { return }

        var didJustStartContent = false
        switch event {
        case let .reasoning(chunk):
            guard !chunk.isEmpty else { return }
            rawReasoning += chunk
        case let .content(chunk):
            guard !chunk.isEmpty else { return }
            if !hasContentStarted {
                hasContentStarted = true
                didJustStartContent = true
            }
            rawContent += chunk
        }

        hasUnflushedDelta = true

        let now = clock()
        let windowElapsed = lastPublishedAt.map { $0.duration(to: now) >= configuration.throttleInterval } ?? true
        if didJustStartContent || configuration.throttleInterval <= .zero || windowElapsed {
            cancelPendingFlush()
            publishCurrentSnapshot(at: now)
        } else {
            scheduleTrailingFlush(from: now)
        }
    }

    /// Atomically locks the pipeline, discards any pending throttled flush, sanitizes the
    /// accumulated text, and emits `.completed` or `.failed(TranslationError.emptyResult)`.
    func finish() {
        guard !isTerminated else { return }
        lockAndCancelPendingFlush()

        let finalText = Self.sanitizeFinalText(rawContent, sourceText: configuration.sourceText)
        if finalText.isEmpty {
            onUpdate(.failed(TranslationError.emptyResult))
        } else {
            onUpdate(.completed(text: finalText))
        }
    }

    /// Atomically locks the pipeline on explicit user stop, preserving already-generated content.
    func stop() {
        guard !isTerminated else { return }
        lockAndCancelPendingFlush()
        onUpdate(.stopped(partial: rawContent))
    }

    /// Handles a terminal stream error with output-token truncation and trailing format tolerance.
    func fail(_ error: any Error) {
        guard !isTerminated else { return }

        let trimmedContent = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)

        if case TranslationError.outputTokenLimitReached = error, !trimmedContent.isEmpty {
            lockAndCancelPendingFlush()
            onUpdate(.truncated(partial: rawContent))
            return
        }

        if Self.isIgnorableTrailingError(error),
           trimmedContent.count >= configuration.trailingErrorMinContentLength {
            finish()
            return
        }

        lockAndCancelPendingFlush()
        onUpdate(.failed(error))
    }

    /// Atomically locks the pipeline and cancels any pending throttle task without emitting updates.
    func cancel() {
        lockAndCancelPendingFlush()
    }

    // MARK: - Pure Static Helpers

    /// Quotation-only pairs eligible for extraneous outer-quote stripping in final LLM output.
    /// Explicitly excludes CJK book-title/angle marks (`《》`, `〈〉`) and inline-code backticks (`` ` ``).
    private nonisolated static let quotationPairs: [Character: Character] = [
        "\"": "\"",
        "'": "'",
        "\u{201C}": "\u{201D}", // “ ”
        "\u{2018}": "\u{2019}", // ‘ ’
        "\u{00AB}": "\u{00BB}", // « »
        "\u{2039}": "\u{203A}", // ‹ ›
        "\u{300C}": "\u{300D}", // 「 」
        "\u{300E}": "\u{300F}", // 『 』
        "\u{FE41}": "\u{FE42}", // ﹁ ﹂
        "\u{FE43}": "\u{FE44}", // ﹃ ﹄
    ]

    private nonisolated static let openingQuotationMarks: Set<Character> = Set(quotationPairs.keys)
    private nonisolated static let closingQuotationMarks: Set<Character> = Set(quotationPairs.values)

    /// Final-stage text sanitization:
    /// 1. Strips trailing `</s>` stop tokens unless the source text itself ends with `</s>`.
    /// 2. Strips a single extraneous outer quotation pair (excluding `《》`, `〈〉`, and backticks)
    ///    when the original source text was not wrapped in paired quotation marks.
    /// 3. Trims surrounding whitespace/newlines.
    nonisolated static func sanitizeFinalText(_ rawText: String, sourceText: String) -> String {
        var result = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        let trimmedSource = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSource.hasSuffix("</s>") {
            while result.hasSuffix("</s>") {
                result = String(result.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard !result.isEmpty else { return "" }

        let sourceHasPairedQuotes = stripOuterQuotationPair(trimmedSource) != nil
        if !sourceHasPairedQuotes, let unquoted = stripOuterQuotationPair(result) {
            result = unquoted
        }

        return result
    }

    private nonisolated static func stripOuterQuotationPair(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return nil }

        let leadingCount = trimmed.prefix { openingQuotationMarks.contains($0) }.count
        let trailingCount = trimmed.reversed().prefix { closingQuotationMarks.contains($0) }.count
        guard leadingCount == 1, trailingCount == 1 else { return nil }

        guard let open = trimmed.first,
              let close = trimmed.last,
              quotationPairs[open] == close
        else {
            return nil
        }

        let rawInner = trimmed.dropFirst().dropLast()
        guard !rawInner.contains(close) else { return nil }

        let inner = rawInner.trimmingCharacters(in: .whitespacesAndNewlines)
        return inner.isEmpty ? nil : inner
    }

    /// Only trailing format/decoding anomalies qualify for post-content tolerance.
    /// Never swallows `CancellationError`, `TranslationError.outputTokenLimitReached`,
    /// `TranslationError.apiError`, or network errors.
    nonisolated static func isIgnorableTrailingError(_ error: any Error) -> Bool {
        switch error {
        case is StreamTransportError, is DecodingError:
            return true
        default:
            return false
        }
    }

    // MARK: - Private Helpers

    private func publishCurrentSnapshot(at timestamp: ContinuousClock.Instant) {
        hasUnflushedDelta = false
        lastPublishedAt = timestamp
        onUpdate(.streaming(Snapshot(
            content: rawContent,
            reasoning: rawReasoning,
            contentStarted: hasContentStarted
        )))
    }

    private func scheduleTrailingFlush(from now: ContinuousClock.Instant) {
        let alreadyScheduled = flushTaskHandle.withLock { $0 != nil }
        guard !alreadyScheduled else { return }

        let elapsed = lastPublishedAt.map { $0.duration(to: now) } ?? .zero
        let remaining = configuration.throttleInterval - elapsed
        let delay = remaining > .zero ? remaining : .zero

        flushToken &+= 1
        let expectedToken = flushToken
        let sleepFn = sleep

        let task = Task { @MainActor [weak self] in
            do {
                try await sleepFn(delay)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  !self.isTerminated,
                  expectedToken == self.flushToken
            else {
                return
            }
            self.flushTaskHandle.withLock { $0 = nil }
            guard self.hasUnflushedDelta else { return }
            self.publishCurrentSnapshot(at: self.clock())
        }

        flushTaskHandle.withLock { current in
            current?.cancel()
            current = task
        }
    }

    private func cancelPendingFlush() {
        flushToken &+= 1
        flushTaskHandle.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    private func lockAndCancelPendingFlush() {
        isTerminated = true
        hasUnflushedDelta = false
        cancelPendingFlush()
    }
}
