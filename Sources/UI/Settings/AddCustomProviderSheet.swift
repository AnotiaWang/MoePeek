import Defaults
import SwiftUI

struct AddCustomProviderSheet: View {
    private enum Field: Hashable {
        case name
        case baseURL
        case defaultModel
        case apiKey
    }

    let registry: TranslationProviderRegistry
    @Binding var selectedProviderID: String?
    @Environment(\.dismiss) private var dismiss

    @FocusState private var focusedField: Field?

    @State private var name = ""
    @State private var baseURL = ""
    @State private var defaultModel = ""
    @State private var apiKey = ""

    private var baseURLValidationError: String? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard let scheme = URL(string: trimmed)?.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return String(localized: "Base URL must start with http:// or https://.")
        }
        return nil
    }

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !baseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && baseURLValidationError == nil
            && !defaultModel.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Add Custom Provider")
                .font(.headline)
                .padding(.top, 18)
                .padding(.bottom, 6)

            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text(verbatim: "My API"))
                        .focused($focusedField, equals: .name)
                    TextField("Base URL", text: $baseURL, prompt: Text(verbatim: "https://api.example.com/v1"))
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .baseURL)
                    TextField("Default Model", text: $defaultModel, prompt: Text(verbatim: "gpt-4o-mini"))
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .defaultModel)
                    SecureField("API Key", text: $apiKey, prompt: Text(verbatim: "sk-... (Optional)"))
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .apiKey)
                } footer: {
                    if let error = baseURLValidationError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { addProvider() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 400)
        .task {
            focusedField = .name
        }
    }

    private func addProvider() {
        let def = CustomProviderDefinition(
            name: name.trimmingCharacters(in: .whitespaces),
            defaultBaseURL: baseURL.trimmingCharacters(in: .whitespaces),
            defaultModel: defaultModel.trimmingCharacters(in: .whitespaces)
        )
        registry.addCustomProvider(def)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespaces)
        if !trimmedKey.isEmpty,
           let oai = registry.provider(withID: def.id) as? OpenAICompatibleProvider {
            Defaults[oai.apiKeyKey] = trimmedKey
        }
        selectedProviderID = def.id
        dismiss()
    }
}
