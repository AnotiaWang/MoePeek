import Foundation
import SwiftUI

#if canImport(Translation)
@preconcurrency import Translation

/// Apple Translation framework provider — macOS 15.0+ only.
@available(macOS 15.0, *)
struct AppleTranslationProvider: TranslationProvider {
    let id = "apple"
    let displayName = "Apple Translation"
    let iconSystemName = "apple.logo"
    let category: ProviderCategory = .system
    let supportsStreaming = false
    let isAvailable = true

    /// Catalog languages accepted by the UI. Actual pair support is checked at runtime.
    static var catalogLanguageCodes: Set<String> { SupportedLanguages.codeSet }

    @MainActor
    var isConfigured: Bool { true }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let result = try await translate(text, from: sourceLang, to: targetLang)
                    continuation.yield(.content(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor
    func makeSettingsView() -> AnyView {
        AnyView(AppleTranslationSettingsView())
    }

    // MARK: - Private

    private func translate(_ text: String, from sourceLang: String?, to targetLang: String) async throws -> String {
        let validSource = sourceLang.flatMap { Self.catalogLanguageCodes.contains($0) ? $0 : nil }
        let source = validSource.flatMap { Locale.Language(identifier: $0) }
        let target = Locale.Language(identifier: targetLang)

        let status: LanguageAvailability.Status
        if let source {
            status = try await AppleTranslationAvailability.shared.status(from: source, to: target)
        } else {
            status = try await AppleTranslationAvailability.shared.status(for: text, to: target)
        }

        switch status {
        case .installed:
            break
        case .supported:
            throw TranslationError.languageNotInstalled(source: validSource, target: targetLang)
        case .unsupported:
            throw TranslationError.languageUnsupported(source: validSource, target: targetLang)
        @unknown default:
            break
        }

        if #available(macOS 26.0, *), let source {
            return try await translateDirectly(
                text,
                source: source,
                target: target,
                sourceLang: validSource,
                targetLang: targetLang
            )
        }

        return try await translateViaBridge(text, source: source, target: target)
    }

    @available(macOS 26.0, *)
    private func translateDirectly(
        _ text: String,
        source: Locale.Language,
        target: Locale.Language,
        sourceLang: String?,
        targetLang: String
    ) async throws -> String {
        try Task.checkCancellation()
        let session = TranslationSession(installedSource: source, target: target)
        do {
            let response = try await session.translate(text)
            try Task.checkCancellation()
            return response.targetText
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            if await !session.isReady {
                let status = try? await AppleTranslationAvailability.shared.status(from: source, to: target)
                switch status {
                case .unsupported:
                    throw TranslationError.languageUnsupported(source: sourceLang, target: targetLang)
                case .supported, .none:
                    throw TranslationError.languageNotInstalled(source: sourceLang, target: targetLang)
                case .installed:
                    break
                @unknown default:
                    break
                }
            }
            throw error
        }
    }

    private func translateViaBridge(
        _ text: String,
        source: Locale.Language?,
        target: Locale.Language
    ) async throws -> String {
        let bridgeSession = await MainActor.run { BridgeSession() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Task { @MainActor in
                    let config = TranslationSession.Configuration(source: source, target: target)

                    let window = NSWindow(
                        contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                        styleMask: .borderless,
                        backing: .buffered,
                        defer: true
                    )
                    window.isReleasedWhenClosed = false

                    if Task.isCancelled {
                        bridgeSession.finish(.failure(CancellationError()))
                    }

                    guard bridgeSession.attach(continuation: continuation, window: window) else {
                        return
                    }

                    let bridge = TranslationBridgeView(text: text, configuration: config) { result in
                        bridgeSession.finish(result)
                    }

                    let hostingView = NSHostingView(rootView: bridge)
                    window.contentView = hostingView
                    window.orderBack(nil)
                }
            }
        } onCancel: {
            Task { @MainActor in
                bridgeSession.finish(.failure(CancellationError()))
            }
        }
    }
}

// MARK: - Availability Helper

/// Manages `LanguageAvailability` queries with startup warm-up and cold-start confirmation
/// retries. On a cold `translationd` XPC handshake, the first `status(...)` query can transiently
/// return `.supported` even when the language pack is already installed on disk.
@available(macOS 15.0, *)
actor AppleTranslationAvailability {
    static let shared = AppleTranslationAvailability()
    static let defaultRetryDelays: [Duration] = [.milliseconds(150), .milliseconds(300)]

    private let availability = LanguageAvailability()

    /// Pre-warms the `translationd` XPC connection and MobileAsset inventory at app launch.
    func warmUp(targetLanguageCode: String = "zh-Hans") async {
        _ = await availability.supportedLanguages
        let targetCode = SupportedLanguages.codeSet.contains(targetLanguageCode) ? targetLanguageCode : "zh-Hans"
        let sourceCode = targetCode.hasPrefix("en") ? "zh-Hans" : "en"
        _ = await availability.status(
            from: Locale.Language(identifier: sourceCode),
            to: Locale.Language(identifier: targetCode)
        )
    }

    func status(from source: Locale.Language, to target: Locale.Language) async throws -> LanguageAvailability.Status {
        try await Self.resolveStatus(
            check: { await self.rawStatus(from: source, to: target) },
            warmUp: { await self.primeSupportedLanguages() }
        )
    }

    func status(for text: String, to target: Locale.Language) async throws -> LanguageAvailability.Status {
        try await Self.resolveStatus(
            check: { try await self.rawStatus(for: text, to: target) },
            warmUp: { await self.primeSupportedLanguages() }
        )
    }

    static func resolveStatus(
        check: @Sendable () async throws -> LanguageAvailability.Status,
        warmUp: @Sendable () async -> Void = {},
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        retryDelays: [Duration] = defaultRetryDelays
    ) async throws -> LanguageAvailability.Status {
        var status = try await check()
        guard status == .supported else { return status }

        await warmUp()
        for delay in retryDelays {
            try Task.checkCancellation()
            try await sleep(delay)
            try Task.checkCancellation()
            status = try await check()
            if status != .supported {
                return status
            }
        }
        return status
    }

    private func rawStatus(from source: Locale.Language, to target: Locale.Language) async -> LanguageAvailability.Status {
        await availability.status(from: source, to: target)
    }

    private func rawStatus(for text: String, to target: Locale.Language) async throws -> LanguageAvailability.Status {
        try await availability.status(for: text, to: target)
    }

    private func primeSupportedLanguages() async {
        _ = await availability.supportedLanguages
    }
}

// MARK: - Translation Bridge

/// Coordinates single-shot continuation resumption and hidden-window teardown on `@MainActor`,
/// preventing leaked continuations when cancellation races with SwiftUI view mounting.
@available(macOS 15.0, *)
@MainActor
private final class BridgeSession {
    private var continuation: CheckedContinuation<String, Error>?
    private var window: NSWindow?
    private var isFinished = false

    @discardableResult
    func attach(continuation: CheckedContinuation<String, Error>, window: NSWindow) -> Bool {
        if isFinished {
            window.contentView = nil
            window.close()
            continuation.resume(throwing: CancellationError())
            return false
        }
        self.continuation = continuation
        self.window = window
        return true
    }

    func finish(_ result: Result<String, Error>) {
        guard !isFinished else { return }
        isFinished = true
        let activeContinuation = continuation
        continuation = nil
        let activeWindow = window
        window = nil
        activeWindow?.contentView = nil
        activeWindow?.close()
        activeContinuation?.resume(with: result)
    }
}

@available(macOS 15.0, *)
private struct TranslationBridgeView: View {
    let text: String
    let configuration: TranslationSession.Configuration
    let onComplete: @MainActor (Result<String, Error>) -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(configuration) { session in
                do {
                    let response = try await session.translate(text)
                    onComplete(.success(response.targetText))
                } catch {
                    onComplete(.failure(error))
                }
            }
            .onDisappear {
                onComplete(.failure(TranslationError.translationSessionFailed))
            }
    }
}

// MARK: - Settings View

@available(macOS 15.0, *)
struct AppleTranslationSettingsView: View {
    var body: some View {
        Form {
            Section("Status") {
                Label("Available on this system (macOS 15+). No API key needed.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
            }

            Section("Language Packs") {
                LanguageDownloadView()
            }
        }
        .formStyle(.grouped)
    }
}

@available(macOS 15.0, *)
struct LanguageDownloadView: View {
    private enum PairStatus {
        case checking, installed, needsDownload, unsupported, unknown

        var label: String {
            switch self {
            case .checking: String(localized: "Checking…")
            case .installed: String(localized: "Installed")
            case .needsDownload: String(localized: "Needs download")
            case .unsupported: String(localized: "Unsupported")
            case .unknown: String(localized: "Unknown")
            }
        }

        var color: Color {
            self == .installed ? .green : .secondary
        }
    }

    static var languages: [(code: String, name: String)] { SupportedLanguages.all }

    @State private var selectedSource = "en"
    @State private var selectedTarget = "zh-Hans"
    @State private var pairStatus: PairStatus?
    @State private var isDownloading = false
    @State private var downloadConfiguration: TranslationSession.Configuration?

    private var selectionId: String { "\(selectedSource)-\(selectedTarget)" }

    private var isDownloadDisabled: Bool {
        if isDownloading { return true }
        switch pairStatus {
        case .installed, .unsupported, .checking, .none:
            return true
        case .needsDownload, .unknown:
            return false
        }
    }

    var body: some View {
        Group {
            Picker("From", selection: $selectedSource) {
                ForEach(Self.languages, id: \.code) { code, name in
                    Text(name).tag(code)
                }
            }

            Picker("To", selection: $selectedTarget) {
                ForEach(Self.languages, id: \.code) { code, name in
                    Text(name).tag(code)
                }
            }

            LabeledContent("Status") {
                HStack(spacing: 8) {
                    if pairStatus == .checking || isDownloading {
                        ProgressView()
                            .controlSize(.small)
                    }

                    if let pairStatus {
                        Text(pairStatus.label)
                            .font(.callout)
                            .foregroundStyle(pairStatus.color)
                    }

                    Button("Check & Download") {
                        isDownloading = true
                        downloadConfiguration = .init(
                            source: Locale.Language(identifier: selectedSource),
                            target: Locale.Language(identifier: selectedTarget)
                        )
                    }
                    .disabled(isDownloadDisabled)
                }
            }
        }
        .task(id: selectionId) {
            isDownloading = false
            downloadConfiguration = nil
            pairStatus = .checking
            let source = Locale.Language(identifier: selectedSource)
            let target = Locale.Language(identifier: selectedTarget)
            do {
                let status = try await AppleTranslationAvailability.shared.status(from: source, to: target)
                pairStatus = mapStatus(status)
            } catch is CancellationError {
                return
            } catch {
                pairStatus = .unknown
            }
        }
        .translationTask(downloadConfiguration) { session in
            defer {
                isDownloading = false
                downloadConfiguration = nil
            }
            do {
                try await session.prepareTranslation()
                pairStatus = .installed
            } catch {
                let source = Locale.Language(identifier: selectedSource)
                let target = Locale.Language(identifier: selectedTarget)
                let status = try? await AppleTranslationAvailability.shared.status(from: source, to: target)
                pairStatus = status.map(mapStatus) ?? .needsDownload
            }
        }
    }

    private func mapStatus(_ status: LanguageAvailability.Status) -> PairStatus {
        switch status {
        case .installed: .installed
        case .supported: .needsDownload
        case .unsupported: .unsupported
        @unknown default: .unknown
        }
    }
}
#endif
