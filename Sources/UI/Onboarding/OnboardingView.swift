import Defaults
import SwiftUI

#if canImport(Translation)
@preconcurrency import Translation
#endif

/// Step-by-step onboarding view guiding users through required permissions and translation service setup.
struct OnboardingView: View {
    let permissionManager: PermissionManager
    let registry: TranslationProviderRegistry
    var onComplete: () -> Void

    @Default(.enabledProviders) private var enabledProviders
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @FocusState private var isOpenAISetupFocused: Bool

    @State private var currentPageIndex = 0
    @State private var movingForward = true
    @State private var hasRequestedAccessibility = false
    @State private var hasRequestedScreenRecording = false

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var stepAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.28)
    }

    private var stepTransition: AnyTransition {
        reduceMotion ? .opacity : .push(from: movingForward ? .trailing : .leading)
    }

    private var statusBadgeTransition: AnyTransition {
        reduceMotion ? .opacity : .scale.combined(with: .opacity)
    }

    private var openaiProvider: OpenAICompatibleProvider? {
        registry.providers.first { $0.id == "openai" } as? OpenAICompatibleProvider
    }

    private enum Page: Hashable {
        case welcome, accessibility, screenRecording
        case providerSelection, openaiSetup, appleTranslation
    }

    private var pages: [Page] {
        var result: [Page] = [.welcome, .accessibility, .screenRecording, .providerSelection]
        if enabledProviders.contains("openai"), openaiProvider != nil {
            result.append(.openaiSetup)
        }
        #if canImport(Translation)
        if #available(macOS 15.0, *),
           registry.providers.contains(where: { $0.id == "apple" }),
           enabledProviders.contains("apple") {
            result.append(.appleTranslation)
        }
        #endif
        return result
    }

    private var currentPage: Page {
        guard currentPageIndex < pages.count else { return pages.last ?? .welcome }
        return pages[currentPageIndex]
    }

    var body: some View {
        VStack(spacing: 0) {
            // Step content (top padding clears transparent fullSizeContentView traffic lights)
            Group {
                switch currentPage {
                case .welcome:
                    welcomeStep
                case .accessibility:
                    accessibilityStep
                case .screenRecording:
                    screenRecordingStep
                case .providerSelection:
                    providerSelectionStep
                case .openaiSetup:
                    openaiSetupStep
                case .appleTranslation:
                    appleTranslationStep
                }
            }
            .id(currentPage)
            .padding(.top, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(stepTransition)

            stepIndicator
                .padding(.bottom, 12)

            Divider()

            // Navigation buttons
            HStack {
                if currentPageIndex > 0 {
                    Button("Previous") {
                        goPrevious()
                    }
                    .controlSize(.large)
                }

                Spacer()

                navigationButtons
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 420, height: 520)
    }

    // MARK: - Step Indicator

    private var stepIndicator: some View {
        HStack(spacing: 6) {
            ForEach(Array(pages.indices), id: \.self) { index in
                Circle()
                    .fill(
                        index == currentPageIndex
                            ? Color.accentColor
                            : Color.secondary.opacity(isHighContrast ? 0.55 : 0.3)
                    )
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Step \(currentPageIndex + 1) of \(pages.count)"))
    }

    // MARK: - Navigation Buttons

    @ViewBuilder
    private var navigationButtons: some View {
        let isLast = currentPageIndex >= pages.count - 1

        switch currentPage {
        case .welcome:
            Button {
                goNext()
            } label: {
                Text("Begin Setup")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)

        case .accessibility:
            nextStepButton(
                title: "Next",
                isHighlighted: permissionManager.isAccessibilityGranted,
                action: goNext
            )

        case .screenRecording:
            nextStepButton(
                title: "Next",
                isHighlighted: permissionManager.isScreenRecordingGranted,
                action: goNext
            )

        case .providerSelection:
            nextStepButton(
                title: "Next",
                isHighlighted: !enabledProviders.isEmpty,
                isDisabled: enabledProviders.isEmpty,
                action: goNext
            )

        case .openaiSetup:
            HStack(spacing: 12) {
                Button("Skip") { goNext() }
                    .controlSize(.large)
                nextStepButton(
                    title: isLast ? "Get Started" : "Next",
                    isHighlighted: openaiProvider.map { !Defaults[$0.apiKeyKey].isEmpty } ?? false,
                    action: goNext
                )
            }

        case .appleTranslation:
            HStack(spacing: 12) {
                Button("Skip") { goNext() }
                    .controlSize(.large)
                nextStepButton(
                    title: "Get Started",
                    isHighlighted: true,
                    action: goNext
                )
            }
        }
    }

    private func goPrevious() {
        guard currentPageIndex > 0 else { return }
        movingForward = false
        withAnimation(stepAnimation) {
            currentPageIndex -= 1
        }
    }

    private func goNext() {
        let nextIndex = currentPageIndex + 1
        if nextIndex < pages.count {
            movingForward = true
            withAnimation(stepAnimation) {
                currentPageIndex = nextIndex
            }
        } else {
            Defaults[.hasCompletedOnboarding] = true
            onComplete()
        }
    }

    // MARK: - Steps

    private var welcomeStep: some View {
        VStack(spacing: 12) {
            Spacer()

            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)

            Text("MoePeek")
                .font(.title.bold())

            Text("Menu Bar Translation Tool")
                .font(.headline)
                .foregroundStyle(.secondary)

            Text("We'll walk you through granting permissions and choosing a translation service.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()
        }
        .padding(.horizontal, 28)
    }

    private var accessibilityStep: some View {
        permissionStep(
            icon: "hand.raised",
            title: "Accessibility Permission",
            description: "MoePeek needs accessibility permission to read your selected text. This is essential for text selection translation.",
            isGranted: permissionManager.isAccessibilityGranted,
            hasRequested: $hasRequestedAccessibility,
            onRequest: { permissionManager.requestAccessibility() },
            onOpenSettings: { permissionManager.openAccessibilitySettings() },
            listedHint: "MoePeek is now listed in Accessibility settings",
            footerHint: "Status updates automatically after granting"
        )
    }

    private var screenRecordingStep: some View {
        permissionStep(
            icon: "rectangle.dashed.badge.record",
            title: "Screen Recording Permission",
            description: "MoePeek needs screen recording permission for OCR screenshot translation to recognize text on screen.",
            isGranted: permissionManager.isScreenRecordingGranted,
            hasRequested: $hasRequestedScreenRecording,
            onRequest: { permissionManager.requestScreenRecording() },
            onOpenSettings: { permissionManager.openScreenRecordingSettings() },
            listedHint: "MoePeek is now listed in Screen Recording settings",
            footerHint: "Status updates automatically. If macOS prompts you to quit and reopen, please relaunch MoePeek for screen recording to take effect."
        )
    }

    // MARK: - Provider Selection Step

    /// Core providers shown during onboarding (subset of all available providers).
    private static let onboardingProviderIDs = ["openai", "google", "apple"]

    private var onboardingProviders: [any TranslationProvider] {
        Self.onboardingProviderIDs.compactMap { id in
            registry.providers.first { $0.id == id }
        }
    }

    private var providerSelectionStep: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "globe")
                .font(.system(size: 40))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            Text("Select Translation Service")
                .font(.title2.bold())

            Text("Enable at least one translation service.\nYou can enable multiple services for comparison.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            VStack(spacing: 10) {
                ForEach(onboardingProviders, id: \.id) { provider in
                    providerToggleRow(provider)
                }
            }
            .padding(.horizontal, 24)

            if enabledProviders.isEmpty {
                Text("Please select at least one translation service")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Text("More translation services available in Settings")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Spacer()
        }
    }

    private func providerToggleRow(_ provider: any TranslationProvider) -> some View {
        let isEnabled = enabledProviders.contains(provider.id)
        let rowFill: Color = isEnabled
            ? Color.accentColor.opacity(isHighContrast ? 0.16 : 0.08)
            : Color.secondary.opacity(isHighContrast ? 0.12 : 0.05)
        let rowStroke: Color = isEnabled
            ? Color.accentColor.opacity(isHighContrast ? 0.75 : 0.35)
            : (isHighContrast ? Color.primary.opacity(0.35) : Color.clear)

        return Button {
            var current = enabledProviders
            if current.contains(provider.id) {
                current.remove(provider.id)
            } else {
                current.insert(provider.id)
            }
            enabledProviders = current
        } label: {
            HStack(spacing: 12) {
                ProviderIconView(provider: provider, font: .title3, size: 28)
                    .foregroundStyle(isEnabled ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName)
                        .font(.headline)
                    Text(providerDescription(for: provider.id))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isEnabled ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(rowFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(rowStroke, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isEnabled ? .isSelected : [])
    }

    private func providerDescription(for id: String) -> String {
        switch id {
        case "openai": String(localized: "OpenAI-compatible API, requires API Key")
        case "openrouter": String(localized: "Unified API for 200+ models, requires API Key")
        case "google": String(localized: "Free, no API Key needed")
        case "apple": String(localized: "Built-in system translation, no API Key needed (macOS 15+)")
        default: ""
        }
    }

    // MARK: - OpenAI Setup Step

    private var openaiSetupStep: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    Spacer(minLength: 8)

                    Image(systemName: "key")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)

                    Text("Configure OpenAI API")
                        .font(.title2.bold())

                    Text("Enter your API configuration to use the OpenAI translation service.\nYou can also configure this later in Settings.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)

                    if let provider = openaiProvider {
                        OpenAIConfigFields(provider: provider, compact: true)
                            .focused($isOpenAISetupFocused)
                            .padding(.horizontal, 32)
                    }

                    Spacer(minLength: 8)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .task {
            await Task.yield()
            isOpenAISetupFocused = true
        }
    }

    // MARK: - Apple Translation Step

    @ViewBuilder
    private var appleTranslationStep: some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            appleTranslationContent
        } else {
            EmptyView()
        }
        #else
        EmptyView()
        #endif
    }

    #if canImport(Translation)
    @available(macOS 15.0, *)
    private var appleTranslationContent: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "translate")
                .font(.system(size: 40))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            Text("Apple Translation Language Packs")
                .font(.title2.bold())
                .multilineTextAlignment(.center)

            Text("Apple Translation requires language packs for offline translation.\nSelect a language pair and download, or do it later in Settings.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            OnboardingLanguageDownloadView()
                .padding(.horizontal, 24)

            Spacer()
        }
    }
    #endif

    // MARK: - Helpers

    @ViewBuilder
    private func nextStepButton(
        title: LocalizedStringKey,
        isHighlighted: Bool,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        if isHighlighted {
            Button(action: action) { Text(title) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isDisabled)
                .keyboardShortcut(.defaultAction)
        } else {
            Button(action: action) { Text(title) }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isDisabled)
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Shared Permission Step Layout

    private func permissionStep(
        icon: String,
        title: LocalizedStringKey,
        description: LocalizedStringKey,
        isGranted: Bool,
        hasRequested: Binding<Bool>,
        onRequest: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        listedHint: LocalizedStringKey,
        footerHint: LocalizedStringKey
    ) -> some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(isGranted ? .green : .secondary)
                .accessibilityHidden(true)

            Text(title)
                .font(.title2.bold())

            Text(description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)

            if isGranted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                    .transition(statusBadgeTransition)
            } else if !hasRequested.wrappedValue {
                Button("Request Permission") {
                    hasRequested.wrappedValue = true
                    onRequest()
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
            } else {
                VStack(spacing: 8) {
                    Button("Open System Settings…") {
                        onOpenSettings()
                    }
                    .controlSize(.large)

                    Text(listedHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(footerHint)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)

            Spacer()
        }
        .animation(stepAnimation, value: isGranted)
        .animation(stepAnimation, value: hasRequested.wrappedValue)
    }
}

// MARK: - Onboarding Language Download View

#if canImport(Translation)
@available(macOS 15.0, *)
private struct OnboardingLanguageDownloadView: View {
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

        var iconName: String {
            switch self {
            case .installed: "checkmark.circle.fill"
            case .unsupported: "exclamationmark.triangle.fill"
            default: "info.circle"
            }
        }

        var color: Color {
            switch self {
            case .installed: .green
            case .unsupported: .orange
            default: .secondary
            }
        }
    }

    @State private var selectedSource = "en"
    @State private var selectedTarget = "zh-Hans"
    @State private var pairStatus: PairStatus?
    @State private var isDownloading = false
    @State private var downloadConfiguration: TranslationSession.Configuration?

    private var selectionId: String { "\(selectedSource)-\(selectedTarget)" }

    private var isDownloadButtonDisabled: Bool {
        if isDownloading { return true }
        switch pairStatus {
        case .checking, .installed, .unsupported, nil:
            return true
        case .needsDownload, .unknown:
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("Source Language", selection: $selectedSource) {
                    ForEach(SupportedLanguages.all, id: \.code) { code, name in
                        Text(name).tag(code)
                    }
                }
                .labelsHidden()

                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Picker("Target Language", selection: $selectedTarget) {
                    ForEach(SupportedLanguages.all, id: \.code) { code, name in
                        Text(name).tag(code)
                    }
                }
                .labelsHidden()
            }

            HStack(spacing: 8) {
                Button("Check & Download") {
                    isDownloading = true
                    downloadConfiguration = .init(
                        source: Locale.Language(identifier: selectedSource),
                        target: Locale.Language(identifier: selectedTarget)
                    )
                }
                .controlSize(.small)
                .disabled(isDownloadButtonDisabled)

                if isDownloading {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Checking…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if pairStatus == .checking {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Checking…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if let pairStatus {
                    Label(pairStatus.label, systemImage: pairStatus.iconName)
                        .font(.callout)
                        .foregroundStyle(pairStatus.color)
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
