import AppKit
import SwiftUI
import MacAndChibiCore

/// Native SwiftUI tab for Bubble Appearance, searchable per-key bubble phrase editing
/// with instant on-screen previews, and optional experimental Local AI Bubbles.
struct BubblesSettingsView: View {
    let dependencies: SettingsDependencies
    @ObservedObject var preferencesStore: PreferencesStore
    @ObservedObject var sessionState: SettingsSessionState

    @State private var phrasesByKey: [String: [String]] = [:]
    @State private var draftTextByKey: [String: String] = [:]
    @State private var expandedKeys: Set<String> = []
    @State private var previewCursorByKey: [String: Int] = [:]
    @State private var searchText: String = ""
    @State private var didLoadInitialBubbles: Bool = false

    private var sortedFilteredKeys: [String] {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let sortedKeys = phrasesByKey.keys.sorted { lhs, rhs in
            let leftLabel = BubblePhraseFormatter.humanizedTitle(for: lhs)
            let rightLabel = BubblePhraseFormatter.humanizedTitle(for: rhs)
            let comparison = leftLabel.localizedCaseInsensitiveCompare(rightLabel)
            if comparison == .orderedSame {
                return lhs < rhs
            }
            return comparison == .orderedAscending
        }

        guard !trimmedQuery.isEmpty else {
            return sortedKeys
        }

        return sortedKeys.filter { key in
            if key.localizedCaseInsensitiveContains(trimmedQuery) {
                return true
            }
            if BubblePhraseFormatter.humanizedTitle(for: key).localizedCaseInsensitiveContains(trimmedQuery) {
                return true
            }
            let activePhrases = livePhrases(for: key)
            return activePhrases.contains { $0.localizedCaseInsensitiveContains(trimmedQuery) }
        }
    }

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Bubble Appearance", selection: $preferencesStore.preferences.bubbleThemeMode) {
                    Text("Auto (Match macOS)").tag(BubbleThemeMode.auto)
                    Text("Light").tag(BubbleThemeMode.light)
                    Text("Dark").tag(BubbleThemeMode.dark)
                }
                .pickerStyle(.menu)
            }

            Section("Phrase Editor") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)

                        TextField("Search bubble keys or phrases...", text: $searchText)
                            .textFieldStyle(.plain)

                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    )

                    HStack(spacing: 8) {
                        Text("\(sortedFilteredKeys.count) of \(phrasesByKey.count) keys")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Button {
                            dependencies.onOpenRawBubblesJSON()
                        } label: {
                            Label("Open Raw JSON", systemImage: "doc.text")
                        }
                        .controlSize(.small)

                        Button {
                            resetToDefaults()
                        } label: {
                            Label("Reset to Defaults", systemImage: "arrow.uturn.backward")
                        }
                        .controlSize(.small)
                    }
                }

                if sortedFilteredKeys.isEmpty {
                    Text(phrasesByKey.isEmpty ? "No bubble phrases configured." : "No matching bubble keys or phrases.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                } else {
                    ForEach(sortedFilteredKeys, id: \.self) { key in
                        BubbleKeyEditorRow(
                            bubbleKey: key,
                            savedPhrases: phrasesByKey[key] ?? [],
                            draftText: draftBinding(for: key),
                            isExpanded: expandedBinding(for: key),
                            isDirty: isDirty(key: key),
                            onPreview: { previewBubble(for: key) },
                            onSave: { saveDraft(for: key) },
                            onRevert: { revertDraft(for: key) }
                        )
                    }
                }
            }

            Section("Local AI Bubbles (Experimental)") {
                Toggle("Local AI Bubbles (Experimental)", isOn: $preferencesStore.preferences.enableLocalAIBubbles)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Status")
                        .foregroundStyle(.secondary)

                    Spacer()

                    HStack(spacing: 6) {
                        Circle()
                            .fill(aiStatusDotColor)
                            .frame(width: 7, height: 7)

                        Text(sessionState.aiStatusText.isEmpty ? "Unavailable" : sessionState.aiStatusText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Text("Uses your paired worker server's Ollama when awake (or localhost Ollama) and falls back to static phrases during Gaming Mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if !didLoadInitialBubbles {
                reloadBubblesFromStore()
                didLoadInitialBubbles = true
            }
            sessionState.refreshAIStatus()
        }
        .onChange(of: sessionState.bubblesReloadToken) { _, _ in
            reloadBubblesFromStore()
        }
        .onChange(of: preferencesStore.preferences.enableLocalAIBubbles) { _, _ in
            sessionState.refreshAIStatus()
        }
        .onDisappear {
            flushAllValidDrafts()
        }
    }

    // MARK: - Helpers

    private var aiStatusDotColor: Color {
        guard preferencesStore.preferences.enableLocalAIBubbles else {
            return .secondary.opacity(0.5)
        }
        let lower = sessionState.aiStatusText.lowercased()
        if lower.contains("ready") || lower.contains("active") || lower.contains("warm") || lower.contains("available") {
            return .green
        }
        if lower.contains("paused") || lower.contains("battery") || lower.contains("cooling") || lower.contains("busy") {
            return .orange
        }
        return .secondary
    }

    private func reloadBubblesFromStore() {
        phrasesByKey = dependencies.loadBubbles()
        draftTextByKey.removeAll()
        previewCursorByKey.removeAll()
    }

    private func resetToDefaults() {
        let defaults = dependencies.onResetBubbles()
        phrasesByKey = defaults
        draftTextByKey.removeAll()
        previewCursorByKey.removeAll()
    }

    private func draftBinding(for key: String) -> Binding<String> {
        Binding(
            get: {
                if let draft = draftTextByKey[key] {
                    return draft
                }
                return BubblePhraseFormatter.formatForEditing(phrasesByKey[key] ?? [])
            },
            set: { newValue in
                draftTextByKey[key] = newValue
            }
        )
    }

    private func expandedBinding(for key: String) -> Binding<Bool> {
        Binding(
            get: { expandedKeys.contains(key) },
            set: { shouldExpand in
                if shouldExpand {
                    expandedKeys.insert(key)
                } else {
                    if isDirty(key: key) {
                        saveDraft(for: key)
                    }
                    expandedKeys.remove(key)
                }
            }
        )
    }

    private func livePhrases(for key: String) -> [String] {
        if let draft = draftTextByKey[key] {
            let parsed = BubblePhraseFormatter.parsePhrases(from: draft)
            if !parsed.isEmpty {
                return parsed
            }
        }
        return phrasesByKey[key] ?? []
    }

    private func isDirty(key: String) -> Bool {
        guard let draft = draftTextByKey[key] else { return false }
        let baseline = BubblePhraseFormatter.formatForEditing(phrasesByKey[key] ?? [])
        return draft != baseline
    }

    private func previewBubble(for key: String) {
        let candidates = livePhrases(for: key)
        guard !candidates.isEmpty else { return }
        let nextIndex = previewCursorByKey[key, default: 0] % candidates.count
        previewCursorByKey[key] = nextIndex + 1
        dependencies.onPreviewBubble(candidates[nextIndex])
    }

    private func saveDraft(for key: String) {
        guard let draft = draftTextByKey[key] else { return }
        let parsed = BubblePhraseFormatter.parsePhrases(from: draft)
        guard !parsed.isEmpty else { return }
        phrasesByKey[key] = parsed
        draftTextByKey.removeValue(forKey: key)
        previewCursorByKey[key] = 0
        dependencies.onSaveBubbles(phrasesByKey)
    }

    private func revertDraft(for key: String) {
        draftTextByKey.removeValue(forKey: key)
    }

    private func flushAllValidDrafts() {
        var didChange = false
        for (key, draft) in draftTextByKey {
            let parsed = BubblePhraseFormatter.parsePhrases(from: draft)
            if !parsed.isEmpty && parsed != phrasesByKey[key] {
                phrasesByKey[key] = parsed
                didChange = true
            }
        }
        draftTextByKey.removeAll()
        if didChange {
            dependencies.onSaveBubbles(phrasesByKey)
        }
    }
}

private struct BubbleKeyEditorRow: View {
    let bubbleKey: String
    let savedPhrases: [String]
    @Binding var draftText: String
    @Binding var isExpanded: Bool
    let isDirty: Bool
    let onPreview: () -> Void
    let onSave: () -> Void
    let onRevert: () -> Void

    private var parsedDraftPhrases: [String] {
        BubblePhraseFormatter.parsePhrases(from: draftText)
    }

    private var activeCount: Int {
        isDirty ? parsedDraftPhrases.count : savedPhrases.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(BubblePhraseFormatter.humanizedTitle(for: bubbleKey))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.primary)

                                if isDirty {
                                    Text("Unsaved")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }

                            Text("\(bubbleKey) • \(activeCount) \(activeCount == 1 ? "phrase" : "phrases")")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                Button {
                    onPreview()
                } label: {
                    Label("Preview", systemImage: "play.fill")
                }
                .controlSize(.small)
                .disabled(activeCount == 0)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $draftText)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(minHeight: 58, maxHeight: 88)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )

                    HStack(spacing: 8) {
                        if parsedDraftPhrases.isEmpty {
                            Text("Enter at least one phrase.")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        } else {
                            Text("Separate phrases with new lines or commas.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if isDirty {
                            Button("Cancel") {
                                onRevert()
                            }
                            .controlSize(.small)

                            Button("Save") {
                                onSave()
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .disabled(parsedDraftPhrases.isEmpty)
                        }
                    }
                }
                .padding(.leading, 18)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 2)
    }
}

enum BubblePhraseFormatter {
    static func humanizedTitle(for key: String) -> String {
        let spaced = key
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(
                of: "([a-z0-9])([A-Z])",
                with: "$1 $2",
                options: .regularExpression
            )

        return spaced
            .split(whereSeparator: { $0.isWhitespace })
            .map { token -> String in
                let word = String(token)
                switch word.lowercased() {
                case "cpu", "wifi", "ai", "afk", "mac", "usb", "dnd":
                    return word.uppercased()
                default:
                    return word.prefix(1).uppercased() + word.dropFirst().lowercased()
                }
            }
            .joined(separator: " ")
    }

    static func formatForEditing(_ phrases: [String]) -> String {
        phrases.joined(separator: "\n")
    }

    static func parsePhrases(from rawText: String) -> [String] {
        rawText
            .components(separatedBy: CharacterSet(charactersIn: "\r\n,"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
