import AppKit
import SwiftUI

/// Native SwiftUI tab for selecting the active CharacterPack, tuning companion size,
/// opening the drop-in CharacterPacks folder, and toggling Launch at Login.
struct CompanionSettingsView: View {
    let dependencies: SettingsDependencies
    @ObservedObject var sessionState: SettingsSessionState

    private var sizeBinding: Binding<Double> {
        Binding(
            get: { Double(sessionState.currentSize) },
            set: { sessionState.updateSize(CGFloat($0)) }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { sessionState.isLaunchAtLoginEnabled },
            set: { sessionState.setLaunchAtLogin($0) }
        )
    }

    var body: some View {
        Form {
            Section("Character Pack") {
                if sessionState.characters.isEmpty {
                    Text("No character packs found.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 8) {
                        ForEach(sessionState.characters) { option in
                            CharacterPackCard(
                                option: option,
                                iconImage: sessionState.iconImage(for: option),
                                isSelected: option.id == sessionState.activeCharacterID,
                                onSelect: {
                                    sessionState.selectCharacter(option.id)
                                }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack(spacing: 12) {
                    Text("Drop .chibipack bundles into the folder to add custom companions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 8)

                    Button {
                        dependencies.onOpenCharacterPacksFolder()
                    } label: {
                        Label("Open CharacterPacks Folder...", systemImage: "folder")
                    }
                    .controlSize(.small)
                }
            }

            Section("Size") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Companion Size")
                        Spacer()
                        Text(SettingsSessionState.formattedSizeReadout(for: sessionState.currentSize))
                            .font(.system(.callout, design: .default).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        Text("48pt")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)

                        Slider(
                            value: sizeBinding,
                            in: Double(SettingsSessionState.minCompanionSize)...Double(SettingsSessionState.maxCompanionSize),
                            step: 1
                        )
                        .accessibilityLabel("Companion Size")

                        Text("128pt")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            Section("Startup") {
                Toggle(isOn: launchAtLoginBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Launch at Login")
                        Text("Automatically start Mac & Chibi when you sign in to your Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct CharacterPackCard: View {
    let option: CharacterSettingsOption
    let iconImage: NSImage?
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                iconView

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(option.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if !option.traversalLabel.isEmpty {
                            Text(option.traversalLabel)
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.12))
                                )
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        }
                    }

                    if !option.tagline.isEmpty {
                        Text(option.tagline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    if !option.author.isEmpty {
                        Text("by \(option.author)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Active")
                } else {
                    Image(systemName: "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(.quaternary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor).opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.65) : Color(nsColor: .separatorColor).opacity(0.55),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private var iconView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))

            if let iconImage {
                Image(nsImage: iconImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(5)
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 40, height: 40)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
        )
    }
}
