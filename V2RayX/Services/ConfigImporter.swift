import Foundation

public struct ImportResult: Sendable, Equatable {
    public var profiles: [ServerProfile] = []
    public var ruleSets: [RoutingRuleSet] = []

    public init(profiles: [ServerProfile] = [], ruleSets: [RoutingRuleSet] = []) {
        self.profiles = profiles
        self.ruleSets = ruleSets
    }

    public mutating func merge(_ other: ImportResult) {
        profiles.append(contentsOf: other.profiles)
        ruleSets.append(contentsOf: other.ruleSets)
    }
}

public struct ConfigImporter: Sendable {
    public static func decodeBase64(_ raw: String) -> String? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard !trimmed.isEmpty else { return nil }
        let remainder = trimmed.count % 4
        let padded = remainder == 0 ? trimmed : trimmed + String(repeating: "=", count: 4 - remainder)
        guard let data = Data(base64Encoded: padded, options: .ignoreUnknownCharacters) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public static func importFromURI(_ raw: String) -> ServerProfile? {
        let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = link.lowercased()
        if lower.hasPrefix("vmess://") {
            return parseVMessLink(link)
        } else if lower.hasPrefix("vless://") {
            return parseVLESSLink(link)
        } else if lower.hasPrefix("ss://") {
            return parseShadowsocksLink(link)
        } else if lower.hasPrefix("trojan://") {
            return parseTrojanLink(link)
        }
        return nil
    }

    public static func parseVMessLink(_ link: String) -> ServerProfile? {
        guard link.lowercased().hasPrefix("vmess://") else { return nil }
        let payload = String(link.dropFirst("vmess://".count))
        guard let decoded = decodeBase64(payload),
              let data = decoded.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let address = (json["add"] as? String) ?? ""
        let port: Int
        if let p = json["port"] as? Int {
            port = p
        } else if let pStr = json["port"] as? String, let p = Int(pStr) {
            port = p
        } else {
            return nil
        }
        let userId = (json["id"] as? String) ?? ""
        guard !address.isEmpty, port > 0, !userId.isEmpty else { return nil }

        let alterId: Int
        if let a = json["aid"] as? Int {
            alterId = a
        } else if let aStr = json["aid"] as? String, let a = Int(aStr) {
            alterId = a
        } else {
            alterId = 0
        }

        let tag = (json["ps"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "\(address):\(port)"
        let rawNet = (json["net"] as? String)?.lowercased() ?? "tcp"
        let network: TransportNetwork
        switch rawNet {
        case "ws": network = .ws
        case "grpc": network = .grpc
        case "h2", "http": network = .http
        case "kcp": network = .kcp
        case "quic": network = .quic
        default: network = .tcp
        }

        var profile = ServerProfile(
            tag: tag,
            protocolType: .vmess,
            address: address,
            port: port,
            userId: userId,
            alterId: alterId,
            network: network
        )

        if let scy = json["scy"] as? String, let sec = VMessSecurity(rawValue: scy) {
            profile.vmessSecurity = sec
        }

        let host = (json["host"] as? String) ?? ""
        let path = (json["path"] as? String) ?? ""
        let type = (json["type"] as? String) ?? "none"

        switch network {
        case .ws:
            profile.wsPath = path
            if !host.isEmpty {
                profile.wsHeadersJSON = makeJSONString(["Host": host]) ?? "{}"
            }
        case .http:
            profile.httpPath = path
            if !host.isEmpty {
                profile.httpHosts = host.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
        case .grpc:
            profile.grpcServiceName = path
        case .kcp:
            if KCPSettings.headerTypes.contains(type) {
                profile.kcpSettings.headerType = type
            }
        case .quic:
            profile.quicSettings.key = path
            if QUICSettings.securityTypes.contains(host) {
                profile.quicSettings.security = host
            }
            if KCPSettings.headerTypes.contains(type) {
                profile.quicSettings.headerType = type
            }
        case .tcp:
            if type == "http" {
                var header: [String: Any] = ["type": "http"]
                if !host.isEmpty {
                    header["request"] = ["headers": ["Host": host.split(separator: ",").map(String.init)]]
                }
                profile.tcpHeaderJSON = makeJSONString(header) ?? "{\"type\": \"none\"}"
            }
        }

        if let tls = json["tls"] as? String, tls.lowercased() == "tls" {
            profile.security = .tls
            let sni = (json["sni"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (host.isEmpty ? address : host)
            profile.tlsServerName = sni
            if let alpn = json["alpn"] as? String, !alpn.isEmpty {
                profile.tlsALPN = alpn.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
        }

        return profile
    }

    public static func parseVLESSLink(_ link: String) -> ServerProfile? {
        guard link.lowercased().hasPrefix("vless://"),
              let components = URLComponents(string: link),
              let host = components.host, !host.isEmpty,
              let port = components.port, port > 0,
              let user = components.user, !user.isEmpty else {
            return nil
        }

        let query = queryDictionary(from: components)
        let tag = components.fragment?.removingPercentEncoding.flatMap { $0.isEmpty ? nil : $0 } ?? "\(host):\(port)"
        let rawType = (query["type"] ?? "tcp").lowercased()
        let network: TransportNetwork = switch rawType {
        case "ws": .ws
        case "grpc": .grpc
        case "http", "h2": .http
        case "kcp": .kcp
        case "quic": .quic
        default: .tcp
        }

        var profile = ServerProfile(
            tag: tag,
            protocolType: .vless,
            address: host,
            port: port,
            userId: user,
            vlessEncryption: query["encryption"] ?? "none",
            flow: query["flow"] ?? "",
            network: network
        )

        applyCommonQueryTransport(&profile, query: query, fallbackHost: host)
        return profile
    }

    public static func parseTrojanLink(_ link: String) -> ServerProfile? {
        guard link.lowercased().hasPrefix("trojan://"),
              let components = URLComponents(string: link),
              let host = components.host, !host.isEmpty,
              let port = components.port, port > 0,
              let password = components.user?.removingPercentEncoding, !password.isEmpty else {
            return nil
        }

        let query = queryDictionary(from: components)
        let tag = components.fragment?.removingPercentEncoding.flatMap { $0.isEmpty ? nil : $0 } ?? "\(host):\(port)"
        let rawType = (query["type"] ?? "tcp").lowercased()
        let network: TransportNetwork = switch rawType {
        case "ws": .ws
        case "grpc": .grpc
        case "http", "h2": .http
        default: .tcp
        }

        var profile = ServerProfile(
            tag: tag,
            protocolType: .trojan,
            address: host,
            port: port,
            password: password,
            network: network,
            security: .tls,
            tlsServerName: query["sni"] ?? query["peer"] ?? host
        )

        applyCommonQueryTransport(&profile, query: query, fallbackHost: host, defaultTLS: true)
        return profile
    }

    public static func parseShadowsocksLink(_ link: String) -> ServerProfile? {
        guard link.lowercased().hasPrefix("ss://") else { return nil }

        // SIP002: ss://base64(method:password)@host:port#tag
        if let components = URLComponents(string: link),
           let host = components.host, !host.isEmpty,
           let port = components.port, port > 0,
           let user = components.user, !user.isEmpty {
            let credentials = decodeBase64(user) ?? user
            if let colonIndex = credentials.firstIndex(of: ":") {
                let method = String(credentials[..<colonIndex])
                let password = String(credentials[credentials.index(after: colonIndex)...])
                let tag = components.fragment?.removingPercentEncoding.flatMap { $0.isEmpty ? nil : $0 } ?? "\(host):\(port)"
                if !method.isEmpty && !password.isEmpty {
                    return ServerProfile(
                        tag: tag,
                        protocolType: .shadowsocks,
                        address: host,
                        port: port,
                        ssMethod: method,
                        password: password
                    )
                }
            }
        }

        // Legacy: ss://base64(method:password@host:port)#tag
        let body = String(link.dropFirst("ss://".count))
        let parts = body.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let encoded = String(parts[0])
        let fragment = parts.count > 1 ? String(parts[1]).removingPercentEncoding : nil
        guard let decoded = decodeBase64(encoded),
              let atIndex = decoded.lastIndex(of: "@") else {
            return nil
        }

        let userInfo = String(decoded[..<atIndex])
        let hostPort = String(decoded[decoded.index(after: atIndex)...])
        guard let colonUser = userInfo.firstIndex(of: ":"),
              let colonHost = hostPort.lastIndex(of: ":") else {
            return nil
        }

        let method = String(userInfo[..<colonUser])
        let password = String(userInfo[userInfo.index(after: colonUser)...])
        let host = String(hostPort[..<colonHost])
        let portString = String(hostPort[hostPort.index(after: colonHost)...])
        guard let port = Int(portString), port > 0, !host.isEmpty, !method.isEmpty else {
            return nil
        }

        let tag = fragment.flatMap { $0.isEmpty ? nil : $0 } ?? "\(host):\(port)"
        return ServerProfile(
            tag: tag,
            protocolType: .shadowsocks,
            address: host,
            port: port,
            ssMethod: method,
            password: password
        )
    }

    public static func importFromJSONData(_ data: Data) -> ImportResult {
        var result = ImportResult()
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return result
        }

        var rawOutbounds: [[String: Any]] = []
        if let outbounds = root["outbounds"] as? [[String: Any]] {
            rawOutbounds.append(contentsOf: outbounds)
        }
        if let outbound = root["outbound"] as? [String: Any] {
            rawOutbounds.append(outbound)
        }
        if let detours = root["outboundDetour"] as? [[String: Any]] {
            rawOutbounds.append(contentsOf: detours)
        }

        for ob in rawOutbounds {
            if let profile = parseOutboundJSON(ob) {
                result.profiles.append(profile)
            }
        }

        // Single Shadowsocks JSON config format
        if let server = root["server"] as? String,
           let port = root["server_port"] as? Int,
           let password = root["password"] as? String,
           let method = root["method"] as? String {
            let tag = (root["remarks"] as? String) ?? "\(server):\(port)"
            result.profiles.append(
                ServerProfile(
                    tag: tag,
                    protocolType: .shadowsocks,
                    address: server,
                    port: port,
                    ssMethod: method,
                    password: password,
                    tcpFastOpen: (root["fast_open"] as? Bool) ?? false
                )
            )
        }

        // Routing rules
        var rawRoutings: [[String: Any]] = []
        if let routing = root["routing"] as? [String: Any] {
            rawRoutings.append(routing)
        }
        if let routings = root["routings"] as? [[String: Any]] {
            rawRoutings.append(contentsOf: routings)
        }
        for rawRouting in rawRoutings {
            if let ruleSet = parseRoutingJSON(rawRouting) {
                result.ruleSets.append(ruleSet)
            }
        }

        return result
    }

    public static func importFromJSONFiles(_ urls: [URL]) -> ImportResult {
        var combined = ImportResult()
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { continue }
            combined.merge(importFromJSONData(data))
        }
        return combined
    }

    public static func parseSubscriptionBody(_ body: String) -> [ServerProfile] {
        let content = decodeBase64(body) ?? body
        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n")
        return lines.compactMap { importFromURI(String($0)) }
    }

    public static func fetchHTTPSubscription(_ link: String) async throws -> [ServerProfile] {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            return []
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        guard let body = String(data: data, encoding: .utf8) else { return [] }
        return parseSubscriptionBody(body)
    }

    // MARK: - Private helpers

    private static func queryDictionary(from components: URLComponents) -> [String: String] {
        var dict: [String: String] = [:]
        for item in components.queryItems ?? [] {
            dict[item.name.lowercased()] = item.value ?? ""
        }
        return dict
    }

    private static func applyCommonQueryTransport(
        _ profile: inout ServerProfile,
        query: [String: String],
        fallbackHost: String,
        defaultTLS: Bool = false
    ) {
        let security = (query["security"] ?? (defaultTLS ? "tls" : "none")).lowercased()
        if security == "tls" {
            profile.security = .tls
            profile.tlsServerName = (query["sni"] ?? query["peer"]).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackHost
            if let allowInsecure = query["allowinsecure"], allowInsecure == "1" || allowInsecure.lowercased() == "true" {
                profile.tlsAllowInsecure = true
            }
            if let alpn = query["alpn"], !alpn.isEmpty {
                profile.tlsALPN = alpn.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
        } else {
            profile.security = .none
        }

        switch profile.network {
        case .ws:
            profile.wsPath = query["path"] ?? ""
            if let host = query["host"], !host.isEmpty {
                profile.wsHeadersJSON = makeJSONString(["Host": host]) ?? "{}"
            }
        case .grpc:
            profile.grpcServiceName = query["servicename"] ?? query["path"] ?? ""
        case .http:
            profile.httpPath = query["path"] ?? ""
            if let host = query["host"], !host.isEmpty {
                profile.httpHosts = host.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
        case .kcp:
            if let headerType = query["headertype"], KCPSettings.headerTypes.contains(headerType) {
                profile.kcpSettings.headerType = headerType
            }
        case .quic:
            profile.quicSettings.key = query["key"] ?? ""
            if let qSec = query["quicsecurity"], QUICSettings.securityTypes.contains(qSec) {
                profile.quicSettings.security = qSec
            }
            if let headerType = query["headertype"], KCPSettings.headerTypes.contains(headerType) {
                profile.quicSettings.headerType = headerType
            }
        case .tcp:
            break
        }
    }

    private static func parseOutboundJSON(_ ob: [String: Any]) -> ServerProfile? {
        guard let proto = (ob["protocol"] as? String)?.lowercased() else { return nil }
        if proto == "freedom" || proto == "blackhole" {
            return nil
        }
        let tag = (ob["tag"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "imported-\(proto)"
        if AppSettings.reservedTags.contains(tag) {
            return nil
        }

        if proto == "vmess",
           let settings = ob["settings"] as? [String: Any],
           let vnext = (settings["vnext"] as? [[String: Any]])?.first,
           let address = vnext["address"] as? String,
           let port = vnext["port"] as? Int,
           let user = (vnext["users"] as? [[String: Any]])?.first,
           let userId = user["id"] as? String {
            var profile = ServerProfile(
                tag: tag,
                protocolType: .vmess,
                address: address,
                port: port,
                sendThrough: (ob["sendThrough"] as? String) ?? "0.0.0.0",
                userId: userId,
                alterId: (user["alterId"] as? Int) ?? 0,
                level: (user["level"] as? Int) ?? 0,
                vmessSecurity: VMessSecurity(rawValue: (user["security"] as? String) ?? "auto") ?? .auto
            )
            applyStreamSettingsJSON(&profile, stream: ob["streamSettings"] as? [String: Any], mux: ob["mux"] as? [String: Any])
            return profile
        }

        if proto == "vless",
           let settings = ob["settings"] as? [String: Any],
           let vnext = (settings["vnext"] as? [[String: Any]])?.first,
           let address = vnext["address"] as? String,
           let port = vnext["port"] as? Int,
           let user = (vnext["users"] as? [[String: Any]])?.first,
           let userId = user["id"] as? String {
            var profile = ServerProfile(
                tag: tag,
                protocolType: .vless,
                address: address,
                port: port,
                sendThrough: (ob["sendThrough"] as? String) ?? "0.0.0.0",
                userId: userId,
                level: (user["level"] as? Int) ?? 0,
                vlessEncryption: (user["encryption"] as? String) ?? "none",
                flow: (user["flow"] as? String) ?? ""
            )
            applyStreamSettingsJSON(&profile, stream: ob["streamSettings"] as? [String: Any], mux: ob["mux"] as? [String: Any])
            return profile
        }

        if proto == "shadowsocks",
           let settings = ob["settings"] as? [String: Any],
           let server = (settings["servers"] as? [[String: Any]])?.first,
           let address = server["address"] as? String,
           let port = server["port"] as? Int,
           let method = server["method"] as? String,
           let password = server["password"] as? String {
            var profile = ServerProfile(
                tag: tag,
                protocolType: .shadowsocks,
                address: address,
                port: port,
                ssMethod: method,
                password: password
            )
            applyStreamSettingsJSON(&profile, stream: ob["streamSettings"] as? [String: Any], mux: ob["mux"] as? [String: Any])
            return profile
        }

        if proto == "trojan",
           let settings = ob["settings"] as? [String: Any],
           let server = (settings["servers"] as? [[String: Any]])?.first,
           let address = server["address"] as? String,
           let port = server["port"] as? Int,
           let password = server["password"] as? String {
            var profile = ServerProfile(
                tag: tag,
                protocolType: .trojan,
                address: address,
                port: port,
                password: password
            )
            applyStreamSettingsJSON(&profile, stream: ob["streamSettings"] as? [String: Any], mux: ob["mux"] as? [String: Any])
            return profile
        }

        // Preserve any other protocol as Custom JSON outbound
        if let jsonString = makeJSONString(ob, pretty: true) {
            return ServerProfile(
                tag: tag,
                protocolType: .custom,
                address: "",
                port: 0,
                customOutboundJSON: jsonString
            )
        }
        return nil
    }

    private static func applyStreamSettingsJSON(
        _ profile: inout ServerProfile,
        stream: [String: Any]?,
        mux: [String: Any]?
    ) {
        if let stream {
            if let netStr = stream["network"] as? String,
               let net = TransportNetwork(rawValue: netStr.lowercased()) {
                profile.network = net
            }
            if let secStr = stream["security"] as? String,
               let sec = TLSSecurity(rawValue: secStr.lowercased()) {
                profile.security = sec
            }
            if let tls = stream["tlsSettings"] as? [String: Any] {
                profile.tlsServerName = (tls["serverName"] as? String) ?? ""
                profile.tlsAllowInsecure = (tls["allowInsecure"] as? Bool) ?? false
                if let alpn = tls["alpn"] as? [String] {
                    profile.tlsALPN = alpn
                }
            }
            if let ws = stream["wsSettings"] as? [String: Any] {
                profile.wsPath = (ws["path"] as? String) ?? ""
                if let headers = ws["headers"] as? [String: Any],
                   let headersStr = makeJSONString(headers, pretty: true) {
                    profile.wsHeadersJSON = headersStr
                }
            }
            if let grpc = stream["grpcSettings"] as? [String: Any] {
                profile.grpcServiceName = (grpc["serviceName"] as? String) ?? ""
            }
            if let http = stream["httpSettings"] as? [String: Any] {
                profile.httpPath = (http["path"] as? String) ?? ""
                profile.httpHosts = (http["host"] as? [String]) ?? []
            }
            if let tcp = stream["tcpSettings"] as? [String: Any],
               let header = tcp["header"] as? [String: Any],
               let headerStr = makeJSONString(header, pretty: true) {
                profile.tcpHeaderJSON = headerStr
            }
            if let kcp = stream["kcpSettings"] as? [String: Any] {
                if let mtu = kcp["mtu"] as? Int { profile.kcpSettings.mtu = mtu }
                if let tti = kcp["tti"] as? Int { profile.kcpSettings.tti = tti }
                if let uc = kcp["uplinkCapacity"] as? Int { profile.kcpSettings.uplinkCapacity = uc }
                if let dc = kcp["downlinkCapacity"] as? Int { profile.kcpSettings.downlinkCapacity = dc }
                if let cong = kcp["congestion"] as? Bool { profile.kcpSettings.congestion = cong }
                if let rb = kcp["readBufferSize"] as? Int { profile.kcpSettings.readBufferSize = rb }
                if let wb = kcp["writeBufferSize"] as? Int { profile.kcpSettings.writeBufferSize = wb }
                if let header = kcp["header"] as? [String: Any],
                   let headerType = header["type"] as? String {
                    profile.kcpSettings.headerType = headerType
                }
                if let seed = kcp["seed"] as? String {
                    profile.kcpSettings.seed = seed
                }
            }
            if let quic = stream["quicSettings"] as? [String: Any] {
                if let sec = quic["security"] as? String { profile.quicSettings.security = sec }
                if let key = quic["key"] as? String { profile.quicSettings.key = key }
                if let header = quic["header"] as? [String: Any],
                   let headerType = header["type"] as? String {
                    profile.quicSettings.headerType = headerType
                }
            }
            if let sockopt = stream["sockopt"] as? [String: Any] {
                profile.tcpFastOpen = (sockopt["tcpFastOpen"] as? Bool) ?? false
            }
        }
        if let mux {
            profile.muxEnabled = (mux["enabled"] as? Bool) ?? false
            profile.muxConcurrency = (mux["concurrency"] as? Int) ?? 8
        }
    }

    private static func parseRoutingJSON(_ raw: [String: Any]) -> RoutingRuleSet? {
        let source = (raw["settings"] as? [String: Any]) ?? raw
        guard let rawRules = source["rules"] as? [[String: Any]], !rawRules.isEmpty else {
            return nil
        }
        let name = (source["name"] as? String) ?? (raw["name"] as? String) ?? "Imported Rules"
        let strategy = DomainStrategy(rawValue: (source["domainStrategy"] as? String) ?? "AsIs") ?? .asIs

        var parsedRules: [RoutingRule] = []
        for item in rawRules {
            let domains = (item["domain"] as? [String]) ?? []
            let ips = (item["ip"] as? [String]) ?? []
            let port: String
            if let pStr = item["port"] as? String {
                port = pStr
            } else if let pInt = item["port"] as? Int {
                port = String(pInt)
            } else {
                port = ""
            }
            let network = (item["network"] as? String) ?? ""
            let inboundTags: [String]
            if let arr = item["inboundTag"] as? [String] {
                inboundTags = arr
            } else if let single = item["inboundTag"] as? String {
                inboundTags = [single]
            } else {
                inboundTags = []
            }
            let protocols: [String]
            if let arr = item["protocol"] as? [String] {
                protocols = arr
            } else if let single = item["protocol"] as? String {
                protocols = [single]
            } else {
                protocols = []
            }

            if domains.isEmpty && ips.isEmpty && port.isEmpty && network.isEmpty && inboundTags.isEmpty && protocols.isEmpty {
                continue
            }

            let outboundTag = (item["outboundTag"] as? String) ?? "main"
            let balancerTag = item["balancerTag"] as? String
            parsedRules.append(
                RoutingRule(
                    domains: domains,
                    ips: ips,
                    port: port,
                    network: network,
                    inboundTags: inboundTags,
                    protocols: protocols,
                    outboundTag: outboundTag,
                    balancerTag: balancerTag
                )
            )
        }

        guard !parsedRules.isEmpty else { return nil }
        if parsedRules.last?.port != "0-65535" {
            parsedRules.append(RoutingRule(port: "0-65535", outboundTag: "main"))
        }
        return RoutingRuleSet(name: name, domainStrategy: strategy, rules: parsedRules)
    }

    private static func makeJSONString(_ obj: Any, pretty: Bool = false) -> String? {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
