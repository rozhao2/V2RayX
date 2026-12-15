import Foundation
import MachO
import os

public enum BinaryArchitectureInspector: Sendable {
    /// Inspects Mach-O headers directly to verify the executable contains an ARM64 slice.
    public static func containsARM64Slice(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard let headerData = try? handle.read(upToCount: 4096), headerData.count >= 12 else {
            return false
        }

        let magic = readUInt32(headerData, at: 0, bigEndian: false)
        switch magic {
        case MH_MAGIC_64:
            let cpuType = Int32(bitPattern: readUInt32(headerData, at: 4, bigEndian: false))
            return cpuType == CPU_TYPE_ARM64
        case MH_CIGAM_64:
            let cpuType = Int32(bitPattern: readUInt32(headerData, at: 4, bigEndian: true))
            return cpuType == CPU_TYPE_ARM64
        case FAT_MAGIC, FAT_CIGAM:
            let bigEndian = (magic == FAT_CIGAM)
            let nfat = Int(readUInt32(headerData, at: 4, bigEndian: bigEndian))
            let archSize = 20 // sizeof(fat_arch)
            for i in 0..<nfat {
                let offset = 8 + i * archSize
                guard offset + 4 <= headerData.count else { break }
                let cpuType = Int32(bitPattern: readUInt32(headerData, at: offset, bigEndian: bigEndian))
                if cpuType == CPU_TYPE_ARM64 {
                    return true
                }
            }
            return false
        case FAT_MAGIC_64, FAT_CIGAM_64:
            let bigEndian = (magic == FAT_CIGAM_64)
            let nfat = Int(readUInt32(headerData, at: 4, bigEndian: bigEndian))
            let archSize = 32 // sizeof(fat_arch_64)
            for i in 0..<nfat {
                let offset = 8 + i * archSize
                guard offset + 4 <= headerData.count else { break }
                let cpuType = Int32(bitPattern: readUInt32(headerData, at: offset, bigEndian: bigEndian))
                if cpuType == CPU_TYPE_ARM64 {
                    return true
                }
            }
            return false
        default:
            return false
        }
    }

    private static func readUInt32(_ data: Data, at offset: Int, bigEndian: Bool) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1])
        let b2 = UInt32(data[offset + 2])
        let b3 = UInt32(data[offset + 3])
        if bigEndian {
            return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
        } else {
            return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        }
    }
}

public enum V2RayCoreError: LocalizedError {
    case binaryNotFound(searchedPaths: [String])
    case unsupportedArchitecture(String)
    case launchFailed(String)
    case configValidationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let paths):
            return "v2ray-core (ARM64) binary not found. Searched: \(paths.joined(separator: ", "))"
        case .unsupportedArchitecture(let path):
            return "v2ray binary at \(path) does not contain an arm64 slice and cannot run on macOS 27+."
        case .launchFailed(let message):
            return "Failed to launch v2ray-core: \(message)"
        case .configValidationFailed(let output):
            return "Invalid V2Ray configuration: \(output)"
        }
    }
}

public struct V2RayCoreLocation: Sendable, Equatable {
    public let executableURL: URL
    public let assetDirectoryURL: URL
    public let isCustom: Bool

    public init(executableURL: URL, assetDirectoryURL: URL, isCustom: Bool) {
        self.executableURL = executableURL
        self.assetDirectoryURL = assetDirectoryURL
        self.isCustom = isCustom
    }
}

public final class V2RayCoreManager: @unchecked Sendable {
    private final class ManagedProcess: @unchecked Sendable {
        let process: Process
        let intentionalStop = OSAllocatedUnfairLock<Bool>(initialState: false)

        init(process: Process) {
            self.process = process
        }
    }

    private let currentProcess = OSAllocatedUnfairLock<ManagedProcess?>(initialState: nil)
    public let customCoreDirectoryURL: URL

    public init(customCoreDirectoryURL: URL? = nil) {
        if let customCoreDirectoryURL {
            self.customCoreDirectoryURL = customCoreDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.customCoreDirectoryURL = appSupport.appendingPathComponent("V2RayX/v2ray-core", isDirectory: true)
        }
    }

    /// v2fly/v2ray-core v5 CLI arguments for starting from stdin JSON.
    public static func runStdinArguments() -> [String] {
        ["run", "-c", "/dev/stdin", "-format", "json"]
    }

    /// v2fly/v2ray-core v5 CLI arguments for starting from an external config file.
    public static func runConfigFileArguments(path: String) -> [String] {
        ["run", "-c", path]
    }

    /// v2fly/v2ray-core v5 CLI arguments for printing version info.
    public static func versionArguments() -> [String] {
        ["version"]
    }

    /// v2fly/v2ray-core v5 CLI arguments for validating a config file.
    public static func testConfigArguments(path: String) -> [String] {
        ["test", "-c", path]
    }

    public func resolveCoreLocation(bundle: Bundle = .main) throws -> V2RayCoreLocation {
        let fm = FileManager.default
        var searched: [String] = []

        // 1. User custom ARM64 core in ~/Library/Application Support/V2RayX/v2ray-core/
        let customBinary = customCoreDirectoryURL.appendingPathComponent("v2ray")
        searched.append(customBinary.path)
        if fm.fileExists(atPath: customBinary.path) {
            ensureExecutablePermission(at: customBinary)
            guard BinaryArchitectureInspector.containsARM64Slice(at: customBinary) else {
                throw V2RayCoreError.unsupportedArchitecture(customBinary.path)
            }
            return V2RayCoreLocation(
                executableURL: customBinary,
                assetDirectoryURL: customCoreDirectoryURL,
                isCustom: true
            )
        }

        // 2. Bundled ARM64 core in Contents/Helpers/v2ray (modern code-signing compliant location)
        let helpersBinary = bundle.bundleURL.appendingPathComponent("Contents/Helpers/v2ray")
        searched.append(helpersBinary.path)
        if fm.fileExists(atPath: helpersBinary.path) {
            guard BinaryArchitectureInspector.containsARM64Slice(at: helpersBinary) else {
                throw V2RayCoreError.unsupportedArchitecture(helpersBinary.path)
            }
            let assetDir = bundle.resourceURL ?? helpersBinary.deletingLastPathComponent()
            return V2RayCoreLocation(
                executableURL: helpersBinary,
                assetDirectoryURL: assetDir,
                isCustom: false
            )
        }

        // 3. Fallback bundled path in Contents/Resources/v2ray
        if let resourceBinary = bundle.resourceURL?.appendingPathComponent("v2ray") {
            searched.append(resourceBinary.path)
            if fm.fileExists(atPath: resourceBinary.path) {
                guard BinaryArchitectureInspector.containsARM64Slice(at: resourceBinary) else {
                    throw V2RayCoreError.unsupportedArchitecture(resourceBinary.path)
                }
                return V2RayCoreLocation(
                    executableURL: resourceBinary,
                    assetDirectoryURL: resourceBinary.deletingLastPathComponent(),
                    isCustom: false
                )
            }
        }

        throw V2RayCoreError.binaryNotFound(searchedPaths: searched)
    }

    public var isRunning: Bool {
        currentProcess.withLock { $0?.process.isRunning ?? false }
    }

    /// Removes startup slogan lines from core stdout/stderr before logging or UI display.
    public static func sanitizeCoreOutput(_ text: String) -> String {
        let filteredLines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                let lower = line.lowercased()
                return !lower.contains("anti-censorship") && !lower.contains("a unified platform for")
            }
        return filteredLines.joined(separator: "\n")
    }

    public func start(
        configJSON: Data,
        customConfigPath: String? = nil,
        errorLogURL: URL? = nil,
        onUnexpectedExit: (@Sendable (Int32, String) -> Void)? = nil
    ) throws {
        stop()

        let location = try resolveCoreLocation()
        let process = Process()
        process.executableURL = location.executableURL
        process.currentDirectoryURL = location.assetDirectoryURL

        var env = ProcessInfo.processInfo.environment
        env["V2RAY_LOCATION_ASSET"] = location.assetDirectoryURL.path
        process.environment = env

        let stdinPipe: Pipe?
        if let customConfigPath {
            process.arguments = Self.runConfigFileArguments(path: customConfigPath)
            stdinPipe = nil
        } else {
            process.arguments = Self.runStdinArguments()
            let pipe = Pipe()
            process.standardInput = pipe
            stdinPipe = pipe
        }

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        let recentOutput = OSAllocatedUnfairLock<Data>(initialState: Data())
        let logFileURL = errorLogURL
        let appendLog: @Sendable (Data) -> Void = { chunk in
            guard !chunk.isEmpty else { return }
            let sanitizedChunk: Data
            if let text = String(data: chunk, encoding: .utf8) {
                let cleaned = V2RayCoreManager.sanitizeCoreOutput(text)
                guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                sanitizedChunk = Data(cleaned.utf8)
            } else {
                sanitizedChunk = chunk
            }
            recentOutput.withLock { buf in
                buf.append(sanitizedChunk)
                if buf.count > 4096 {
                    buf.removeFirst(buf.count - 4096)
                }
            }
            if let logFileURL {
                if !FileManager.default.fileExists(atPath: logFileURL.path) {
                    FileManager.default.createFile(atPath: logFileURL.path, contents: nil)
                }
                if let fh = try? FileHandle(forWritingTo: logFileURL) {
                    defer { try? fh.close() }
                    _ = try? fh.seekToEnd()
                    try? fh.write(contentsOf: sanitizedChunk)
                }
            }
        }

        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                appendLog(data)
            }
        }

        let managed = ManagedProcess(process: process)

        process.terminationHandler = { [weak self] terminated in
            outputPipe.fileHandleForReading.readabilityHandler = nil
            let remaining = outputPipe.fileHandleForReading.readDataToEndOfFile()
            if !remaining.isEmpty {
                appendLog(remaining)
            }
            try? outputPipe.fileHandleForReading.close()

            self?.currentProcess.withLock { active in
                if active?.process === terminated {
                    active = nil
                }
            }

            let wasIntentional = managed.intentionalStop.withLock { $0 }
            if !wasIntentional {
                let raw = recentOutput.withLock { $0 }
                let text = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let summary = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
                onUnexpectedExit?(terminated.terminationStatus, summary)
            }
        }

        currentProcess.withLock {
            $0 = managed
        }

        do {
            try process.run()
        } catch {
            currentProcess.withLock { active in
                if active?.process === process {
                    active = nil
                }
            }
            throw V2RayCoreError.launchFailed(error.localizedDescription)
        }

        // Write config AFTER process.run() to avoid pipe buffer deadlocks.
        if let stdinPipe {
            do {
                try stdinPipe.fileHandleForWriting.write(contentsOf: configJSON)
                try stdinPipe.fileHandleForWriting.close()
            } catch {
                stop()
                throw V2RayCoreError.launchFailed("Failed to pass config via stdin: \(error.localizedDescription)")
            }
        }
    }

    public func stop() {
        let existing = currentProcess.withLock { active -> ManagedProcess? in
            let current = active
            active = nil
            return current
        }

        guard let existing else { return }
        existing.intentionalStop.withLock { $0 = true }

        let proc = existing.process
        guard proc.isRunning else { return }
        proc.terminate()

        // Wait briefly so ports (1081/8001) are released before any immediate restart.
        let deadline = Date().addingTimeInterval(1.5)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
            proc.waitUntilExit()
        }
    }

    public func fetchVersion() async -> String {
        await Task.detached(priority: .utility) { [self] in
            do {
                let location = try resolveCoreLocation()
                let output = Self.sanitizeCoreOutput(try runShortCommand(location: location, arguments: Self.versionArguments()))
                let firstLine = output.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? output
                return firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                return "Unavailable (\(error.localizedDescription))"
            }
        }.value
    }

    public func testConfigFile(at path: String) async throws {
        try await Task.detached(priority: .userInitiated) { [self] in
            let location = try resolveCoreLocation()
            let process = Process()
            process.executableURL = location.executableURL
            process.arguments = Self.testConfigArguments(path: path)
            var env = ProcessInfo.processInfo.environment
            env["V2RAY_LOCATION_ASSET"] = location.assetDirectoryURL.path
            process.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            try process.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            if process.terminationStatus != 0 {
                let combined = [
                    String(data: outData, encoding: .utf8) ?? "",
                    String(data: errData, encoding: .utf8) ?? ""
                ]
                    .joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw V2RayCoreError.configValidationFailed(combined.isEmpty ? "Exit code \(process.terminationStatus)" : combined)
            }
        }.value
    }

    private func runShortCommand(location: V2RayCoreLocation, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = location.executableURL
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["V2RAY_LOCATION_ASSET"] = location.assetDirectoryURL.path
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func ensureExecutablePermission(at url: URL) {
        let fm = FileManager.default
        if !fm.isExecutableFile(atPath: url.path) {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }
}
