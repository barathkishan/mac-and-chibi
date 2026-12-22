import AppKit
import SwiftUI
import MacAndChibiCore

/// Native macOS Settings tab for optional LAN "Drop-to-Do" worker processing
/// (PDF auto-rename, Ollama Vision screenshot OCR/tables, Speaches audio transcription,
/// URL digests, and extensible custom server actions).
@MainActor
struct DropToDoSettingsView: View {
    @ObservedObject var preferencesStore: PreferencesStore
    @ObservedObject var session: SettingsSessionState

    @State private var isTestingConnection: Bool = false
    @State private var healthStatusText: String = "Not tested yet"
    @State private var healthReachable: Bool?
    @State private var webhookPortText: String = "8788"
    @State private var didCopyCurl: Bool = false

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Enable Remote Drop-to-Do",
                    isOn: $preferencesStore.preferences.dropToDo.enabled
                )

                TextField(
                    "Worker Server URL",
                    text: $preferencesStore.preferences.dropToDo.serverURL,
                    prompt: Text("http://192.168.1.50:8787")
                )
                .textFieldStyle(.roundedBorder)
                .disabled(!preferencesStore.preferences.dropToDo.enabled)

                SecureField(
                    "Optional Bearer Token",
                    text: $preferencesStore.preferences.dropToDo.authToken,
                    prompt: Text("Shared LAN secret (optional)")
                )
                .textFieldStyle(.roundedBorder)
                .disabled(!preferencesStore.preferences.dropToDo.enabled)

                HStack(spacing: 10) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)

                    Text(healthStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    Spacer()

                    Button(isTestingConnection ? "Testing..." : "Test Connection") {
                        runHealthTest()
                    }
                    .controlSize(.small)
                    .disabled(
                        isTestingConnection
                            || preferencesStore.preferences.dropToDo.serverURL
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .isEmpty
                    )
                }

                Toggle(
                    "Dual-Machine Sensing (GPU Load & Gaming Mode)",
                    isOn: $preferencesStore.preferences.dropToDo.enableRemoteServerSensing
                )
                .disabled(!preferencesStore.preferences.dropToDo.enabled)
            } header: {
                Text("LAN Worker Bridge")
            } footer: {
                Text("Drag a PDF, screenshot, audio clip, or URL onto your companion to process on your local server and return the result straight to your clipboard or folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle(
                    "Auto-Rename PDFs in Place (Author - Title.pdf)",
                    isOn: $preferencesStore.preferences.dropToDo.autoRenamePDF
                )
                Toggle(
                    "Screenshots & Images → Markdown / CSV / LaTeX",
                    isOn: $preferencesStore.preferences.dropToDo.processImages
                )
                Toggle(
                    "Audio Clips → Transcript (Speaches)",
                    isOn: $preferencesStore.preferences.dropToDo.processAudio
                )
                Toggle(
                    "URLs → Clean Markdown Digest",
                    isOn: $preferencesStore.preferences.dropToDo.processURLs
                )
                Toggle(
                    "Save Returned Output Files Next to Original",
                    isOn: $preferencesStore.preferences.dropToDo.saveOutputFiles
                )

                HStack {
                    Text("Request Timeout")
                    Spacer()
                    Slider(
                        value: $preferencesStore.preferences.dropToDo.timeoutSeconds,
                        in: 5...45,
                        step: 5
                    )
                    .frame(width: 150)
                    Text("\(Int(preferencesStore.preferences.dropToDo.timeoutSeconds))s")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
            } header: {
                Text("Automatic Drop Handlers")
            } footer: {
                Text("Hold ⌥ Option while dropping to force plain local clipboard copy. Always falls back cleanly to local copy if your server is offline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(!preferencesStore.preferences.dropToDo.enabled)

            Section {
                Toggle(
                    "Enable Webhook Listener",
                    isOn: $preferencesStore.preferences.webhook.enabled
                )

                HStack {
                    Text("Port")
                    Spacer()
                    TextField("8788", text: $webhookPortText)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .font(.callout.monospacedDigit())
                        .frame(width: 90)
                        .onChange(of: webhookPortText) { _, newValue in
                            let digitsOnly = newValue.filter(\.isNumber)
                            if digitsOnly != newValue {
                                webhookPortText = digitsOnly
                                return
                            }
                            if let parsed = Int(digitsOnly), (1024...65535).contains(parsed) {
                                preferencesStore.preferences.webhook.port = UInt16(parsed)
                            }
                        }
                        .onSubmit {
                            commitWebhookPort()
                        }
                }
                .disabled(!preferencesStore.preferences.webhook.enabled)

                Toggle(
                    "Allow LAN Connections (Remote Agents)",
                    isOn: $preferencesStore.preferences.webhook.allowLAN
                )
                .disabled(!preferencesStore.preferences.webhook.enabled)

                SecureField(
                    "Optional Bearer Token",
                    text: $preferencesStore.preferences.webhook.authToken,
                    prompt: Text("Shared secret (optional)")
                )
                .textFieldStyle(.roundedBorder)
                .disabled(!preferencesStore.preferences.webhook.enabled)

                HStack(spacing: 8) {
                    Text(webhookCurlExample)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    Button(didCopyCurl ? "Copied" : "Copy curl") {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(webhookCurlExample, forType: .string)
                        didCopyCurl = true
                    }
                    .controlSize(.small)
                }
                .disabled(!preferencesStore.preferences.webhook.enabled)
            } header: {
                Text("Ambient Agent & Build Webhooks")
            } footer: {
                Text("Let local terminals, Git hooks, or background agents send quiet corner notifications over HTTP (port 1024–65535).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            webhookPortText = String(preferencesStore.preferences.webhook.port)
            if !preferencesStore.preferences.dropToDo.enabled {
                healthStatusText = "Disabled (local Drop-to-Clipboard only)"
                healthReachable = nil
            }
        }
        .onDisappear {
            commitWebhookPort()
        }
    }

    private var webhookCurlExample: String {
        let port = preferencesStore.preferences.webhook.port
        let host = preferencesStore.preferences.webhook.allowLAN ? "<mac-ip>" : "127.0.0.1"
        let hasToken = !preferencesStore.preferences.webhook.authToken
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        let authPart = hasToken ? " -H \"Authorization: Bearer <token>\"" : ""
        return "curl -X POST http://\(host):\(port)/v1/notify\(authPart) -H \"Content-Type: application/json\" -d '{\"event\":\"agent_done\",\"message\":\"Done!\"}'"
    }

    private func commitWebhookPort() {
        let parsed = Int(webhookPortText) ?? Int(preferencesStore.preferences.webhook.port)
        let clamped = min(max(parsed, 1024), 65535)
        preferencesStore.preferences.webhook.port = UInt16(clamped)
        webhookPortText = String(clamped)
    }

    private var statusColor: Color {
        guard preferencesStore.preferences.dropToDo.enabled else { return .secondary }
        switch healthReachable {
        case .some(true): return .green
        case .some(false): return .orange
        case .none: return .secondary
        }
    }

    private func runHealthTest() {
        isTestingConnection = true
        healthStatusText = "Checking server..."
        let snapshot = preferencesStore.preferences.dropToDo
        Task { @MainActor in
            let summary = await session.testDropServer(preferences: snapshot)
            isTestingConnection = false
            healthReachable = summary.reachable
            healthStatusText = summary.message
        }
    }
}
