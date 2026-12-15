import Foundation
import os

public final class PACFileManager: @unchecked Sendable {
    public let pacDirectoryURL: URL
    private let watcherLock = OSAllocatedUnfairLock<DispatchSourceFileSystemObject?>(initialState: nil)

    public init(pacDirectoryURL: URL? = nil) {
        if let pacDirectoryURL {
            self.pacDirectoryURL = pacDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.pacDirectoryURL = appSupport.appendingPathComponent("V2RayX/pac", isDirectory: true)
        }
    }

    public func ensureDefaultPACExists(fileName: String = "pac.js", bundle: Bundle = .main) {
        let fm = FileManager.default
        try? fm.createDirectory(at: pacDirectoryURL, withIntermediateDirectories: true)
        let target = pacDirectoryURL.appendingPathComponent(fileName)
        if !fm.fileExists(atPath: target.path) {
            if let sampleURL = bundle.url(forResource: "simple", withExtension: "pac") {
                try? fm.copyItem(at: sampleURL, to: target)
            } else {
                let fallback = Data("function FindProxyForURL(url, host) { return \"DIRECT\"; }\n".utf8)
                try? fallback.write(to: target, options: .atomic)
            }
        }
    }

    public func listPACFiles() -> [String] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: pacDirectoryURL.path) else {
            return []
        }
        return items.filter { $0.hasSuffix(".js") }.sorted()
    }

    public func pacFileURL(named fileName: String) -> URL {
        pacDirectoryURL.appendingPathComponent(fileName)
    }

    public func loadPACData(named fileName: String) -> Data {
        let url = pacFileURL(named: fileName)
        return (try? Data(contentsOf: url)) ?? Data("function FindProxyForURL(url, host) { return \"DIRECT\"; }\n".utf8)
    }

    public func resetPACFile(named fileName: String, bundle: Bundle = .main) throws {
        ensureDefaultPACExists(fileName: fileName, bundle: bundle)
        let target = pacFileURL(named: fileName)
        if let sampleURL = bundle.url(forResource: "simple", withExtension: "pac") {
            let data = try Data(contentsOf: sampleURL)
            try data.write(to: target, options: .atomic)
        }
    }

    public func watchPACFile(named fileName: String, onChange: @escaping @Sendable () -> Void) {
        stopWatching()
        ensureDefaultPACExists(fileName: fileName)

        let path = pacFileURL(named: fileName).path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler(handler: onChange)
        source.setCancelHandler {
            close(fd)
        }
        source.resume()

        watcherLock.withLock { $0 = source }
    }

    public func stopWatching() {
        let existing = watcherLock.withLock { s -> DispatchSourceFileSystemObject? in
            let current = s
            s = nil
            return current
        }
        existing?.cancel()
    }

    deinit {
        stopWatching()
    }
}
