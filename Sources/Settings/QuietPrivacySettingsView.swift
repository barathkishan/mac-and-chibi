import AppKit
import SwiftUI
import MacAndChibiCore

/// Native SwiftUI tab for automatic privacy/quiet rules (camera & mic calls, Focus/DND,
/// Low Power Mode), per-app quiet list management, and optional Accessibility status.
struct QuietPrivacySettingsView: View {
    let dependencies: SettingsDependencies
    @ObservedObject var preferencesStore: PreferencesStore
    @ObservedObject var sessionState: SettingsSessionState

    @State private var manualBundleID: String = ""
    @State private var runningApps: [RunningAppOption] = []

    private var availableRunningApps: [RunningAppOption] {
        let existing = Set(preferencesStore.preferences.quietAppBundleIDs.map { $0.lowercased() })
        return runningApps.filter { !existing.contains($0.id.lowercased()) }
    }

    private var trimmedManualBundleID: String {
        manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section("Automatic Quiet Rules") {
                Toggle(isOn: $preferencesStore.preferences.enableCallQuiet) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Quiet During Camera & Mic Calls")
                        Text("Step back automatically when a call or recording uses your camera or microphone.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Picker("When on a Call", selection: $preferencesStore.preferences.callQuietBehavior) {
                    Text("Silent Corner Sit").tag(CallQuietBehavior.silentCorner)
                    Text("Stealth Hide").tag(CallQuietBehavior.stealthHide)
                }
                .pickerStyle(.menu)
                .disabled(!preferencesStore.preferences.enableCallQuiet)

                Toggle(isOn: $preferencesStore.preferences.enableFocusQuiet) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Quiet During Focus / Do Not Disturb")
                        Text("Stay calm and silent whenever a macOS Focus mode is active.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $preferencesStore.preferences.enableLowPowerChill) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Chill in Low Power Mode")
                        Text("Automatically settle down to save battery when Low Power Mode is enabled.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Per-App Quiet List") {
                Text("Keep the companion calm and silent whenever any of these apps are frontmost.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if preferencesStore.preferences.quietAppBundleIDs.isEmpty {
                    Text("No quiet apps added.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                } else {
                    ForEach(preferencesStore.preferences.quietAppBundleIDs, id: \.self) { bundleID in
                        QuietAppRow(
                            bundleID: bundleID,
                            onRemove: {
                                preferencesStore.removeQuietApp(bundleID: bundleID)
                            }
                        )
                    }
                }

                HStack(spacing: 8) {
                    Menu {
                        if availableRunningApps.isEmpty {
                            Text("No additional running apps")
                        } else {
                            ForEach(availableRunningApps) { app in
                                Button {
                                    preferencesStore.addQuietApp(bundleID: app.id)
                                } label: {
                                    Text("\(app.name) (\(app.id))")
                                }
                            }
                        }
                    } label: {
                        Label("Add Running App...", systemImage: "plus.app")
                    }
                    .controlSize(.small)

                    Button {
                        refreshRunningApps()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .help("Refresh running applications")
                    .accessibilityLabel("Refresh running applications")

                    Spacer()
                }

                HStack(spacing: 8) {
                    TextField("Manual bundle ID (e.g. com.apple.Keynote)", text: $manualBundleID)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            addManualBundleID()
                        }

                    Button("Add") {
                        addManualBundleID()
                    }
                    .controlSize(.small)
                    .disabled(trimmedManualBundleID.isEmpty)
                }
            }

            Section("Accessibility (Optional)") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Accessibility Permission")
                                .font(.system(size: 13, weight: .medium))

                            accessibilityBadge
                        }

                        Text("Optional — enables exact menu bar icon & search bar coordinates. The companion works without it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Button("Open Accessibility Settings") {
                        dependencies.onRequestAccessibility()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            refreshRunningApps()
        }
        .onChange(of: sessionState.runningAppsRefreshToken) { _, _ in
            refreshRunningApps()
        }
    }

    // MARK: - Subviews & Helpers

    private var accessibilityBadge: some View {
        let isTrusted = sessionState.isAccessibilityTrusted
        return HStack(spacing: 4) {
            Image(systemName: isTrusted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.system(size: 10, weight: .semibold))
            Text(isTrusted ? "Granted" : "Not Enabled")
                .font(.system(size: 10.5, weight: .medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(
            Capsule()
                .fill(isTrusted ? Color.green.opacity(0.16) : Color.orange.opacity(0.16))
        )
        .foregroundStyle(isTrusted ? Color.green : Color.orange)
    }

    private func addManualBundleID() {
        let candidate = trimmedManualBundleID
        guard !candidate.isEmpty else { return }
        preferencesStore.addQuietApp(bundleID: candidate)
        manualBundleID = ""
    }

    private func refreshRunningApps() {
        let ownBundleID = Bundle.main.bundleIdentifier?.lowercased()
        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular
        }

        var seen: Set<String> = []
        var options: [RunningAppOption] = []

        for app in regularApps {
            guard let bundleID = app.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !bundleID.isEmpty else {
                continue
            }
            let lower = bundleID.lowercased()
            if lower == ownBundleID {
                continue
            }
            guard seen.insert(lower).inserted else { continue }
            let displayName = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            options.append(
                RunningAppOption(
                    id: bundleID,
                    name: (displayName?.isEmpty == false) ? displayName! : bundleID
                )
            )
        }

        runningApps = options.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

private struct RunningAppOption: Identifiable, Equatable {
    let id: String
    let name: String
}

private struct QuietAppRow: View {
    let bundleID: String
    let onRemove: () -> Void

    private var resolvedAppInfo: (name: String?, icon: NSImage?) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return (nil, nil)
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        let bundle = Bundle(url: appURL)
        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        return (displayName, icon)
    }

    var body: some View {
        let info = resolvedAppInfo
        HStack(spacing: 10) {
            if let icon = info.icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }

            VStack(alignment: .leading, spacing: 1) {
                if let name = info.name, !name.isEmpty {
                    Text(name)
                        .font(.system(size: 12.5, weight: .medium))
                }
                Text(bundleID)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove \(bundleID)")
            .accessibilityLabel("Remove \(bundleID)")
        }
        .padding(.vertical, 1)
    }
}
