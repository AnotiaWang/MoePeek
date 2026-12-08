import Defaults
import Foundation
import SwiftUI

/// Configuration that captures the differences between LM Studio and Ollama settings views.
struct LocalLLMSettingsConfig {
    let baseURLPlaceholder: String
    let serverCheckPath: String
    let providerName: String
    let downloadURL: String
    let downloadLabel: String
}

/// Shared settings view for local LLM providers (LM Studio, Ollama).
/// Renders a native macOS Grouped Form with separate sections for API config,
/// parallel models, system prompt, and a download link.
struct LocalLLMSettingsView: View {
    let config: LocalLLMSettingsConfig
    let baseURLKey: Defaults.Key<String>
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let systemPromptKey: Defaults.Key<String>
    let reasoningEffortKey: Defaults.Key<ReasoningEffort>
    let fetchModelsFromProvider: () async throws -> [String]

    @State private var availableModels: [String] = []
    @State private var isFetchingModels = false
    @State private var modelFetchError: String?
    @State private var isTestingConnection = false
    @State private var testStatus: ConnectionTestStatus?
    @State private var baseURLText: String
    @State private var modelText: String
    @State private var enabledModelsState: Set<String>
    private let metaService = ModelMetadataService.shared

    init(
        config: LocalLLMSettingsConfig,
        baseURLKey: Defaults.Key<String>,
        modelKey: Defaults.Key<String>,
        enabledModelsKey: Defaults.Key<Set<String>>,
        systemPromptKey: Defaults.Key<String>,
        reasoningEffortKey: Defaults.Key<ReasoningEffort>,
        fetchModels: @escaping () async throws -> [String]
    ) {
        self.config = config
        self.baseURLKey = baseURLKey
        self.modelKey = modelKey
        self.enabledModelsKey = enabledModelsKey
        self.systemPromptKey = systemPromptKey
        self.reasoningEffortKey = reasoningEffortKey
        self.fetchModelsFromProvider = fetchModels
        self._baseURLText = State(initialValue: Defaults[baseURLKey])
        self._modelText = State(initialValue: Defaults[modelKey])
        self._enabledModelsState = State(initialValue: Defaults[enabledModelsKey])
    }

    private var model: Binding<String> {
        Binding(
            get: { modelText },
            set: {
                modelText = $0
                Defaults[modelKey] = $0
            }
        )
    }

    private var enabledModels: Binding<Set<String>> {
        Binding(
            get: { enabledModelsState },
            set: {
                enabledModelsState = $0
                Defaults[enabledModelsKey] = $0
            }
        )
    }

    var body: some View {
        Form {
            Section("API Configuration") {
                TextField("Base URL", text: $baseURLText, prompt: Text(verbatim: config.baseURLPlaceholder))
                    .autocorrectionDisabled()

                LabeledContent {
                    HStack(spacing: 6) {
                        TextField("", text: model, prompt: Text("Model name"))
                            .labelsHidden()
                            .autocorrectionDisabled()

                        ModelPickerAccessory(
                            isFetching: isFetchingModels,
                            models: availableModels,
                            isFetchDisabled: baseURLText.isEmpty,
                            selectedModel: model
                        ) {
                            Task { await fetchModels() }
                        }
                    }
                } label: {
                    Text("Default Model")
                    if enabledModels.wrappedValue.isEmpty {
                        Text("Used when no models are selected below.")
                    }
                }

                if let error = modelFetchError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ReasoningEffortPicker(key: reasoningEffortKey)

                ConnectionTestRow(
                    isTesting: isTestingConnection,
                    isDisabled: baseURLText.isEmpty,
                    status: testStatus
                ) {
                    Task { await testConnection() }
                }
            }

            Section {
                ParallelModelsList(
                    fetchedModels: availableModels,
                    enabledModels: enabledModels,
                    metaService: metaService,
                    defaultModel: modelText
                )
            } header: {
                Text("Parallel Models")
            } footer: {
                if !enabledModels.wrappedValue.isEmpty {
                    Label(
                        "Running multiple local models in parallel requires sufficient VRAM. \(config.providerName) may swap models causing increased latency.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                }
            }

            SystemPromptSection(key: systemPromptKey)

            if let downloadURL = URL(string: config.downloadURL) {
                Section {
                    Link(destination: downloadURL) {
                        Label(config.downloadLabel, systemImage: "arrow.up.right.square")
                    }
                    .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: baseURLText) { _, newValue in
            Defaults[baseURLKey] = newValue
            availableModels = []
            modelFetchError = nil
            testStatus = nil
        }
        .onReceive(Defaults.publisher(baseURLKey).map(\.newValue)) { newValue in
            if baseURLText != newValue { baseURLText = newValue }
        }
        .onReceive(Defaults.publisher(modelKey).map(\.newValue)) { newValue in
            if modelText != newValue { modelText = newValue }
        }
        .onReceive(Defaults.publisher(enabledModelsKey).map(\.newValue)) { newValue in
            if enabledModelsState != newValue { enabledModelsState = newValue }
        }
        .task {
            if availableModels.isEmpty, !baseURLText.isEmpty {
                await fetchModels(silent: true)
            }
            await metaService.fetchIfNeeded()
        }
    }

    // MARK: - Actions

    @MainActor
    private func testConnection() async {
        isTestingConnection = true
        testStatus = nil
        defer { isTestingConnection = false }
        let trimmed = baseURLText.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let pingURL = URL(string: "\(trimmed)\(config.serverCheckPath)") else {
            testStatus = .failure(message: String(localized: "Invalid URL"))
            return
        }
        var request = URLRequest(url: pingURL)
        request.timeoutInterval = 3
        let start = ContinuousClock.now
        do {
            let (_, response) = try await translationURLSession.data(for: request)
            let elapsed = Int((ContinuousClock.now - start) / .milliseconds(1))
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                testStatus = .success(latencyMs: elapsed)
            } else {
                testStatus = .failure(message: String(localized: "Server returned non-200 status"))
            }
        } catch {
            testStatus = .failure(message: error.localizedDescription)
        }
    }

    @MainActor
    private func fetchModels(silent: Bool = false) async {
        isFetchingModels = true
        modelFetchError = nil
        defer { isFetchingModels = false }
        do {
            availableModels = try await fetchModelsFromProvider()
            if !availableModels.isEmpty, modelText.isEmpty {
                model.wrappedValue = availableModels[0]
            }
        } catch {
            if !silent {
                modelFetchError = error.localizedDescription
            }
        }
    }
}
