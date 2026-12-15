import SwiftUI

struct ConfigWindowView: View {
    let controller: AppController
    @Environment(\.dismiss) private var dismiss

    @State private var draft: AppSettings = AppSettings()
    @State private var selectedProfileID: UUID?
    @State private var selectedTab: ConfigTab = .servers
    @State private var showingImportSheet = false
    @State private var validationError: String?
    @State private var pendingEncryptionPassword: String?

    enum ConfigTab: String, Hashable {
        case servers
        case routing
        case subscriptions
        case advanced
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {
                serversTab
                    .tabItem { Label("Servers", systemImage: "server.rack") }
                    .tag(ConfigTab.servers)

                RoutingEditorView(ruleSets: $draft.routingRuleSets)
                    .tabItem { Label("Routing", systemImage: "arrow.triangle.branch") }
                    .tag(ConfigTab.routing)

                subscriptionsAndCustomConfigsTab
                    .tabItem { Label("Subscriptions & Files", systemImage: "link") }
                    .tag(ConfigTab.subscriptions)

                AdvancedSettingsView(
                    controller: controller,
                    settings: $draft,
                    pendingEncryptionPassword: $pendingEncryptionPassword
                )
                .tabItem { Label("Core & System", systemImage: "gearshape.2") }
                .tag(ConfigTab.advanced)
            }
            .padding([.top, .horizontal], 12)

            Divider()

            HStack {
                Text(controller.coreVersion)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }

                Button("Cancel") {
                    dismiss()
                }
                Button("Save & Apply") {
                    saveChanges()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .onAppear {
            draft = controller.settings
            selectedProfileID = draft.selectedProfileID ?? draft.profiles.first?.id
        }
        .sheet(isPresented: $showingImportSheet) {
            ImportSheetView { imported in
                draft.profiles.append(contentsOf: imported.profiles)
                draft.routingRuleSets.append(contentsOf: imported.ruleSets)
                if selectedProfileID == nil {
                    selectedProfileID = draft.profiles.first?.id
                }
            }
        }
    }

    // MARK: - Servers Tab

    private var serversTab: some View {
        VStack(spacing: 10) {
            HSplitView {
                VStack(spacing: 0) {
                    List(selection: $selectedProfileID) {
                        ForEach(draft.profiles) { profile in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.displayTitle)
                                        .fontWeight(.medium)
                                    Text("\(profile.protocolType.displayName) · \(profile.address):\(profile.port)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .tag(profile.id)
                        }
                    }
                    .listStyle(.inset)

                    Divider()

                    HStack(spacing: 6) {
                        Button {
                            let newProfile = ServerProfile(tag: nextUniqueTag(base: "server"))
                            draft.profiles.append(newProfile)
                            selectedProfileID = newProfile.id
                        } label: {
                            Image(systemName: "plus")
                        }
                        .help("Add Server")

                        Button {
                            deleteSelectedProfile()
                        } label: {
                            Image(systemName: "minus")
                        }
                        .disabled(selectedProfileID == nil)
                        .help("Remove Server")

                        Button {
                            duplicateSelectedProfile()
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .disabled(selectedProfileID == nil)
                        .help("Duplicate Server")

                        Spacer()

                        Button("Import...") {
                            showingImportSheet = true
                        }
                    }
                    .padding(8)
                }
                .frame(minWidth: 220, idealWidth: 240, maxWidth: 300)

                Group {
                    if let index = draft.profiles.firstIndex(where: { $0.id == selectedProfileID }) {
                        ServerEditorView(profile: $draft.profiles[index])
                    } else {
                        ContentUnavailableView(
                            "No Server Selected",
                            systemImage: "server.rack",
                            description: Text("Select a server profile or add a new one.")
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            GroupBox("Local Inbound & Core Options") {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("SOCKS5 Port:")
                        TextField("1081", value: $draft.localSocksPort, format: .number.grouping(.never))
                            .frame(width: 80)
                        Text("HTTP Port:")
                        TextField("8001", value: $draft.localHttpPort, format: .number.grouping(.never))
                            .frame(width: 80)
                        Toggle("UDP", isOn: $draft.udpSupport)
                        Toggle("Share over LAN", isOn: $draft.shareOverLAN)
                    }
                    GridRow {
                        Text("DNS Servers:")
                        TextField("localhost,8.8.8.8", text: dnsBinding)
                            .gridCellColumns(3)
                        Text("Log Level:")
                        Picker("", selection: $draft.logLevel) {
                            ForEach(LogLevel.allCases) { level in
                                Text(level.rawValue).tag(level)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 100)
                    }
                }
                .padding(6)
            }
        }
    }

    // MARK: - Subscriptions & Custom Configs Tab

    @State private var newSubscriptionURL: String = ""
    @State private var newCustomConfigPath: String = ""
    @State private var configTestMessage: String = ""

    private var subscriptionsAndCustomConfigsTab: some View {
        VStack(spacing: 14) {
            GroupBox("HTTP Subscriptions") {
                VStack(alignment: .leading, spacing: 8) {
                    List {
                        ForEach(Array(draft.subscriptions.enumerated()), id: \.offset) { idx, sub in
                            HStack {
                                Text(sub)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button(role: .destructive) {
                                    draft.subscriptions.remove(at: idx)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .frame(height: 140)

                    HStack {
                        TextField("https://example.com/subscription", text: $newSubscriptionURL)
                            .textFieldStyle(.roundedBorder)
                        Button("Add") {
                            let trimmed = newSubscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                draft.subscriptions.append(trimmed)
                                newSubscriptionURL = ""
                            }
                        }
                    }
                }
                .padding(6)
            }

            GroupBox("Custom V2Ray JSON Config Files") {
                VStack(alignment: .leading, spacing: 8) {
                    List {
                        ForEach(Array(draft.customConfigPaths.enumerated()), id: \.offset) { idx, path in
                            HStack {
                                Text(path)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("Test") {
                                    testCustomConfig(path: path)
                                }
                                .buttonStyle(.bordered)
                                Button(role: .destructive) {
                                    draft.customConfigPaths.remove(at: idx)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .frame(height: 140)

                    HStack {
                        TextField("/path/to/config.json", text: $newCustomConfigPath)
                            .textFieldStyle(.roundedBorder)
                        Button("Add Path") {
                            let trimmed = newCustomConfigPath.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                draft.customConfigPaths.append(trimmed)
                                newCustomConfigPath = ""
                            }
                        }
                    }

                    if !configTestMessage.isEmpty {
                        Text(configTestMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(6)
            }

            Spacer()
        }
    }

    // MARK: - Helpers

    private var dnsBinding: Binding<String> {
        Binding(
            get: { draft.dnsServers.joined(separator: ",") },
            set: { newValue in
                let parts = newValue
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                draft.dnsServers = parts.isEmpty ? ["localhost"] : parts
            }
        )
    }

    private func nextUniqueTag(base: String) -> String {
        let existing = Set(draft.profiles.map(\.tag))
        var n = 1
        while existing.contains("\(base)-\(n)") {
            n += 1
        }
        return "\(base)-\(n)"
    }

    private func deleteSelectedProfile() {
        guard let id = selectedProfileID,
              let idx = draft.profiles.firstIndex(where: { $0.id == id }) else { return }
        draft.profiles.remove(at: idx)
        if draft.profiles.indices.contains(idx) {
            selectedProfileID = draft.profiles[idx].id
        } else {
            selectedProfileID = draft.profiles.last?.id
        }
    }

    private func duplicateSelectedProfile() {
        guard let id = selectedProfileID,
              let profile = draft.profiles.first(where: { $0.id == id }) else { return }
        var copy = profile.duplicated()
        copy.tag = nextUniqueTag(base: profile.tag)
        draft.profiles.append(copy)
        selectedProfileID = copy.id
    }

    private func testCustomConfig(path: String) {
        configTestMessage = "Validating \(path) with v2ray test..."
        Task {
            do {
                try await controller.coreManager.testConfigFile(at: path)
                configTestMessage = "Valid config: \(path)"
            } catch {
                configTestMessage = "Invalid config: \(error.localizedDescription)"
            }
        }
    }

    private func saveChanges() {
        var seenTags = Set<String>()
        for profile in draft.profiles {
            let trimmed = profile.tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                validationError = "All server profiles must have a non-empty tag."
                return
            }
            if AppSettings.reservedTags.contains(trimmed) {
                validationError = "Tag '\(trimmed)' is reserved."
                return
            }
            if seenTags.contains(trimmed) {
                validationError = "Duplicate server tag: '\(trimmed)'."
                return
            }
            seenTags.insert(trimmed)

            if profile.protocolType == .custom {
                guard let data = profile.customOutboundJSON.data(using: .utf8),
                      (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) != nil else {
                    validationError = "Invalid custom JSON in '\(trimmed)'."
                    return
                }
            }
        }

        if draft.routingRuleSets.isEmpty {
            draft.routingRuleSets = RoutingRuleSet.defaultPresets
        }
        if draft.selectedProfileID == nil || !draft.profiles.contains(where: { $0.id == draft.selectedProfileID }) {
            draft.selectedProfileID = draft.profiles.first?.id
        }
        if draft.selectedRoutingRuleSetID == nil || !draft.routingRuleSets.contains(where: { $0.id == draft.selectedRoutingRuleSetID }) {
            draft.selectedRoutingRuleSetID = draft.routingRuleSets.first?.id
        }

        validationError = nil
        controller.applyUpdatedSettings(draft, newEncryptionPassword: pendingEncryptionPassword)
        dismiss()
    }
}
