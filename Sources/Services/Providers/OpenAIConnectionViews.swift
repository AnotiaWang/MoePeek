import Defaults
import SwiftUI

// MARK: - Connection Test Primitives

/// Unified result status displayed by `ConnectionTestRow`.
enum ConnectionTestStatus: Equatable {
    case success(latencyMs: Int?)
    case failure(message: String)
}

/// Unified connection test layout: button + spinner on row 1, selectable result message on row 2.
struct ConnectionTestRow: View {
    let isTesting: Bool
    let isDisabled: Bool
    let status: ConnectionTestStatus?
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(action: action) {
                    Label("Test Connection", systemImage: "bolt.horizontal")
                }
                .disabled(isDisabled || isTesting)

                if isTesting {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if let status {
                switch status {
                case let .success(latencyMs):
                    if let latencyMs {
                        Label("Connection successful (\(latencyMs)ms)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                    } else {
                        Label("Connection successful", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                    }
                case let .failure(message):
                    Label(message, systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

/// Self-contained connection test row for providers that validate via a sample translation call.
struct ProviderConnectionTestRow<ResetKey: Equatable>: View {
    let isDisabled: Bool
    let resetKey: ResetKey
    let testAction: @Sendable () async throws -> Void

    @State private var isTesting = false
    @State private var status: ConnectionTestStatus?
    @State private var activeTask: Task<Void, Never>?

    var body: some View {
        ConnectionTestRow(
            isTesting: isTesting,
            isDisabled: isDisabled,
            status: status,
            action: runTest
        )
        .onChange(of: resetKey) { _, _ in
            reset()
        }
        .onDisappear {
            reset()
        }
    }

    private func runTest() {
        activeTask?.cancel()
        isTesting = true
        status = nil
        let action = testAction
        activeTask = Task {
            let start = ContinuousClock.now
            do {
                try await action()
                guard !Task.isCancelled else { return }
                let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                status = .success(latencyMs: ms)
            } catch {
                guard !Task.isCancelled else { return }
                status = .failure(message: error.localizedDescription)
            }
            isTesting = false
            activeTask = nil
        }
    }

    private func reset() {
        activeTask?.cancel()
        activeTask = nil
        isTesting = false
        status = nil
    }
}

/// Runs a minimal translation probe against any `TranslationProvider` to verify credentials & connectivity.
func probeTranslationProvider(_ provider: any TranslationProvider) async throws {
    var receivedContent = false
    for try await event in provider.translateStream("Hello", from: "en", to: "zh-Hans") {
        if case let .content(text) = event, !text.isEmpty {
            receivedContent = true
            break
        }
    }
    if !receivedContent {
        throw TranslationError.emptyResult
    }
}

// MARK: - Model Picker Accessory

/// Reusable trailing accessory for model text fields: fetch progress, model dropdown, or refresh button.
/// Uses `list.bullet` + `.menuIndicator(.visible)` to avoid double-chevron indicators on macOS.
struct ModelPickerAccessory: View {
    let isFetching: Bool
    let models: [String]
    let isFetchDisabled: Bool
    @Binding var selectedModel: String
    let onRefresh: () -> Void

    var body: some View {
        if isFetching {
            ProgressView()
                .controlSize(.small)
        } else if !models.isEmpty {
            HStack(spacing: 4) {
                Menu {
                    ForEach(models, id: \.self) { id in
                        Button(id) { selectedModel = id }
                    }
                } label: {
                    Label("Select fetched model", systemImage: "list.bullet")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .fixedSize()
                .help("Select fetched model")

                Button(action: onRefresh) {
                    Label("Refresh model list", systemImage: "arrow.clockwise.circle")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Refresh model list")
            }
        } else {
            Button(action: onRefresh) {
                Label("Fetch available models", systemImage: "arrow.clockwise.circle")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .disabled(isFetchDisabled)
            .help("Fetch available models")
        }
    }
}

/// Trailing accessory for OpenAI-compatible model fields.
struct ModelFetchAccessory: View {
    let connectionManager: OpenAIConnectionManager
    @Binding var model: String
    let baseURL: String
    let apiKey: String
    var extraHeaders: [String: String]? = nil

    var body: some View {
        ModelPickerAccessory(
            isFetching: connectionManager.isFetchingModels,
            models: connectionManager.fetchedModels,
            isFetchDisabled: apiKey.isEmpty || baseURL.isEmpty,
            selectedModel: $model
        ) {
            Task {
                await connectionManager.fetchModels(
                    baseURL: baseURL,
                    apiKey: apiKey,
                    extraHeaders: extraHeaders
                )
            }
        }
    }
}

/// Connection test control backed by `OpenAIConnectionManager`.
struct ConnectionTestView: View {
    let connectionManager: OpenAIConnectionManager
    let baseURL: String
    let apiKey: String
    let model: String
    var extraHeaders: [String: String]? = nil

    private var mappedStatus: ConnectionTestStatus? {
        switch connectionManager.testResult {
        case nil: nil
        case let .success(ms): .success(latencyMs: ms)
        case let .failure(message): .failure(message: message)
        }
    }

    var body: some View {
        ConnectionTestRow(
            isTesting: connectionManager.isTestingConnection,
            isDisabled: apiKey.isEmpty || baseURL.isEmpty || model.isEmpty,
            status: mappedStatus
        ) {
            Task {
                await connectionManager.testConnection(
                    baseURL: baseURL,
                    apiKey: apiKey,
                    model: model,
                    extraHeaders: extraHeaders
                )
            }
        }
    }
}

// MARK: - Reusable System Prompt Section

/// Shared System Prompt grouped form section with native styling and Reset to Default button.
struct SystemPromptSection: View {
    @Default private var prompt: String
    private let defaultPrompt: String

    init(key: Defaults.Key<String>) {
        self._prompt = Default(key)
        self.defaultPrompt = key.defaultValue
    }

    var body: some View {
        Section {
            TextEditor(text: $prompt)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 80, maxHeight: 140)
        } header: {
            HStack {
                Text("System Prompt")
                Spacer()
                Button("Reset to Default") {
                    prompt = defaultPrompt
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .disabled(prompt == defaultPrompt)
            }
        } footer: {
            Text("Use {targetLang} as a placeholder for the target language.")
        }
    }
}
