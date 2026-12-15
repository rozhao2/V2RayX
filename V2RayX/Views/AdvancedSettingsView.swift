import SwiftUI

struct AdvancedSettingsView: View {
    let controller: AppController
    @Binding var settings: AppSettings
    @Binding var pendingEncryptionPassword: String?

    @State private var passwordInput: String = ""
    @State private var passwordConfirm: String = ""
    @State private var passwordFeedback: String = ""

    var body: some View {
        Form {
            Section("v2fly/v2ray-core (ARM64 Native)") {
                LabeledContent("Detected Version", value: controller.coreVersion)
                LabeledContent("Custom Core Folder", value: controller.coreManager.customCoreDirectoryURL.path)

                HStack {
                    Button("Open Custom Core Folder") {
                        controller.openCustomCoreFolder()
                    }
                    Button("Refresh Version") {
                        Task { await controller.refreshCoreVersion() }
                    }
                }
                Text("Place an ARM64 v2ray binary along with geoip.dat and geosite.dat in the custom folder to override the bundled core. v2ctl is no longer required.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("System Proxy Helper (SMAppService + Local Fallback)") {
                LabeledContent("Daemon Status", value: controller.daemonStatusText)
                LabeledContent("Active Backend", value: controller.activeProxyBackendText)

                HStack {
                    Button("Register SMAppService Daemon") {
                        controller.registerProxyDaemon()
                    }
                    Button("Unregister Daemon") {
                        controller.unregisterProxyDaemon()
                    }
                    Button("Open Login Items Settings") {
                        controller.proxyManager.openLoginItemsSettings()
                    }
                    Button("Refresh") {
                        controller.refreshDaemonStatus()
                    }
                }

                Toggle("Restore previous macOS proxy settings when stopping", isOn: $settings.restoreSystemProxyOnStop)
            }

            Section("Local PAC / Config HTTP Server (127.0.0.1 Only)") {
                TextField("Loopback Port", value: $settings.pacServerPort, format: .number.grouping(.never))
                    .frame(width: 120)
                if let activePort = controller.activeHTTPServerPort {
                    Text("Serving http://127.0.0.1:\(activePort)/proxy.pac and /config.json")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Configuration Encryption (AES-GCM)") {
                Toggle("Encrypt saved server profiles & subscriptions", isOn: $settings.encryptionEnabled)
                if settings.encryptionEnabled {
                    SecureField("New Password", text: $passwordInput)
                    SecureField("Confirm Password", text: $passwordConfirm)
                    HStack {
                        Button("Set Password") {
                            if passwordInput.isEmpty {
                                passwordFeedback = "Password cannot be empty."
                            } else if passwordInput != passwordConfirm {
                                passwordFeedback = "Passwords do not match."
                            } else {
                                pendingEncryptionPassword = passwordInput
                                passwordFeedback = "Password staged. Click 'Save & Apply' to encrypt."
                            }
                        }
                        if !passwordFeedback.isEmpty {
                            Text(passwordFeedback)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            controller.refreshDaemonStatus()
        }
    }
}
