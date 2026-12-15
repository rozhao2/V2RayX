import Foundation
import os
import ServiceManagement

public enum SystemProxyBackend: String, Sendable {
    case smAppServiceDaemon = "SMAppService Daemon (XPC)"
    case bundledHelperCLI = "Bundled ARM64 Helper (Local Fallback)"
}

public enum SystemProxyError: LocalizedError {
    case helperBinaryMissing(String)
    case helperUnsupportedArchitecture(String)
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .helperBinaryMissing(let path):
            return "System proxy helper not found at \(path)"
        case .helperUnsupportedArchitecture(let path):
            return "System proxy helper at \(path) is not ARM64."
        case .executionFailed(let message):
            return "Failed to configure system proxy: \(message)"
        }
    }
}

public final class SystemProxyManager: @unchecked Sendable {
    private let daemonService: SMAppService
    public let backupPlistURL: URL

    public init(backupPlistURL: URL? = nil) {
        self.daemonService = SMAppService.daemon(plistName: SysconfConstants.daemonPlistName)
        if let backupPlistURL {
            self.backupPlistURL = backupPlistURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.backupPlistURL = appSupport.appendingPathComponent("V2RayX/system_proxy_backup.plist")
        }
    }

    public var daemonStatus: SMAppService.Status {
        daemonService.status
    }

    public var daemonStatusDescription: String {
        switch daemonService.status {
        case .enabled:
            return "Enabled (SMAppService XPC)"
        case .requiresApproval:
            return "Requires Approval in System Settings → Login Items"
        case .notRegistered:
            return "Not Registered (Using Local Fallback)"
        case .notFound:
            return "Daemon Plist Not Found (Using Local Fallback)"
        @unknown default:
            return "Unknown (Using Local Fallback)"
        }
    }

    public func registerDaemon() throws {
        try daemonService.register()
    }

    public func unregisterDaemon() async throws {
        try await daemonService.unregister()
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public var activeBackend: SystemProxyBackend {
        daemonService.status == .enabled ? .smAppServiceDaemon : .bundledHelperCLI
    }

    // MARK: - Proxy Operations

    public func turnOff() async throws {
        if await tryXPC({ proxy, reply in proxy.applyOff(reply: reply) }) {
            return
        }
        try await runBundledCLIFallback(["off"])
    }

    public func setAutoPAC(url: String) async throws {
        if await tryXPC({ proxy, reply in proxy.applyAuto(pacURL: url, reply: reply) }) {
            return
        }
        try await runBundledCLIFallback(["auto", url])
    }

    public func setGlobal(socksPort: Int, httpPort: Int) async throws {
        if await tryXPC({ proxy, reply in proxy.applyGlobal(socksPort: socksPort, httpPort: httpPort, reply: reply) }) {
            return
        }
        try await runBundledCLIFallback(["global", String(socksPort), String(httpPort)])
    }

    public func saveBackup() async throws {
        let path = backupPlistURL.path
        if await tryXPC({ proxy, reply in proxy.saveBackup(toPath: path, reply: reply) }) {
            return
        }
        try await runBundledCLIFallback(["save", path])
    }

    public func restoreBackup() async throws {
        let path = backupPlistURL.path
        if await tryXPC({ proxy, reply in proxy.restoreBackup(fromPath: path, reply: reply) }) {
            return
        }
        try await runBundledCLIFallback(["restore", path])
    }

    // MARK: - XPC Transport

    private func tryXPC(
        _ call: @escaping @Sendable (SysconfXPCProtocol, @escaping @Sendable (Bool, String?) -> Void) -> Void
    ) async -> Bool {
        guard daemonService.status == .enabled else {
            return false
        }

        final class XPCRequestBox: @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock<Bool>(initialState: false)
            private let connection: NSXPCConnection
            private let continuation: CheckedContinuation<Bool, Never>

            init(connection: NSXPCConnection, continuation: CheckedContinuation<Bool, Never>) {
                self.connection = connection
                self.continuation = continuation
            }

            func finish(_ success: Bool) {
                let shouldComplete = lock.withLock { done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }
                if shouldComplete {
                    connection.invalidate()
                    continuation.resume(returning: success)
                }
            }
        }

        return await withCheckedContinuation { continuation in
            let connection = NSXPCConnection(
                machServiceName: SysconfConstants.machServiceName,
                options: .privileged
            )
            connection.remoteObjectInterface = NSXPCInterface(with: SysconfXPCProtocol.self)
            let box = XPCRequestBox(connection: connection, continuation: continuation)

            connection.interruptionHandler = { box.finish(false) }
            connection.invalidationHandler = { box.finish(false) }
            connection.resume()

            guard let remote = connection.remoteObjectProxyWithErrorHandler({ _ in
                box.finish(false)
            }) as? SysconfXPCProtocol else {
                box.finish(false)
                return
            }

            call(remote) { success, _ in
                box.finish(success)
            }
        }
    }

    // MARK: - Bundled ARM64 Helper Fallback

    public func resolveBundledHelperURL(bundle: Bundle = .main) throws -> URL {
        let helperURL = bundle.bundleURL.appendingPathComponent(SysconfConstants.helperBundleRelativePath)
        guard FileManager.default.fileExists(atPath: helperURL.path) else {
            throw SystemProxyError.helperBinaryMissing(helperURL.path)
        }
        guard BinaryArchitectureInspector.containsARM64Slice(at: helperURL) else {
            throw SystemProxyError.helperUnsupportedArchitecture(helperURL.path)
        }
        return helperURL
    }

    private func runBundledCLIFallback(_ arguments: [String]) async throws {
        let helperURL = try resolveBundledHelperURL()

        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = helperURL
            process.arguments = arguments

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            do {
                try process.run()
            } catch {
                throw SystemProxyError.executionFailed(error.localizedDescription)
            }

            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            if process.terminationStatus != 0 {
                let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw SystemProxyError.executionFailed(errMsg.isEmpty ? "Helper exited with code \(process.terminationStatus)" : errMsg)
            }
        }.value
    }
}
