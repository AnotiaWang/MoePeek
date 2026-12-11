import AppKit
import Defaults
import KeyboardShortcuts
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct GeneralSettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @Default(.isAutoDetectEnabled) private var isAutoDetectEnabled
    @Default(.smartTranslationUsesClipboardFallback) private var smartTranslationUsesClipboardFallback
    @Default(.smartTranslationRestoresLastResult) private var smartTranslationRestoresLastResult
    @Default(.textDetectionMode) private var textDetectionMode
    @Default(.triggerActivationMode) private var triggerActivationMode
    @Default(.showInDock) private var showInDock
    @Default(.popupDefaultWidth) private var popupDefaultWidth
    @Default(.popupDefaultHeight) private var popupDefaultHeight
    @Default(.popupFontSize) private var popupFontSize
    @Default(.popupFontName) private var popupFontName
    @Default(.renderMarkdownResults) private var renderMarkdownResults
    @Default(.reasoningDisplay) private var reasoningDisplay
    @Default(.captureRichText) private var captureRichText
    @Default(.enableAIDictionary) private var enableAIDictionary
    @Default(.enableAISentence) private var enableAISentence
    @Default(.automaticWordSegmentation) private var automaticWordSegmentation
    @Default(.removeCodeCommentSymbols) private var removeCodeCommentSymbols
    @Default(.replaceNewlineWithSpace) private var replaceNewlineWithSpace
    @Default(.popupRememberPosition) private var popupRememberPosition
    @Default(.sourceLanguage) private var sourceLanguage
    @Default(.detectionConfidenceThreshold) private var confidenceThreshold
    @Default(.appLanguage) private var appLanguage
    @Default(.menuBarIconStyle) private var menuBarIconStyle
    @Default(.menuBarCustomIconSource) private var menuBarCustomIconSource
    @Default(.menuBarCustomSymbolName) private var menuBarCustomSymbolName
    @Default(.menuBarCustomIconIsTemplate) private var menuBarCustomIconIsTemplate
    @Default(.menuBarCustomIconRevision) private var menuBarCustomIconRevision

    @State private var iconImportError: String?
    @State private var showingIconResetConfirm = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var showRestartAlert = false
    @State private var availableFonts = NSFontManager.shared.availableFontFamilies

    private var textDetectionModeDescription: String {
        switch textDetectionMode {
        case .conservative:
            String(localized: "Uses Accessibility API only. Most compatible with remote desktops and virtual machines, but may not detect text in some apps.")
        case .standard:
            String(localized: "Uses Accessibility API + AppleScript (Safari). Covers most apps without simulating keystrokes.")
        case .full:
            String(localized: "Uses all detection methods including ⌘C simulation. Best coverage, but may interfere with remote desktop apps and keyboard shortcut recording.")
        }
    }

    private var controlBorderColor: Color {
        colorSchemeContrast == .increased ? Color(nsColor: .tertiaryLabelColor) : Color(nsColor: .separatorColor)
    }

    var body: some View {
        Form {
            Section {
                GlobalShortcutRecorder("Smart Translation", name: .smartTranslation)
                Toggle("Use clipboard as a Smart Translation fallback", isOn: $smartTranslationUsesClipboardFallback)
                Toggle("Show last translation when nothing is new", isOn: $smartTranslationRestoresLastResult)
                GlobalShortcutRecorder("Selection Translation", name: .translateSelection)
                GlobalShortcutRecorder("Screenshot OCR", name: .ocrScreenshot)
                GlobalShortcutRecorder("Silent OCR", name: .silentOCR)
                GlobalShortcutRecorder("Manual Translation", name: .inputTranslation)
                GlobalShortcutRecorder("Clipboard Translation", name: .clipboardTranslation)
            } header: {
                Text("Global Shortcuts")
            } footer: {
                Text("Smart Translation uses selected content first. If nothing is selected, it checks the clipboard when fallback is enabled; otherwise it restores your last translation (if turned on) or opens manual input.")
            }

            Section {
                LocalShortcutRecorder()
            } header: {
                Text("Popup Shortcuts")
            } footer: {
                Text("Active only while the translation popup is focused.")
            }

            Section("General") {
                Picker("App Language", selection: $appLanguage) {
                    ForEach(AppLanguage.allCases, id: \.self) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .onChange(of: appLanguage) { _, newValue in
                    if newValue == .system {
                        UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                    } else {
                        UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
                    }
                    UserDefaults.standard.synchronize()
                    showRestartAlert = true
                }

                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        do {
                            if newValue {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = !newValue
                        }
                    }

                Toggle("Show Dock icon", isOn: $showInDock)
                    .onChange(of: showInDock) { _, newValue in
                        NSApp.setActivationPolicy(newValue ? .regular : .accessory)
                        if !newValue {
                            NSApp.activate()
                        }
                    }
            }

            Section {
                Picker("Style", selection: $menuBarIconStyle) {
                    Text("Filled").tag(MenuBarIconStyle.filled)
                    Text("Custom").tag(MenuBarIconStyle.custom)
                }
                .pickerStyle(.segmented)

                if menuBarIconStyle == .custom {
                    Picker("Source", selection: $menuBarCustomIconSource) {
                        Text("SF Symbol").tag(MenuBarCustomIconSource.symbol)
                        Text("Upload").tag(MenuBarCustomIconSource.image)
                    }
                    .pickerStyle(.segmented)

                    switch menuBarCustomIconSource {
                    case .symbol:
                        menuBarSymbolControls
                    case .image:
                        menuBarCustomIconControls
                    }
                }
            } header: {
                Text("Menu Bar Icon")
            } footer: {
                menuBarIconFooter
            }

            Section("Translation") {
                TargetLanguageSettingsView()

                Toggle("Show floating icon on text selection", isOn: $isAutoDetectEnabled)

                if isAutoDetectEnabled {
                    Picker("Floating Icon Activation", selection: $triggerActivationMode) {
                        Text("Hover").tag(TriggerActivationMode.hover)
                        Text("Click").tag(TriggerActivationMode.click)
                    }

                    Picker(selection: $textDetectionMode) {
                        Text("Conservative").tag(TextDetectionMode.conservative)
                        Text("Standard").tag(TextDetectionMode.standard)
                        Text("Full").tag(TextDetectionMode.full)
                    } label: {
                        Text("Text Detection Mode")
                        Text(textDetectionModeDescription)
                    }
                }

                Toggle(isOn: $captureRichText) {
                    Text("Capture rich text and images")
                    Text("Copies the selection with ⌘C to keep formatting and images from apps like Word. LLM providers translate it as Markdown; other providers receive plain text.")
                }

                if captureRichText, textDetectionMode != .full {
                    Label("Selection capture needs the Full text detection mode. Clipboard translation is not affected.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Toggle(isOn: $enableAIDictionary) {
                    Text("AI Dictionary for words & phrases")
                    Text("LLM services return structured pronunciation, definitions, etymology, and examples for single words, short phrases, and abbreviations.")
                }

                Toggle(isOn: $enableAISentence) {
                    Text("AI Sentence breakdown")
                    Text("LLM services return literal translation, key vocabulary, grammar analysis, and free translation for short English sentences.")
                }

                Toggle(isOn: $automaticWordSegmentation) {
                    Text("Split code identifiers")
                    Text("Automatically splits camelCase and snake_case identifiers into words (e.g. parseJSONData → parse JSON Data).")
                }

                Toggle(isOn: $removeCodeCommentSymbols) {
                    Text("Strip code comment symbols")
                    Text("Removes //, #, and /* ... */ prefixes and merges wrapped comment lines.")
                }

                Toggle(isOn: $replaceNewlineWithSpace) {
                    Text("Replace line breaks with spaces")
                    Text("Joins wrapped plain-text lines into a single paragraph (useful for PDFs).")
                }
            } header: {
                Text("Smart Query & Input")
            } footer: {
                Text("AI Dictionary and Sentence modes apply to LLM services using the default system prompt; traditional translation services always output plain translations.")
            }

            Section {
                Picker("Source Language", selection: $sourceLanguage) {
                    Text("Auto Detect").tag("auto")
                    ForEach(SupportedLanguages.all, id: \.code) { code, name in
                        Text(name).tag(code)
                    }
                }

                if sourceLanguage == "auto" {
                    LabeledContent("Detection Sensitivity") {
                        HStack(spacing: 8) {
                            Slider(value: $confidenceThreshold, in: 0.1...0.8, step: 0.1)
                                .labelsHidden()
                            Text(String(format: "%.1f", confidenceThreshold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                }
            } header: {
                Text("Language Detection")
            } footer: {
                if sourceLanguage == "auto" {
                    Text("Lower = more aggressive detection (may be inaccurate); Higher = more conservative (may return unknown)")
                }
            }

            Section("Popup Panel") {
                Picker("Show Reasoning", selection: $reasoningDisplay) {
                    Text("Off").tag(ReasoningDisplay.off)
                    Text("Status Only").tag(ReasoningDisplay.status)
                    Text("Live Preview").tag(ReasoningDisplay.livePreview)
                }

                Toggle("Remember last popup position", isOn: $popupRememberPosition)

                LabeledContent("Default Width") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(popupDefaultWidth) },
                                set: { popupDefaultWidth = Int($0) }
                            ),
                            in: 280...800,
                            step: 10
                        )
                        .labelsHidden()
                        Text(verbatim: "\(popupDefaultWidth) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }

                LabeledContent("Default Height") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(popupDefaultHeight) },
                                set: { popupDefaultHeight = Int($0) }
                            ),
                            in: 200...800,
                            step: 10
                        )
                        .labelsHidden()
                        Text(verbatim: "\(popupDefaultHeight) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }

                LabeledContent("Font Size") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(popupFontSize) },
                                set: { popupFontSize = Int($0) }
                            ),
                            in: 12...24,
                            step: 1
                        )
                        .labelsHidden()
                        Text(verbatim: "\(popupFontSize) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }

                Picker("Font", selection: $popupFontName) {
                    Text("System Default")
                        .tag("")
                    Divider()
                    ForEach(availableFonts, id: \.self) { family in
                        Text(family)
                            .tag(family)
                    }
                }

                Toggle("Render Markdown in results", isOn: $renderMarkdownResults)
            }
        }
        .formStyle(.grouped)
        .alert("App Language", isPresented: $showRestartAlert) {
            Button("Restart Now") { AppRelaunch.relaunch() }
            Button("Later", role: .cancel) { }
        } message: {
            Text("Changing language requires restarting the app.")
        }
        .alert(
            "Could not load icon",
            isPresented: Binding(
                get: { iconImportError != nil },
                set: { if !$0 { iconImportError = nil } }
            ),
            actions: { Button("OK", role: .cancel) { iconImportError = nil } },
            message: { Text(iconImportError ?? "") }
        )
        .confirmationDialog(
            "Remove custom menu bar icon?",
            isPresented: $showingIconResetConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                MenuBarIconStore.removeCustomIcon()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("The uploaded image will be deleted. You can choose another image any time.")
        }
    }

    // MARK: - Menu Bar Icon Controls

    @ViewBuilder
    private var menuBarIconFooter: some View {
        if menuBarIconStyle == .custom {
            switch menuBarCustomIconSource {
            case .symbol:
                Text("Tip: open the SF Symbols app from Apple to browse all available names, then paste one above. Names are case-sensitive.")
            case .image:
                VStack(alignment: .leading, spacing: 4) {
                    Text("Requirements: PNG, JPG, SVG, PDF, TIFF, or ICNS, up to 2 MB. Recommended 36×36 px (18 pt @2x) with transparent background. For template mode, ship a monochrome image — black on transparent, alpha controls visibility.")
                    Text("Need inspiration? Browse free icons on [Iconify](https://icon-sets.iconify.design/?query=translate) — download an SVG or PNG and upload it here.")
                        .tint(.accentColor)
                }
            }
        }
    }

    @ViewBuilder
    private var menuBarSymbolControls: some View {
        let isValid = isValidSymbol(menuBarCustomSymbolName)
        let previewName = isValid ? menuBarCustomSymbolName : MenuBarIconCatalog.defaultSymbol

        LabeledContent("Symbol") {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                    Image(systemName: previewName)
                        .font(.system(size: 16))
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(controlBorderColor, lineWidth: colorSchemeContrast == .increased ? 1 : 0.5)
                )
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)

                TextField(
                    "",
                    text: $menuBarCustomSymbolName,
                    prompt: Text(verbatim: MenuBarIconCatalog.defaultSymbol)
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .frame(maxWidth: .infinity)

                Image(systemName: isValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(isValid ? .green : .orange)
                    .help(isValid
                        ? String(localized: "Symbol exists on this system.")
                        : String(localized: "Symbol not found. Falling back to default."))
                    .accessibilityLabel(isValid
                        ? Text("Symbol exists on this system.")
                        : Text("Symbol not found. Falling back to default."))
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            Text("Presets")
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6),
                spacing: 8
            ) {
                ForEach(MenuBarIconCatalog.presets, id: \.self) { name in
                    let isSelected = menuBarCustomSymbolName == name
                    Button {
                        menuBarCustomSymbolName = name
                    } label: {
                        Image(systemName: name)
                            .font(.system(size: 15))
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected
                                        ? Color.accentColor.opacity(0.18)
                                        : Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.accentColor : controlBorderColor,
                                        lineWidth: isSelected ? 1.5 : (colorSchemeContrast == .increased ? 1 : 0.5)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(name)
                    .accessibilityLabel(Text(verbatim: name))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: menuBarCustomSymbolName)
        }
    }

    private func isValidSymbol(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    }

    @ViewBuilder
    private var menuBarCustomIconControls: some View {
        let customIcon = MenuBarIconStore.loadCustomIcon(isTemplate: menuBarCustomIconIsTemplate)
        let hasCustomIcon = customIcon != nil

        LabeledContent("Image") {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                    if let customIcon {
                        Image(nsImage: customIcon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 22, height: 22)
                            .id(menuBarCustomIconRevision)
                    } else {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(controlBorderColor, lineWidth: colorSchemeContrast == .increased ? 1 : 0.5)
                )
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)

                Button("Choose Image…") { chooseCustomIcon() }
                if hasCustomIcon {
                    Button("Reset…", role: .destructive) {
                        showingIconResetConfirm = true
                    }
                }
                Spacer(minLength: 0)
            }
        }

        Toggle(isOn: $menuBarCustomIconIsTemplate) {
            Text("Render as template (monochrome)")
            Text("Template mode masks the image to the menu bar tint — recommended for monochrome icons so they adapt to light and dark menu bars. Turn it off only for full-color logos.")
        }
    }

    private func chooseCustomIcon() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            .png, .jpeg, .svg, .pdf, .tiff, .icns, UTType.image,
        ]
        panel.prompt = String(localized: "Choose")

        let handleResult: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try MenuBarIconStore.importIcon(from: url)
            } catch {
                iconImportError = error.localizedDescription
            }
        }

        if let hostWindow = NSApp.keyWindow {
            panel.beginSheetModal(for: hostWindow, completionHandler: handleResult)
        } else {
            handleResult(panel.runModal())
        }
    }
}
