import AppKit
import SwiftUI

struct MenuBarContentView: View {
    let controller: AppController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if controller.isLocked {
            Text("V2RayX: Locked")
            Button("Unlock Configurations...") {
                openAndActivate(windowID: "unlock")
            }
            Divider()
            Button("Quit V2RayX") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        } else {
            Text(controller.isCoreRunning ? "v2ray-core: Running" : "v2ray-core: Stopped")
            if let error = controller.lastError, !error.isEmpty {
                Text("Error: \(error)")
            }

            Button(controller.settings.proxyEnabled ? "Unload Core" : "Load Core") {
                controller.toggleProxyEnabled()
            }

            Divider()

            ForEach(ProxyMode.allCases) { mode in
                Button {
                    controller.setProxyMode(mode)
                } label: {
                    if controller.settings.proxyMode == mode {
                        Label(mode.displayName, systemImage: "checkmark")
                    } else {
                        Text(mode.displayName)
                    }
                }
            }

            Divider()

            Menu("Routing Rule") {
                ForEach(controller.settings.routingRuleSets) { ruleSet in
                    Button {
                        controller.selectRoutingRuleSet(ruleSet)
                    } label: {
                        if controller.settings.selectedRoutingRuleSetID == ruleSet.id {
                            Label(ruleSet.name, systemImage: "checkmark")
                        } else {
                            Text(ruleSet.name)
                        }
                    }
                }
            }

            Menu("Servers") {
                if controller.allOutbounds.isEmpty && controller.settings.customConfigPaths.isEmpty {
                    Text("No servers configured")
                } else {
                    ForEach(controller.settings.profiles) { profile in
                        serverMenuButton(profile)
                    }
                    if !controller.subscriptionProfiles.isEmpty {
                        Divider()
                        ForEach(controller.subscriptionProfiles) { profile in
                            serverMenuButton(profile)
                        }
                    }
                    if !controller.allOutbounds.isEmpty {
                        Divider()
                        Button {
                            controller.selectUseAllServers()
                        } label: {
                            if controller.settings.useMultipleServers && !controller.settings.useCustomConfig {
                                Label("Use All (Balancer)", systemImage: "checkmark")
                            } else {
                                Text("Use All (Balancer)")
                            }
                        }
                    }
                    if !controller.settings.subscriptions.isEmpty {
                        Divider()
                        Button(controller.isUpdatingSubscriptions ? "Updating Subscriptions..." : "Update Subscriptions") {
                            Task { await controller.updateSubscriptions() }
                        }
                        .disabled(controller.isUpdatingSubscriptions)
                    }
                    if !controller.settings.customConfigPaths.isEmpty {
                        Divider()
                        ForEach(Array(controller.settings.customConfigPaths.enumerated()), id: \.offset) { index, path in
                            let name = URL(fileURLWithPath: path).lastPathComponent
                            Button {
                                controller.selectCustomConfig(index: index)
                            } label: {
                                if controller.settings.useCustomConfig && !controller.settings.useMultipleServers && controller.settings.selectedCustomConfigIndex == index {
                                    Label(name, systemImage: "checkmark")
                                } else {
                                    Text(name)
                                }
                            }
                        }
                    }
                }
            }

            Menu("PAC Files") {
                ForEach(controller.pacFiles, id: \.self) { fileName in
                    Button {
                        controller.selectPACFile(fileName)
                    } label: {
                        if controller.settings.selectedPACFileName == fileName {
                            Label(fileName, systemImage: "checkmark")
                        } else {
                            Text(fileName)
                        }
                    }
                }
                Divider()
                Button("Reveal PAC in Finder...") {
                    controller.openPACFileInFinder()
                }
                Button("Reset PAC to Default") {
                    controller.resetCurrentPACFile()
                }
            }

            Divider()

            Button("Configure...") {
                openAndActivate(windowID: "config")
            }
            .keyboardShortcut(",")

            Button("View Logs...") {
                controller.openLogFolder()
            }

            Button("View config.json") {
                controller.openConfigJSONInBrowser()
            }

            Button("Copy Export Proxy Command") {
                controller.copyExportProxyCommand()
            }

            Button("Backup Config...") {
                controller.backupConfigToHomeDirectory()
            }

            Divider()

            Button("Quit V2RayX") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }

    @ViewBuilder
    private func serverMenuButton(_ profile: ServerProfile) -> some View {
        let isSelected = !controller.settings.useCustomConfig
            && !controller.settings.useMultipleServers
            && controller.settings.selectedProfileID == profile.id
        Button {
            controller.selectProfile(profile)
        } label: {
            if isSelected {
                Label(profile.displayTitle, systemImage: "checkmark")
            } else {
                Text(profile.displayTitle)
            }
        }
    }

    private func openAndActivate(windowID: String) {
        openWindow(id: windowID)
        NSApp.activate()
    }
}
