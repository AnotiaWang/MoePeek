import Defaults
import SwiftUI
import Testing
@testable import MoePeek

@Suite(.serialized)
@MainActor
struct TranslationCoordinatorTests {
    @Test(arguments: ["Partial translation", ""])
    func keepsTruncatedResultCopyableOnlyWhenTranslationArrived(partial: String) async {
        let (stream, continuation) = AsyncThrowingStream<TranslationStreamEvent, Error>.makeStream()
        let provider = ReasoningTestProvider(stream: stream)
        let preferences = ProviderTestPreferences(enabled: [provider.id], onDemand: [], order: [provider.id])
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: preferences.registry(providers: [provider])
        )
        let slot = "\(provider.id):test-model"
        coordinator.translate("source")
        continuation.yield(.reasoning("checking context"))
        if !partial.isEmpty {
            continuation.yield(.content(partial))
        }
        continuation.finish(throwing: TranslationError.outputTokenLimitReached)

        #expect(await eventually { coordinator.allFinished })
        if partial.isEmpty {
            #expect(coordinator.providerStates[slot] == .error(message: TranslationError.outputTokenLimitReached.localizedDescription))
            #expect(coordinator.providerStates[slot]?.copyableText == nil)
        } else {
            #expect(coordinator.providerStates[slot] == .truncated(partial: partial))
            #expect(coordinator.providerStates[slot]?.copyableText == partial)
        }
    }

    @Test func reasoningStaysSeparateFromTheCopyableTranslation() async {
        let previousDisplay = Defaults[.reasoningDisplay]
        Defaults[.reasoningDisplay] = .status
        defer { Defaults[.reasoningDisplay] = previousDisplay }

        let (stream, continuation) = AsyncThrowingStream<TranslationStreamEvent, Error>.makeStream()
        defer { continuation.finish() }
        let provider = ReasoningTestProvider(stream: stream)
        let preferences = ProviderTestPreferences(enabled: [provider.id], onDemand: [], order: [provider.id])
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: preferences.registry(providers: [provider])
        )
        let slot = "\(provider.id):test-model"
        coordinator.translate("source")
        continuation.yield(.reasoning("checking context"))
        #expect(await eventually { coordinator.providerReasoning[slot]?.text == "checking context" })
        #expect(coordinator.providerStates[slot] == .translating)

        continuation.yield(.content("answer"))
        continuation.finish()
        #expect(await eventually { isCompleted(coordinator.providerStates[slot]) })
        #expect(coordinator.providerStates[slot] == .completed(text: "answer"))
        #expect(coordinator.providerReasoning[slot]?.duration != nil)
        coordinator.dismiss()
        #expect(coordinator.providerReasoning.isEmpty)
    }

    @Test func keepsOnDemandProviderIdleUntilRequestedAndResetsForNewText() async {
        let preferences = ProviderTestPreferences(
            enabled: ["automatic", "manual"],
            onDemand: ["manual"],
            order: ["automatic", "manual"]
        )

        let recorder = ProviderCallRecorder()
        let automatic = RecordingProvider(id: "automatic", recorder: recorder)
        let manual = RecordingProvider(id: "manual", recorder: recorder)
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: preferences.registry(providers: [automatic, manual])
        )

        coordinator.translate("first")

        #expect(coordinator.activeSlots.map(\.id) == ["automatic", "manual"])
        #expect(coordinator.providerStates["manual"] == .awaitingUser)
        #expect(!coordinator.copyResult(atDisplayIndex: 1))
        #expect(await eventually { isCompleted(coordinator.providerStates["automatic"]) })
        #expect(await recorder.count(for: "automatic") == 1)
        #expect(await recorder.count(for: "manual") == 0)
        #expect(coordinator.allFinished)

        coordinator.translateProvider(manual)

        #expect(!coordinator.allFinished)
        #expect(await eventually { isCompleted(coordinator.providerStates["manual"]) })
        #expect(await recorder.count(for: "manual") == 1)
        #expect(coordinator.allFinished)

        coordinator.translate("second")

        #expect(coordinator.providerStates["manual"] == .awaitingUser)
        #expect(await eventually { isCompleted(coordinator.providerStates["automatic"]) })
        #expect(await recorder.count(for: "automatic") == 2)
        #expect(await recorder.count(for: "manual") == 1)
    }

    @Test func appliesProviderSettingToEveryModelSlot() async {
        let preferences = ProviderTestPreferences(
            enabled: ["multi"],
            onDemand: ["multi"],
            order: ["multi"]
        )

        let recorder = ProviderCallRecorder()
        let provider = RecordingProvider(
            id: "multi",
            models: ["model-a", "model-b"],
            recorder: recorder
        )
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: preferences.registry(providers: [provider])
        )

        coordinator.translate("hello")

        #expect(coordinator.activeSlots.map(\.id) == ["multi:model-a", "multi:model-b"])
        #expect(coordinator.providerStates.values.allSatisfy { $0 == .awaitingUser })
        #expect(await recorder.allSlots().isEmpty)
        #expect(coordinator.allFinished)

        coordinator.translateProvider(coordinator.activeSlots[1])

        #expect(await eventually { isCompleted(coordinator.providerStates["multi:model-b"]) })
        #expect(await recorder.allSlots() == ["multi:model-b"])
        #expect(coordinator.providerStates["multi:model-a"] == .awaitingUser)
        #expect(coordinator.allFinished)
    }

    @Test func cancelledRequestCannotOverwriteNewOnDemandState() async {
        let preferences = ProviderTestPreferences(
            enabled: ["provider"],
            onDemand: [],
            order: ["provider"]
        )

        let recorder = ProviderCallRecorder()
        let provider = RecordingProvider(id: "provider", recorder: recorder)
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: preferences.registry(providers: [provider])
        )

        coordinator.translate("first")
        preferences.onDemand = ["provider"]
        coordinator.translate("second")
        await Task.yield()

        #expect(coordinator.providerStates["provider"] == .awaitingUser)
        #expect(await recorder.count(for: "provider") == 0)
        #expect(coordinator.allFinished)
    }

    @Test func retriesOnlyAnErroredProvider() async {
        let preferences = ProviderTestPreferences(
            enabled: ["flaky"],
            onDemand: [],
            order: ["flaky"]
        )

        let recorder = ProviderCallRecorder()
        let provider = RecordingProvider(id: "flaky", recorder: recorder, failsFirstAttempt: true)
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: preferences.registry(providers: [provider])
        )

        coordinator.translate("hello")

        #expect(await eventually { isError(coordinator.providerStates["flaky"]) })
        #expect(coordinator.allFinished)

        coordinator.retryProvider(provider)

        #expect(await eventually { isCompleted(coordinator.providerStates["flaky"]) })
        #expect(await recorder.count(for: "flaky") == 2)
        #expect(coordinator.allFinished)
    }

    @Test func restoresNormalizedSessionAndDropsAttachmentsAndUnfinishedReasoning() async {
        let previousDisplay = Defaults[.reasoningDisplay]
        Defaults[.reasoningDisplay] = .status
        defer { Defaults[.reasoningDisplay] = previousDisplay }

        let (completedStream, completedContinuation) = AsyncThrowingStream<TranslationStreamEvent, Error>.makeStream()
        let (inFlightStream, inFlightContinuation) = AsyncThrowingStream<TranslationStreamEvent, Error>.makeStream()
        defer {
            completedContinuation.finish()
            inFlightContinuation.finish()
        }

        let finishedProvider = ReasoningTestProvider(stream: completedStream, id: "finished")
        let streamingProvider = ReasoningTestProvider(stream: inFlightStream, id: "streaming")
        let preferences = ProviderTestPreferences(
            enabled: [finishedProvider.id, streamingProvider.id],
            onDemand: [],
            order: [finishedProvider.id, streamingProvider.id]
        )

        var restoreEnabled = true
        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: preferences.registry(providers: [finishedProvider, streamingProvider]),
            resolveSmart: { .manualInput },
            restoresLastResultOnEmptySmart: { restoreEnabled }
        )

        let attachment = SourceImageAttachment(id: "img-1", data: Data([1, 2, 3, 4]))
        coordinator.translate(
            document: RichSourceDocument(
                markdown: "Hello ![img-1](moepeek-attachment:img-1)",
                attachments: [attachment.id: attachment]
            )
        )

        let finishedSlot = "\(finishedProvider.id):test-model"
        let streamingSlot = "\(streamingProvider.id):test-model"

        completedContinuation.yield(.reasoning("done thinking"))
        completedContinuation.yield(.content("你好"))
        completedContinuation.finish()

        inFlightContinuation.yield(.reasoning("still thinking"))
        inFlightContinuation.yield(.content("部分"))

        #expect(await eventually {
            isCompleted(coordinator.providerStates[finishedSlot]) &&
                coordinator.providerStates[streamingSlot] == .streaming(partial: "部分")
        })

        coordinator.dismiss()
        #expect(coordinator.sourceText.isEmpty)
        #expect(coordinator.sourceAttachments.isEmpty)
        #expect(!coordinator.isRestoredSession)

        let outcome = await coordinator.translateSmart()
        #expect(outcome == .restoredLastResult)
        #expect(coordinator.isRestoredSession)
        #expect(coordinator.sourceText == "Hello ![img-1](moepeek-attachment:img-1)")
        #expect(coordinator.sourceAttachments.isEmpty)
        #expect(coordinator.providerStates[finishedSlot] == .completed(text: "你好"))
        #expect(coordinator.providerReasoning[finishedSlot]?.text == "done thinking")
        #expect(coordinator.providerReasoning[finishedSlot]?.duration != nil)
        #expect(coordinator.providerStates[streamingSlot] == .awaitingUser)
        #expect(coordinator.providerReasoning[streamingSlot] == nil)

        // Turning the preference off clears the cached session and falls back to blank manual input.
        coordinator.dismiss()
        restoreEnabled = false
        let disabledOutcome = await coordinator.translateSmart()
        #expect(disabledOutcome == .manualInput)
        #expect(!coordinator.isRestoredSession)
        #expect(coordinator.sourceText.isEmpty)
        #expect(coordinator.providerStates.isEmpty)
    }

    @Test func restoringFiltersOutDeletedProvidersAndCanReRunOnDemandSlot() async {
        let prevCustom = Defaults[.customProviders]
        let prevEnabled = Defaults[.enabledProviders]
        let prevOrder = Defaults[.providerOrder]
        let prevOnDemand = Defaults[.onDemandProviderIDs]
        defer {
            Defaults[.customProviders] = prevCustom
            Defaults[.enabledProviders] = prevEnabled
            Defaults[.providerOrder] = prevOrder
            Defaults[.onDemandProviderIDs] = prevOnDemand
        }

        let recorder = ProviderCallRecorder()
        let kept = RecordingProvider(id: "kept", recorder: recorder)
        let customDef = CustomProviderDefinition(
            name: "Temp Custom",
            defaultBaseURL: "https://example.invalid/v1",
            defaultModel: "gpt-4o-mini"
        )
        let preferences = ProviderTestPreferences(
            enabled: ["kept", customDef.id],
            onDemand: ["kept", customDef.id],
            order: ["kept", customDef.id]
        )
        let registry = preferences.registry(providers: [kept])
        registry.addCustomProvider(customDef)

        let coordinator = TranslationCoordinator(
            permissionManager: PermissionManager(),
            registry: registry,
            resolveSmart: { .manualInput },
            restoresLastResultOnEmptySmart: { true }
        )

        coordinator.translate("hello")
        #expect(coordinator.activeSlots.map(\.id) == ["kept", customDef.id])
        #expect(coordinator.providerStates["kept"] == .awaitingUser)
        coordinator.dismiss()

        // Deleting the custom provider while the popup is closed removes it from restored slots.
        registry.removeCustomProvider(id: customDef.id)

        let restoredOutcome = await coordinator.translateSmart()
        #expect(restoredOutcome == .restoredLastResult)
        #expect(coordinator.isRestoredSession)
        #expect(coordinator.activeSlots.map(\.id) == ["kept"])
        #expect(coordinator.providerStates["kept"] == .awaitingUser)
        #expect(coordinator.providerStates[customDef.id] == nil)

        // Triggering the restored awaitingUser slot runs fresh work and clears isRestoredSession.
        coordinator.translateProvider(kept)
        #expect(!coordinator.isRestoredSession)
        #expect(await eventually { isCompleted(coordinator.providerStates["kept"]) })
        #expect(await recorder.count(for: "kept") == 1)

        // Next dismiss persists the newly completed state.
        coordinator.dismiss()
        let secondRestore = await coordinator.translateSmart()
        #expect(secondRestore == .restoredLastResult)
        #expect(coordinator.providerStates["kept"] == .completed(text: "kept: hello"))
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private func isCompleted(_ state: TranslationCoordinator.ProviderState?) -> Bool {
        if case .some(.completed) = state { return true }
        return false
    }

    private func isError(_ state: TranslationCoordinator.ProviderState?) -> Bool {
        if case .some(.error) = state { return true }
        return false
    }
}

@MainActor
private final class ProviderTestPreferences {
    let enabled: Set<String>
    var onDemand: Set<String>
    let order: [String]

    init(enabled: Set<String>, onDemand: Set<String>, order: [String]) {
        self.enabled = enabled
        self.onDemand = onDemand
        self.order = order
    }

    func registry(providers: [any TranslationProvider]) -> TranslationProviderRegistry {
        TranslationProviderRegistry(
            providers: providers,
            enabledProviderIDs: { [self] in enabled },
            providerOrder: { [self] in order },
            onDemandProviderIDs: { [self] in onDemand }
        )
    }
}

private actor ProviderCallRecorder {
    private var slots: [String] = []

    func record(_ slot: String) -> Int {
        slots.append(slot)
        return slots.count { $0 == slot }
    }

    func count(for slot: String) -> Int {
        slots.count { $0 == slot }
    }

    func allSlots() -> [String] {
        slots
    }
}

private struct RecordingProvider: TranslationProvider {
    let id: String
    var models: [String] = []
    let recorder: ProviderCallRecorder
    var failsFirstAttempt = false

    var displayName: String { id }
    let iconSystemName = "character.bubble"
    let supportsStreaming = false
    let isAvailable = true
    var activeModels: [String] { models }
    @MainActor var isConfigured: Bool { true }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        stream(text: text, slot: id)
    }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        stream(text: text, slot: "\(id):\(model)")
    }

    @MainActor func makeSettingsView() -> AnyView {
        AnyView(EmptyView())
    }

    private func stream(text: String, slot: String) -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        singleResultStream {
            let attempt = await recorder.record(slot)
            if failsFirstAttempt, attempt == 1 {
                throw RecordingProviderError.failed
            }
            return "\(slot): \(text)"
        }
    }
}

private enum RecordingProviderError: Error {
    case failed
}

private struct ReasoningTestProvider: TranslationProvider {
    let stream: AsyncThrowingStream<TranslationStreamEvent, Error>
    var id = "reasoning-test"
    let displayName = "Reasoning Test"
    let iconSystemName = "brain"
    let supportsStreaming = true
    let supportsReasoning = true
    let isAvailable = true
    let activeModels = ["test-model"]
    @MainActor var isConfigured: Bool { true }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String)
        -> AsyncThrowingStream<TranslationStreamEvent, Error> {
        stream
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}
