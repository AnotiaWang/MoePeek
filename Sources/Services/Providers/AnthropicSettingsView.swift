import Defaults
import SwiftUI

/// Settings view for the Anthropic Claude provider.
struct AnthropicSettingsView: View {
    private static let maxTokensRange = 256 ... 128_000

    private let provider: AnthropicProvider
    private let metaService = ModelMetadataService.shared

    @State private var connectionManager = AnthropicConnectionManager()
    @State private var baseURLText: String
    @State private var apiKeyText: String
    @State private var modelText: String
    @State private var maxTokensValue: Int
    @State private var enabledModelsState: Set<String>

    init() {
        let p = AnthropicProvider()
        self.provider = p
        self._baseURLText = State(initialValue: Defaults[p.baseURLKey])
        self._apiKeyText = State(initialValue: Defaults[p.apiKeyKey])
        self._modelText = State(initialValue: Defaults[p.modelKey])
        self._maxTokensValue = State(initialValue: Defaults[p.maxTokensKey])
        self._enabledModelsState = State(initialValue: Defaults[p.enabledModelsKey])
    }

    private var model: Binding<String> {
        Binding(
            get: { modelText },
            set: {
                modelText = $0
                Defaults[provider.modelKey] = $0
            }
        )
    }

    private var maxTokensBinding: Binding<Int> {
        Binding(
            get: { maxTokensValue },
            set: { newValue in
                let clamped = min(max(newValue, Self.maxTokensRange.lowerBound), Self.maxTokensRange.upperBound)
                maxTokensValue = clamped
                Defaults[provider.maxTokensKey] = clamped
            }
        )
    }

    private var enabledModels: Binding<Set<String>> {
        Binding(
            get: { enabledModelsState },
            set: {
                enabledModelsState = $0
                Defaults[provider.enabledModelsKey] = $0
            }
        )
    }

    private var testStatus: ConnectionTestStatus? {
        switch connectionManager.testResult {
        case nil: nil
        case let .success(ms): .success(latencyMs: ms)
        case let .failure(message): .failure(message: message)
        }
    }

    var body: some View {
        Form {
            Section("API Configuration") {
                TextField("Base URL", text: $baseURLText, prompt: Text(verbatim: "https://api.anthropic.com"))
                    .autocorrectionDisabled()

                SecureField("API Key", text: $apiKeyText, prompt: Text(verbatim: "sk-ant-..."))
                    .autocorrectionDisabled()

                LabeledContent {
                    HStack(spacing: 6) {
                        TextField("", text: model, prompt: Text(verbatim: "claude-sonnet-4-5-20250929"))
                            .labelsHidden()
                            .autocorrectionDisabled()

                        ModelPickerAccessory(
                            isFetching: connectionManager.isFetchingModels,
                            models: connectionManager.fetchedModels,
                            isFetchDisabled: apiKeyText.isEmpty || baseURLText.isEmpty,
                            selectedModel: model
                        ) {
                            Task {
                                await connectionManager.fetchModels(baseURL: baseURLText, apiKey: apiKeyText)
                            }
                        }
                    }
                } label: {
                    Text("Default Model")
                    if enabledModels.wrappedValue.isEmpty {
                        Text("Used when no models are selected below.")
                    }
                }

                if let error = connectionManager.modelFetchError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LabeledContent {
                    HStack(spacing: 6) {
                        TextField("", value: maxTokensBinding, format: .number)
                            .labelsHidden()
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)

                        Stepper("", value: maxTokensBinding, in: Self.maxTokensRange, step: 256)
                            .labelsHidden()
                    }
                } label: {
                    Text("Max Tokens")
                    Text("Anthropic API requires max_tokens. Default: 4096.")
                }

                ReasoningEffortPicker(key: provider.reasoningEffortKey)

                ConnectionTestRow(
                    isTesting: connectionManager.isTestingConnection,
                    isDisabled: apiKeyText.isEmpty || baseURLText.isEmpty || model.wrappedValue.isEmpty,
                    status: testStatus
                ) {
                    Task {
                        await connectionManager.testConnection(
                            baseURL: baseURLText,
                            apiKey: apiKeyText,
                            model: model.wrappedValue
                        )
                    }
                }
            }

            Section("Parallel Models") {
                ParallelModelsList(
                    fetchedModels: connectionManager.fetchedModels,
                    enabledModels: enabledModels,
                    metaService: metaService,
                    defaultModel: modelText
                )
            }

            SystemPromptSection(key: provider.systemPromptKey)

            if let consoleURL = URL(string: "https://console.anthropic.com/settings/keys") {
                Section {
                    Link(destination: consoleURL) {
                        Label("Get API Key from Anthropic", systemImage: "arrow.up.right.square")
                    }
                    .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: baseURLText) { _, newValue in
            Defaults[provider.baseURLKey] = newValue
            connectionManager.clearModels()
        }
        .onChange(of: apiKeyText) { _, newValue in
            Defaults[provider.apiKeyKey] = newValue
            connectionManager.clearModels()
        }
        .onReceive(Defaults.publisher(provider.baseURLKey).map(\.newValue)) { newValue in
            if baseURLText != newValue { baseURLText = newValue }
        }
        .onReceive(Defaults.publisher(provider.apiKeyKey).map(\.newValue)) { newValue in
            if apiKeyText != newValue { apiKeyText = newValue }
        }
        .onReceive(Defaults.publisher(provider.modelKey).map(\.newValue)) { newValue in
            if modelText != newValue { modelText = newValue }
        }
        .onReceive(Defaults.publisher(provider.enabledModelsKey).map(\.newValue)) { newValue in
            if enabledModelsState != newValue { enabledModelsState = newValue }
        }
        .onReceive(Defaults.publisher(provider.maxTokensKey).map(\.newValue)) { newValue in
            if maxTokensValue != newValue { maxTokensValue = newValue }
        }
        .task {
            if connectionManager.fetchedModels.isEmpty,
               !apiKeyText.isEmpty, !baseURLText.isEmpty {
                await connectionManager.fetchModels(baseURL: baseURLText, apiKey: apiKeyText, silent: true)
            }
            await metaService.fetchIfNeeded()
        }
    }
}
