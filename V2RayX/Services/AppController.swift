import AppKit
import Foundation
import Observation
import os
import ServiceManagement

private struct PersistedEnvelope: Codable {
    var settings: AppSettings
    var encryptedProfilesPayload: String?
    var encryptedSubscriptionsPayload: String?
}

@MainActor
@Observable
public final class AppController {
    public var settings: AppSettings
    public var subscriptionProfiles: [ServerProfile] = []
    public var pacFiles: [String] = []
    public var coreVersion: String = "Checking..."
    public var isCoreRunning: Bool = false
    public var isLocked: Bool = false
    public var lastError: String?
    public var statusMessage: String = ""
    public var isUpdatingSubscriptions: Bool = false
    public var daemonStatusText: String = ""
    public var activeProxyBackendText: String = ""
    public var activeHTTPServerPort: UInt16?

    public let logDirectoryURL: URL
    public let appSupportDirectoryURL: URL
    public let settingsFileURL: URL

    public let coreManager: V2RayCoreManager
    public let proxyManager: SystemProxyManager
    public let httpServer: LocalHTTPServer
    public let pacManager: PACFileManager

    private var encryptionPassword: String = ""
    private var currentConfigJSONStorage = OSAllocatedUnfairLock<Data>(initialState: Data("{}".utf8))
    private var selectedPACNameStorage = OSAllocatedUnfairLock<String>(initialState: "pac.js")
    private var encryptedEnvelopePendingUnlock: PersistedEnvelope?
    private var workspaceObservers: [NSObjectProtocol] = []

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        self.appSupportDirectoryURL = appSupport.appendingPathComponent("V2RayX", isDirectory: true)
        self.settingsFileURL = appSupportDirectoryURL.appendingPathComponent("settings.json")
        self.logDirectoryURL = FileManager.default.temporaryDirectory.appendingPathComponent("cenmrev.v2rayx.log", isDirectory: true)

        self.coreManager = V2RayCoreManager(customCoreDirectoryURL: appSupportDirectoryURL.appendingPathComponent("v2ray-core", isDirectory: true))
        self.proxyManager = SystemProxyManager(backupPlistURL: appSupportDirectoryURL.appendingPathComponent("system_proxy_backup.plist"))
        self.httpServer = LocalHTTPServer()
        self.pacManager = PACFileManager(pacDirectoryURL: appSupportDirectoryURL.appendingPathComponent("pac", isDirectory: true))
        self.settings = AppSettings()

        prepareDirectories()
        loadPersistedSettings()
        refreshDaemonStatus()
        setupWorkspaceObservers()
    }

    public func bootstrap() {
        NotificationManager.shared.requestAuthorizationIfNeeded()
        pacManager.ensureDefaultPACExists(fileName: settings.selectedPACFileName)
        refreshPACFiles()
        let initialPACName = settings.selectedPACFileName
        selectedPACNameStorage.withLock { $0 = initialPACName }

        let pacMgr = pacManager
        let pacNameLock = selectedPACNameStorage
        let configLock = currentConfigJSONStorage

        httpServer.updateProviders(
            pacProvider: {
                let name = pacNameLock.withLock { $0 }
                return pacMgr.loadPACData(named: name)
            },
            configProvider: {
                configLock.withLock { $0 }
            }
        )

        Task {
            do {
                let port = try await httpServer.start(port: settings.pacServerPort)
                self.activeHTTPServerPort = port
            } catch {
                self.lastError = "PAC/Config local server failed on 127.0.0.1:\(settings.pacServerPort): \(error.localizedDescription)"
            }
            await refreshCoreVersion()

            if isLocked {
                NotificationManager.shared.post(
                    title: "V2RayX Locked",
                    body: "Open V2RayX to unlock encrypted configurations."
                )
            } else {
                startPACWatcher()
                if !settings.subscriptions.isEmpty {
                    await updateSubscriptions()
                } else if settings.proxyEnabled {
                    await applyState(previousEnabled: false, previousMode: settings.proxyMode)
                }
            }
        }
    }

    public func shutdown() {
        pacManager.stopWatching()
        coreManager.stop()
        isCoreRunning = false
        httpServer.stop()
        saveSettings()

        if settings.proxyEnabled && settings.proxyMode != .manual {
            let manager = proxyManager
            let restore = settings.restoreSystemProxyOnStop
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                if restore {
                    try? await manager.restoreBackup()
                } else {
                    try? await manager.turnOff()
                }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 2.0)
        }
    }

    // MARK: - Core & Proxy Control

    public func toggleProxyEnabled() {
        let previousEnabled = settings.proxyEnabled
        settings.proxyEnabled.toggle()
        saveSettings()
        Task {
            await applyState(previousEnabled: previousEnabled, previousMode: settings.proxyMode)
        }
    }

    public func setProxyMode(_ newMode: ProxyMode) {
        let previousMode = settings.proxyMode
        guard newMode != previousMode else { return }
        settings.proxyMode = newMode
        saveSettings()
        Task {
            await applyState(
                previousEnabled: settings.proxyEnabled,
                previousMode: previousMode,
                restartCoreIfRunning: false
            )
        }
    }

    public func selectProfile(_ profile: ServerProfile) {
        settings.useCustomConfig = false
        settings.useMultipleServers = false
        settings.selectedProfileID = profile.id
        saveSettings()
        if settings.proxyEnabled {
            Task { await reloadCoreAndProxy() }
        }
    }

    public func selectUseAllServers() {
        settings.useCustomConfig = false
        settings.useMultipleServers = true
        saveSettings()
        if settings.proxyEnabled {
            Task { await reloadCoreAndProxy() }
        }
    }

    public func selectCustomConfig(index: Int) {
        guard settings.customConfigPaths.indices.contains(index) else { return }
        settings.useMultipleServers = false
        settings.useCustomConfig = true
        settings.selectedCustomConfigIndex = index
        saveSettings()
        if settings.proxyEnabled {
            Task { await reloadCoreAndProxy() }
        }
    }

    public func selectRoutingRuleSet(_ ruleSet: RoutingRuleSet) {
        settings.selectedRoutingRuleSetID = ruleSet.id
        saveSettings()
        if settings.proxyEnabled {
            Task { await reloadCoreAndProxy() }
        }
    }

    public func selectPACFile(_ fileName: String) {
        settings.selectedPACFileName = fileName
        selectedPACNameStorage.withLock { $0 = fileName }
        saveSettings()
        startPACWatcher()
        if settings.proxyMode != .pac {
            setProxyMode(.pac)
        } else if settings.proxyEnabled {
            Task { await applySystemProxy() }
        }
    }

    public func applyUpdatedSettings(_ updated: AppSettings, newEncryptionPassword: String? = nil) {
        let previousEnabled = settings.proxyEnabled
        let previousMode = settings.proxyMode
        settings = updated
        if let newEncryptionPassword {
            encryptionPassword = newEncryptionPassword
        }
        let updatedPACName = updated.selectedPACFileName
        selectedPACNameStorage.withLock { $0 = updatedPACName }
        saveSettings()
        startPACWatcher()

        Task {
            await refreshCoreVersion()
            await applyState(previousEnabled: previousEnabled, previousMode: previousMode)
        }
    }

    public func applyState(
        previousEnabled: Bool,
        previousMode: ProxyMode,
        restartCoreIfRunning: Bool = true
    ) async {
        lastError = nil

        let hasAnyServer = !allOutbounds.isEmpty || !settings.customConfigPaths.isEmpty
        if settings.proxyEnabled && !hasAnyServer {
            settings.proxyEnabled = false
            lastError = "No available server profiles. Please add a server first."
        }

        let takingControl = (!previousEnabled && settings.proxyEnabled && settings.proxyMode != .manual)
            || (previousEnabled && settings.proxyEnabled && previousMode == .manual && settings.proxyMode != .manual)
        let releasingControl = (previousEnabled && !settings.proxyEnabled && previousMode != .manual)
            || (previousEnabled && settings.proxyEnabled && previousMode != .manual && settings.proxyMode == .manual)

        if takingControl {
            try? await proxyManager.saveBackup()
        } else if releasingControl {
            do {
                if settings.restoreSystemProxyOnStop {
                    try await proxyManager.restoreBackup()
                } else {
                    try await proxyManager.turnOff()
                }
            } catch {
                lastError = error.localizedDescription
            }
        }

        if settings.proxyEnabled {
            if !restartCoreIfRunning && coreManager.isRunning {
                await applySystemProxy()
            } else {
                await reloadCoreAndProxy()
            }
        } else {
            coreManager.stop()
            isCoreRunning = false
            statusMessage = "v2ray-core stopped"
        }
    }

    public func reloadCoreAndProxy() async {
        lastError = nil
        do {
            if settings.useCustomConfig && !settings.useMultipleServers,
               settings.customConfigPaths.indices.contains(settings.selectedCustomConfigIndex) {
                let path = settings.customConfigPaths[settings.selectedCustomConfigIndex]
                let data = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
                currentConfigJSONStorage.withLock { $0 = data }
                let errorLogURL = logDirectoryURL.appendingPathComponent("error.log")
                try coreManager.start(configJSON: data, customConfigPath: path, errorLogURL: errorLogURL) { [weak self] code, detail in
                    Task { @MainActor in
                        self?.handleCoreUnexpectedExit(code, detail: detail)
                    }
                }
            } else {
                let configData = try V2RayConfigGenerator.generateConfigJSON(
                    settings: settings,
                    subscriptionProfiles: subscriptionProfiles,
                    logDirectory: logDirectoryURL,
                    prettyPrinted: true
                )
                currentConfigJSONStorage.withLock { $0 = configData }
                let errorLogURL = logDirectoryURL.appendingPathComponent("error.log")
                try coreManager.start(configJSON: configData, errorLogURL: errorLogURL) { [weak self] code, detail in
                    Task { @MainActor in
                        self?.handleCoreUnexpectedExit(code, detail: detail)
                    }
                }
            }

            isCoreRunning = coreManager.isRunning
            statusMessage = "v2ray-core running"
            await applySystemProxy()
        } catch {
            isCoreRunning = false
            settings.proxyEnabled = false
            lastError = error.localizedDescription
            statusMessage = "Start failed"
        }
    }

    public func applySystemProxy() async {
        guard settings.proxyEnabled else { return }
        refreshDaemonStatus()

        do {
            switch settings.proxyMode {
            case .manual:
                break
            case .pac:
                let port = activeHTTPServerPort ?? settings.pacServerPort
                let stamp = Int(Date().timeIntervalSince1970)
                let pacURL = "http://127.0.0.1:\(port)/proxy.pac?t=\(stamp)"
                try await proxyManager.setAutoPAC(url: pacURL)
            case .global:
                let (socksPort, httpPort) = resolveActiveProxyPorts()
                try await proxyManager.setGlobal(socksPort: socksPort, httpPort: httpPort)
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Subscriptions & Imports

    public func updateSubscriptions() async {
        guard !settings.subscriptions.isEmpty else {
            subscriptionProfiles = []
            return
        }
        isUpdatingSubscriptions = true
        defer { isUpdatingSubscriptions = false }

        var fetched: [ServerProfile] = []
        var errors: [String] = []
        for link in settings.subscriptions {
            do {
                let profiles = try await ConfigImporter.fetchHTTPSubscription(link)
                fetched.append(contentsOf: profiles)
            } catch {
                errors.append("\(link): \(error.localizedDescription)")
            }
        }

        subscriptionProfiles = fetched
        if !errors.isEmpty {
            lastError = "Subscription update error: \(errors.joined(separator: "; "))"
        } else {
            statusMessage = "Updated \(fetched.count) subscription server(s)"
        }

        if settings.proxyEnabled {
            await reloadCoreAndProxy()
        }
    }

    // MARK: - Daemon (SMAppService)

    public func refreshDaemonStatus() {
        daemonStatusText = proxyManager.daemonStatusDescription
        activeProxyBackendText = proxyManager.activeBackend.rawValue
    }

    public func registerProxyDaemon() {
        do {
            try proxyManager.registerDaemon()
            refreshDaemonStatus()
            if proxyManager.daemonStatus == .requiresApproval {
                proxyManager.openLoginItemsSettings()
            }
        } catch {
            lastError = "SMAppService registration failed (will continue using local ARM64 helper fallback): \(error.localizedDescription)"
            refreshDaemonStatus()
        }
    }

    public func unregisterProxyDaemon() {
        Task {
            do {
                try await proxyManager.unregisterDaemon()
                refreshDaemonStatus()
            } catch {
                lastError = "Failed to unregister daemon: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Encryption Unlock

    public func unlock(password: String) -> Bool {
        guard let envelope = encryptedEnvelopePendingUnlock else {
            isLocked = false
            return true
        }
        do {
            if let encProfiles = envelope.encryptedProfilesPayload {
                let data = try ConfigCrypto.decrypt(encProfiles, password: password)
                settings.profiles = try JSONDecoder().decode([ServerProfile].self, from: data)
            }
            if let encSubs = envelope.encryptedSubscriptionsPayload {
                let data = try ConfigCrypto.decrypt(encSubs, password: password)
                settings.subscriptions = try JSONDecoder().decode([String].self, from: data)
            }
            encryptionPassword = password
            encryptedEnvelopePendingUnlock = nil
            isLocked = false
            lastError = nil
            startPACWatcher()
            Task {
                if !settings.subscriptions.isEmpty {
                    await updateSubscriptions()
                } else if settings.proxyEnabled {
                    await applyState(previousEnabled: false, previousMode: settings.proxyMode)
                }
            }
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    // MARK: - Utilities

    public var allOutbounds: [ServerProfile] {
        settings.profiles + subscriptionProfiles
    }

    public func refreshCoreVersion() async {
        coreVersion = await coreManager.fetchVersion()
    }

    public func refreshPACFiles() {
        pacManager.ensureDefaultPACExists(fileName: settings.selectedPACFileName)
        pacFiles = pacManager.listPACFiles()
    }

    public func openLogFolder() {
        NSWorkspace.shared.open(logDirectoryURL)
    }

    public func openPACFileInFinder() {
        let url = pacManager.pacFileURL(named: settings.selectedPACFileName)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func resetCurrentPACFile() {
        do {
            try pacManager.resetPACFile(named: settings.selectedPACFileName)
            statusMessage = "Reset \(settings.selectedPACFileName) to default."
            if settings.proxyEnabled && settings.proxyMode == .pac {
                Task { await applySystemProxy() }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func openCustomCoreFolder() {
        let url = coreManager.customCoreDirectoryURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func openConfigJSONInBrowser() {
        let port = activeHTTPServerPort ?? settings.pacServerPort
        if let url = URL(string: "http://127.0.0.1:\(port)/config.json") {
            NSWorkspace.shared.open(url)
        }
    }

    public func copyExportProxyCommand() {
        let (_, httpPort) = resolveActiveProxyPorts()
        let cmd = "export http_proxy=\"http://127.0.0.1:\(httpPort)\"; export HTTP_PROXY=\"http://127.0.0.1:\(httpPort)\"; export https_proxy=\"http://127.0.0.1:\(httpPort)\"; export HTTPS_PROXY=\"http://127.0.0.1:\(httpPort)\""
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        statusMessage = "Copied shell proxy command to clipboard."
    }

    public func backupConfigToHomeDirectory() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let filename = "v2rayx_backup_\(formatter.string(from: Date())).json"
        let targetURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(filename)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(settings)
            try data.write(to: targetURL, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([targetURL])
        } catch {
            lastError = "Backup failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Persistence

    public func saveSettings() {
        guard !isLocked else { return }
        do {
            var envelopeSettings = settings
            var encProfiles: String?
            var encSubs: String?

            if settings.encryptionEnabled && !encryptionPassword.isEmpty {
                let encoder = JSONEncoder()
                let profilesData = try encoder.encode(settings.profiles)
                let subsData = try encoder.encode(settings.subscriptions)
                encProfiles = try ConfigCrypto.encrypt(profilesData, password: encryptionPassword)
                encSubs = try ConfigCrypto.encrypt(subsData, password: encryptionPassword)
                envelopeSettings.profiles = []
                envelopeSettings.subscriptions = []
            }

            let envelope = PersistedEnvelope(
                settings: envelopeSettings,
                encryptedProfilesPayload: encProfiles,
                encryptedSubscriptionsPayload: encSubs
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(envelope)
            try data.write(to: settingsFileURL, options: .atomic)
        } catch {
            lastError = "Failed to save settings: \(error.localizedDescription)"
        }
    }

    private func loadPersistedSettings() {
        guard let data = try? Data(contentsOf: settingsFileURL),
              let envelope = try? JSONDecoder().decode(PersistedEnvelope.self, from: data) else {
            settings = AppSettings()
            saveSettings()
            return
        }

        settings = envelope.settings
        if settings.routingRuleSets.isEmpty {
            settings.routingRuleSets = RoutingRuleSet.defaultPresets
        }
        if settings.encryptionEnabled && (envelope.encryptedProfilesPayload != nil || envelope.encryptedSubscriptionsPayload != nil) {
            encryptedEnvelopePendingUnlock = envelope
            isLocked = true
        }
    }

    // MARK: - Private

    private func prepareDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: appSupportDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
        let accessLog = logDirectoryURL.appendingPathComponent("access.log")
        let errorLog = logDirectoryURL.appendingPathComponent("error.log")
        if !fm.fileExists(atPath: accessLog.path) {
            fm.createFile(atPath: accessLog.path, contents: nil)
        }
        if !fm.fileExists(atPath: errorLog.path) {
            fm.createFile(atPath: errorLog.path, contents: nil)
        }
    }

    private func startPACWatcher() {
        pacManager.watchPACFile(named: settings.selectedPACFileName) { [weak self] in
            Task { @MainActor in
                guard let self, self.settings.proxyEnabled, self.settings.proxyMode == .pac else { return }
                await self.applySystemProxy()
            }
        }
    }

    private func resolveActiveProxyPorts() -> (Int, Int) {
        if settings.useCustomConfig && !settings.useMultipleServers,
           settings.customConfigPaths.indices.contains(settings.selectedCustomConfigIndex),
           let data = try? Data(contentsOf: URL(fileURLWithPath: settings.customConfigPaths[settings.selectedCustomConfigIndex])) {
            return V2RayConfigGenerator.extractInboundPorts(fromCustomConfigData: data)
        }
        return (settings.localSocksPort, settings.localHttpPort)
    }

    private func handleCoreUnexpectedExit(_ code: Int32, detail: String) {
        isCoreRunning = false
        if detail.isEmpty {
            lastError = "v2ray-core exited unexpectedly (code \(code)). Check error.log for details."
        } else {
            lastError = "v2ray-core exited (code \(code)): \(detail)"
        }
        statusMessage = "Core exited (\(code))"
    }

    private func setupWorkspaceObservers() {
        let wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isLocked, self.settings.proxyEnabled else { return }
                await self.reloadCoreAndProxy()
            }
        }
        workspaceObservers.append(wakeObserver)
    }
}
