import Foundation
import Security
import SystemConfiguration

enum ProxyConfigurationError: LocalizedError {
    case invalidArguments(String)
    case authorizationFailed(OSStatus)
    case preferencesUnavailable
    case lockFailed(String)
    case commitFailed(String)
    case backupReadFailed(String)
    case backupWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let detail): return "Invalid arguments: \(detail)"
        case .authorizationFailed(let status): return "Authorization failed (OSStatus \(status))"
        case .preferencesUnavailable: return "Failed to open SystemConfiguration preferences"
        case .lockFailed(let detail): return "Failed to lock SystemConfiguration preferences (\(detail))"
        case .commitFailed(let detail): return "Failed to commit or apply SystemConfiguration preferences (\(detail))"
        case .backupReadFailed(let path): return "Failed to read proxy backup at \(path)"
        case .backupWriteFailed(let path): return "Failed to write proxy backup to \(path)"
        }
    }
}

enum ProxyAction: Sendable {
    case off
    case auto(pacURL: String)
    case global(socksPort: Int, httpPort: Int)
    case save(backupPath: String)
    case restore(backupPath: String)
}

struct SystemProxyConfigurator: Sendable {
    private static let allowedHardware: Set<String> = ["AirPort", "Wi-Fi", "Ethernet"]

    static func validatePACURL(_ raw: String) throws -> String {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host?.lowercased(),
              (host == "127.0.0.1" || host == "localhost" || host == "::1") else {
            throw ProxyConfigurationError.invalidArguments("PAC URL must target loopback (127.0.0.1 / localhost)")
        }
        return url.absoluteString
    }

    static func validatePort(_ port: Int) throws -> Int {
        guard (0...65535).contains(port) else {
            throw ProxyConfigurationError.invalidArguments("Port \(port) out of range 0...65535")
        }
        return port
    }

    static func validateBackupPath(_ path: String) throws -> URL {
        guard path.hasPrefix("/"),
              path.hasSuffix(".plist"),
              !path.contains("/../"),
              !path.hasSuffix("/..") else {
            throw ProxyConfigurationError.invalidArguments("Backup path must be an absolute .plist path")
        }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    static func execute(_ action: ProxyAction) throws {
        // Reading network services for backup does not require admin authorization.
        if case .save(let path) = action {
            guard let readPrefs = SCPreferencesCreate(nil, "V2RayX" as CFString, nil),
                  let rawServices = SCPreferencesGetValue(readPrefs, kSCPrefNetworkServices) as? [String: [String: Any]] else {
                throw ProxyConfigurationError.preferencesUnavailable
            }
            let url = try validateBackupPath(path)
            let parent = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let nsDict = rawServices as NSDictionary
            guard nsDict.write(to: url, atomically: true) else {
                throw ProxyConfigurationError.backupWriteFailed(url.path)
            }
            return
        }

        var authRef: AuthorizationRef?
        let prefs: SCPreferences

        if geteuid() == 0 {
            guard let created = SCPreferencesCreate(nil, "V2RayX" as CFString, nil) else {
                throw ProxyConfigurationError.preferencesUnavailable
            }
            prefs = created
        } else {
            let rightName = "system.services.systemconfiguration.network"
            let flags: AuthorizationFlags = [.extendRights, .interactionAllowed, .preAuthorize]
            let status: OSStatus = rightName.withCString { cName in
                var item = AuthorizationItem(name: cName, valueLength: 0, value: nil, flags: 0)
                return withUnsafeMutablePointer(to: &item) { itemPtr in
                    var rights = AuthorizationRights(count: 1, items: itemPtr)
                    return AuthorizationCreate(&rights, nil, flags, &authRef)
                }
            }
            guard status == errAuthorizationSuccess, let validAuth = authRef else {
                throw ProxyConfigurationError.authorizationFailed(status)
            }
            guard let created = SCPreferencesCreateWithAuthorization(nil, "V2RayX" as CFString, nil, validAuth) else {
                AuthorizationFree(validAuth, [])
                throw ProxyConfigurationError.preferencesUnavailable
            }
            prefs = created
        }

        defer {
            if let authRef {
                AuthorizationFree(authRef, [])
            }
        }

        guard let rawServices = SCPreferencesGetValue(prefs, kSCPrefNetworkServices) as? [String: [String: Any]] else {
            throw ProxyConfigurationError.preferencesUnavailable
        }

        var originalServices: [String: [String: Any]]?
        if case .restore(let path) = action {
            let url = try validateBackupPath(path)
            guard let loaded = NSDictionary(contentsOf: url) as? [String: [String: Any]] else {
                throw ProxyConfigurationError.backupReadFailed(url.path)
            }
            originalServices = loaded
        }

        let validatedPAC: String?
        let validatedSocksPort: Int
        let validatedHttpPort: Int
        switch action {
        case .auto(let pacURL):
            validatedPAC = try validatePACURL(pacURL)
            validatedSocksPort = 0
            validatedHttpPort = 0
        case .global(let socks, let http):
            validatedPAC = nil
            validatedSocksPort = try validatePort(socks)
            validatedHttpPort = try validatePort(http)
        default:
            validatedPAC = nil
            validatedSocksPort = 0
            validatedHttpPort = 0
        }

        guard SCPreferencesLock(prefs, true) else {
            throw ProxyConfigurationError.lockFailed(String(cString: SCErrorString(SCError())))
        }
        defer {
            SCPreferencesUnlock(prefs)
        }

        for (serviceKey, serviceDict) in rawServices {
            guard shouldManageService(serviceDict) else { continue }

            var proxies = (serviceDict[kSCEntNetProxies as String] as? [String: Any]) ?? [:]
            proxies[kCFNetworkProxiesHTTPEnable as String] = 0
            proxies[kCFNetworkProxiesHTTPSEnable as String] = 0
            proxies[kCFNetworkProxiesProxyAutoConfigEnable as String] = 0
            proxies[kCFNetworkProxiesSOCKSEnable as String] = 0

            switch action {
            case .off:
                break
            case .restore:
                if let savedService = originalServices?[serviceKey],
                   let savedProxies = savedService[kSCEntNetProxies as String] as? [String: Any] {
                    proxies = savedProxies
                }
            case .auto:
                if let pac = validatedPAC {
                    proxies[kCFNetworkProxiesProxyAutoConfigURLString as String] = pac
                    proxies[kCFNetworkProxiesProxyAutoConfigEnable as String] = 1
                }
            case .global:
                if validatedSocksPort > 0 {
                    proxies[kCFNetworkProxiesSOCKSProxy as String] = "127.0.0.1"
                    proxies[kCFNetworkProxiesSOCKSPort as String] = validatedSocksPort
                    proxies[kCFNetworkProxiesSOCKSEnable as String] = 1
                }
                if validatedHttpPort > 0 {
                    proxies[kCFNetworkProxiesHTTPProxy as String] = "127.0.0.1"
                    proxies[kCFNetworkProxiesHTTPSProxy as String] = "127.0.0.1"
                    proxies[kCFNetworkProxiesHTTPPort as String] = validatedHttpPort
                    proxies[kCFNetworkProxiesHTTPSPort as String] = validatedHttpPort
                    proxies[kCFNetworkProxiesHTTPEnable as String] = 1
                    proxies[kCFNetworkProxiesHTTPSEnable as String] = 1
                }
            case .save:
                break
            }

            let path = "/\(kSCPrefNetworkServices as String)/\(serviceKey)/\(kSCEntNetProxies as String)" as CFString
            SCPreferencesPathSetValue(prefs, path, proxies as CFDictionary)
        }

        guard SCPreferencesCommitChanges(prefs), SCPreferencesApplyChanges(prefs) else {
            throw ProxyConfigurationError.commitFailed(String(cString: SCErrorString(SCError())))
        }
        SCPreferencesSynchronize(prefs)
    }

    private static func shouldManageService(_ serviceDict: [String: Any]) -> Bool {
        if let inactive = serviceDict["__INACTIVE__"] as? Int, inactive != 0 {
            return false
        }
        guard let interface = serviceDict["Interface"] as? [String: Any] else {
            return false
        }
        if let hardware = interface["Hardware"] as? String, allowedHardware.contains(hardware) {
            return true
        }
        if let type = interface["Type"] as? String, type == "Ethernet" {
            return true
        }
        return false
    }
}
