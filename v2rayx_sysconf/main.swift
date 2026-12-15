import Foundation

final class SysconfXPCService: NSObject, SysconfXPCProtocol {
    func getVersion(reply: @escaping @Sendable (String) -> Void) {
        reply(SysconfConstants.version)
    }

    func applyOff(reply: @escaping @Sendable (Bool, String?) -> Void) {
        run(.off, reply: reply)
    }

    func applyAuto(pacURL: String, reply: @escaping @Sendable (Bool, String?) -> Void) {
        run(.auto(pacURL: pacURL), reply: reply)
    }

    func applyGlobal(socksPort: Int, httpPort: Int, reply: @escaping @Sendable (Bool, String?) -> Void) {
        run(.global(socksPort: socksPort, httpPort: httpPort), reply: reply)
    }

    func saveBackup(toPath path: String, reply: @escaping @Sendable (Bool, String?) -> Void) {
        run(.save(backupPath: path), reply: reply)
    }

    func restoreBackup(fromPath path: String, reply: @escaping @Sendable (Bool, String?) -> Void) {
        run(.restore(backupPath: path), reply: reply)
    }

    private func run(_ action: ProxyAction, reply: @escaping @Sendable (Bool, String?) -> Void) {
        do {
            try SystemProxyConfigurator.execute(action)
            reply(true, nil)
        } catch {
            reply(false, error.localizedDescription)
        }
    }
}

final class SysconfDaemonDelegate: NSObject, NSXPCListenerDelegate {
    private let exportedService = SysconfXPCService()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: SysconfXPCProtocol.self)
        newConnection.exportedObject = exportedService
        newConnection.resume()
        return true
    }
}

private func printUsage() {
    let usage = """
    \(SysconfConstants.version)
    Native ARM64 system proxy helper for V2RayX.

    Usage:
      v2rayx_sysconf --daemon
      v2rayx_sysconf -v
      v2rayx_sysconf off
      v2rayx_sysconf auto [pac_url]
      v2rayx_sysconf global <socks_port> <http_port>
      v2rayx_sysconf save <backup_plist_path>
      v2rayx_sysconf restore <backup_plist_path>
    """
    print(usage)
}

private func runCLI(_ args: [String]) -> Int32 {
    guard args.count >= 2 else {
        printUsage()
        return 1
    }

    let command = args[1]
    if command == "--daemon" {
        let delegate = SysconfDaemonDelegate()
        let listener = NSXPCListener(machServiceName: SysconfConstants.machServiceName)
        listener.delegate = delegate
        listener.resume()
        RunLoop.current.run()
        return 0
    }

    if command == "-v" || command == "--version" {
        print(SysconfConstants.version, terminator: "")
        return 0
    }

    let action: ProxyAction
    switch command {
    case "off":
        action = .off
    case "auto":
        let pacURL = args.count >= 3
            ? args[2]
            : "http://127.0.0.1:\(SysconfConstants.defaultPACPort)/proxy.pac"
        action = .auto(pacURL: pacURL)
    case "global":
        guard args.count >= 4,
              let socksPort = Int(args[2]),
              let httpPort = Int(args[3]) else {
            fputs("Error: global requires <socks_port> <http_port>\n", stderr)
            return 1
        }
        action = .global(socksPort: socksPort, httpPort: httpPort)
    case "save":
        guard args.count >= 3 else {
            fputs("Error: save requires <backup_plist_path>\n", stderr)
            return 1
        }
        action = .save(backupPath: args[2])
    case "restore":
        guard args.count >= 3 else {
            fputs("Error: restore requires <backup_plist_path>\n", stderr)
            return 1
        }
        action = .restore(backupPath: args[2])
    default:
        printUsage()
        return 1
    }

    do {
        try SystemProxyConfigurator.execute(action)
        print("proxy set to \(command)")
        return 0
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

exit(runCLI(CommandLine.arguments))
