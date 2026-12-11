import Foundation

/// Per-request facts a provider needs but the `TranslationProvider` protocol does not carry.
/// The coordinator sets them with `withValue` around each provider task; providers read them
/// while building prompts. Unstructured `Task {}` inside providers inherits the value.
enum TranslationRequestContext {
    @TaskLocal static var sourceIsMarkdown = false
    /// Optional multi-turn chat messages built by `PromptBuilder` (M3).
    /// When `nil` or empty, LLM providers fall back to their legacy 2-message `[system, user]` path.
    @TaskLocal static var chatMessages: [AIChatMessage]?

    static let markdownPromptAddendum = """
    The input is Markdown. Preserve its structure and inline formatting in the translation. \
    Keep every image reference such as ![img-1](moepeek-attachment:img-1) exactly as written, in its original position.
    """
}

extension TranslationProvider {
    /// Fills `{targetLang}` and appends the Markdown instruction when the source is Markdown.
    func resolveSystemPrompt(template: String, targetLang: String) -> String {
        var prompt = template.replacingOccurrences(
            of: "{targetLang}",
            with: SupportedLanguages.englishName(for: targetLang)
        )
        if TranslationRequestContext.sourceIsMarkdown {
            prompt += "\n\n" + TranslationRequestContext.markdownPromptAddendum
        }
        return prompt
    }

    /// Resolves the ordered chat messages for LLM providers.
    /// Uses `TranslationRequestContext.chatMessages` when non-empty (ensuring `markdownPromptAddendum`
    /// is attached when `sourceIsMarkdown` is true), otherwise falls back to `[system, user]`.
    func resolveChatMessages(
        systemPromptTemplate: String,
        text: String,
        targetLang: String
    ) -> [AIChatMessage] {
        if var messages = TranslationRequestContext.chatMessages, !messages.isEmpty {
            if TranslationRequestContext.sourceIsMarkdown {
                let addendum = TranslationRequestContext.markdownPromptAddendum
                if let systemIndex = messages.firstIndex(where: { $0.role == .system }) {
                    if !messages[systemIndex].content.contains(addendum) {
                        messages[systemIndex] = AIChatMessage(
                            role: .system,
                            content: messages[systemIndex].content + "\n\n" + addendum
                        )
                    }
                } else {
                    messages.insert(AIChatMessage(role: .system, content: addendum), at: 0)
                }
            }
            return messages
        }

        let systemPrompt = resolveSystemPrompt(template: systemPromptTemplate, targetLang: targetLang)
        return [
            AIChatMessage(role: .system, content: systemPrompt),
            AIChatMessage(role: .user, content: text),
        ]
    }

    /// LLM-style providers follow formatting instructions; machine translation APIs cannot.
    var acceptsMarkdownInput: Bool {
        category == .llm || category == .custom
    }
}
