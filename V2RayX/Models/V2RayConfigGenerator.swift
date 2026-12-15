import Foundation

public enum ConfigGenerationError: LocalizedError {
    case noAvailableOutbound
    case invalidCustomOutboundJSON(String)
    case serializationFailed

    public var errorDescription: String? {
        switch self {
        case .noAvailableOutbound:
            return "No available server profile to generate V2Ray configuration."
        case .invalidCustomOutboundJSON(let tag):
            return "Custom outbound JSON for '\(tag)' is not a valid JSON object."
        case .serializationFailed:
            return "Failed to serialize V2Ray configuration JSON."
        }
    }
}

public struct V2RayConfigGenerator: Sendable {
    public static func generateConfigObject(
        settings: AppSettings,
        subscriptionProfiles: [ServerProfile] = [],
        logDirectory: URL
    ) throws -> [String: Any] {
        let listenAddress = settings.shareOverLAN ? "0.0.0.0" : "127.0.0.1"

        let inbounds: [[String: Any]] = [
            [
                "tag": "socksinbound",
                "port": settings.localSocksPort,
                "listen": listenAddress,
                "protocol": "socks",
                "settings": [
                    "auth": "noauth",
                    "udp": settings.udpSupport,
                    "ip": "127.0.0.1"
                ] as [String: Any]
            ],
            [
                "tag": "httpinbound",
                "port": settings.localHttpPort,
                "listen": listenAddress,
                "protocol": "http",
                "settings": [
                    "timeout": 0
                ]
            ]
        ]

        let dnsServers = settings.dnsServers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let allProfiles = settings.profiles + subscriptionProfiles
        var uniqueOutbounds: [String: [String: Any]] = [:]
        var proxyTags: [String] = []

        for profile in allProfiles {
            let outbound = try makeOutboundObject(from: profile)
            let resolvedTag = (outbound["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !resolvedTag.isEmpty, !AppSettings.reservedTags.contains(resolvedTag) else {
                continue
            }
            if uniqueOutbounds[resolvedTag] == nil {
                proxyTags.append(resolvedTag)
            }
            uniqueOutbounds[resolvedTag] = outbound
        }

        let directOutbound: [String: Any] = [
            "protocol": "freedom",
            "tag": "direct",
            "settings": [:] as [String: Any]
        ]
        let declineOutbound: [String: Any] = [
            "protocol": "blackhole",
            "tag": "decline",
            "settings": [:] as [String: Any]
        ]
        uniqueOutbounds["direct"] = directOutbound
        uniqueOutbounds["decline"] = declineOutbound

        let activeRuleSet = settings.routingRuleSets.first(where: { $0.id == settings.selectedRoutingRuleSetID })
            ?? settings.routingRuleSets.first
            ?? RoutingRuleSet.presetBypassCNPrivateApple

        let selectedProfile = allProfiles.first(where: { $0.id == settings.selectedProfileID }) ?? allProfiles.first

        var generatedRules: [[String: Any]] = []
        var referencedTags: [String] = []
        var usesBalancer = false

        for rule in activeRuleSet.rules {
            var dict: [String: Any] = ["type": "field"]
            if !rule.domains.isEmpty {
                dict["domain"] = rule.domains
            }
            if !rule.ips.isEmpty {
                dict["ip"] = rule.ips
            }
            if !rule.port.isEmpty {
                if let numericPort = Int(rule.port) {
                    dict["port"] = numericPort
                } else {
                    dict["port"] = rule.port
                }
            }
            if !rule.network.isEmpty {
                dict["network"] = rule.network
            }
            if !rule.inboundTags.isEmpty {
                dict["inboundTag"] = rule.inboundTags
            }
            if !rule.protocols.isEmpty {
                dict["protocol"] = rule.protocols
            }

            if let balancer = rule.balancerTag, !balancer.isEmpty {
                dict["balancerTag"] = balancer
                usesBalancer = true
            } else if rule.outboundTag == "main" {
                if settings.useMultipleServers {
                    dict["balancerTag"] = "balance"
                    usesBalancer = true
                } else {
                    guard let selected = selectedProfile, !selected.tag.isEmpty else {
                        throw ConfigGenerationError.noAvailableOutbound
                    }
                    dict["outboundTag"] = selected.tag
                    if !referencedTags.contains(selected.tag) {
                        referencedTags.append(selected.tag)
                    }
                }
            } else {
                dict["outboundTag"] = rule.outboundTag
                if !referencedTags.contains(rule.outboundTag) {
                    referencedTags.append(rule.outboundTag)
                }
            }

            generatedRules.append(dict)
        }

        var routingDict: [String: Any] = [
            "domainStrategy": activeRuleSet.domainStrategy.rawValue,
            "rules": generatedRules
        ]

        var finalOutbounds: [[String: Any]] = []
        if usesBalancer {
            guard !proxyTags.isEmpty else {
                throw ConfigGenerationError.noAvailableOutbound
            }
            routingDict["balancers"] = [
                [
                    "tag": "balance",
                    "selector": proxyTags
                ]
            ]
            for tag in proxyTags {
                if let ob = uniqueOutbounds[tag] {
                    finalOutbounds.append(ob)
                }
            }
            finalOutbounds.append(directOutbound)
            finalOutbounds.append(declineOutbound)
        } else {
            if let selected = selectedProfile,
               referencedTags.contains(selected.tag),
               let selectedOb = uniqueOutbounds[selected.tag] {
                finalOutbounds.append(selectedOb)
            }
            for tag in referencedTags {
                if tag == selectedProfile?.tag { continue }
                if let ob = uniqueOutbounds[tag] {
                    finalOutbounds.append(ob)
                }
            }
            if finalOutbounds.isEmpty {
                throw ConfigGenerationError.noAvailableOutbound
            }
        }

        let logDict: [String: Any] = [
            "access": logDirectory.appendingPathComponent("access.log").path,
            "error": logDirectory.appendingPathComponent("error.log").path,
            "loglevel": settings.logLevel.rawValue
        ]

        return [
            "log": logDict,
            "dns": [
                "servers": dnsServers.isEmpty ? ["localhost"] : dnsServers
            ],
            "inbounds": inbounds,
            "outbounds": finalOutbounds,
            "routing": routingDict
        ]
    }

    public static func generateConfigJSON(
        settings: AppSettings,
        subscriptionProfiles: [ServerProfile] = [],
        logDirectory: URL,
        prettyPrinted: Bool = true
    ) throws -> Data {
        let obj = try generateConfigObject(
            settings: settings,
            subscriptionProfiles: subscriptionProfiles,
            logDirectory: logDirectory
        )
        let options: JSONSerialization.WritingOptions = prettyPrinted ? [.prettyPrinted, .sortedKeys] : []
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: options) else {
            throw ConfigGenerationError.serializationFailed
        }
        return data
    }

    public static func makeOutboundObject(from profile: ServerProfile) throws -> [String: Any] {
        if profile.protocolType == .custom {
            guard let data = profile.customOutboundJSON.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ConfigGenerationError.invalidCustomOutboundJSON(profile.tag)
            }
            var mutable = json
            if mutable["tag"] == nil && !profile.tag.isEmpty {
                mutable["tag"] = profile.tag
            }
            return mutable
        }

        let trimmedAddress = profile.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let settingsDict: [String: Any]

        switch profile.protocolType {
        case .vmess:
            settingsDict = [
                "vnext": [
                    [
                        "address": trimmedAddress,
                        "port": profile.port,
                        "users": [
                            [
                                "id": profile.userId.trimmingCharacters(in: .whitespacesAndNewlines),
                                "alterId": profile.alterId,
                                "security": profile.vmessSecurity.rawValue,
                                "level": profile.level
                            ] as [String: Any]
                        ]
                    ] as [String: Any]
                ]
            ]
        case .vless:
            var user: [String: Any] = [
                "id": profile.userId.trimmingCharacters(in: .whitespacesAndNewlines),
                "encryption": profile.vlessEncryption.isEmpty ? "none" : profile.vlessEncryption,
                "level": profile.level
            ]
            if !profile.flow.isEmpty {
                user["flow"] = profile.flow
            }
            settingsDict = [
                "vnext": [
                    [
                        "address": trimmedAddress,
                        "port": profile.port,
                        "users": [user]
                    ] as [String: Any]
                ]
            ]
        case .shadowsocks:
            settingsDict = [
                "servers": [
                    [
                        "address": trimmedAddress,
                        "port": profile.port,
                        "method": profile.ssMethod,
                        "password": profile.password
                    ] as [String: Any]
                ]
            ]
        case .trojan:
            settingsDict = [
                "servers": [
                    [
                        "address": trimmedAddress,
                        "port": profile.port,
                        "password": profile.password,
                        "level": profile.level
                    ] as [String: Any]
                ]
            ]
        case .custom:
            settingsDict = [:]
        }

        var streamSettings: [String: Any] = [
            "network": profile.network.rawValue,
            "security": profile.security.rawValue
        ]

        if profile.security == .tls {
            var tlsDict: [String: Any] = [
                "allowInsecure": profile.tlsAllowInsecure
            ]
            let sni = profile.tlsServerName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sni.isEmpty {
                tlsDict["serverName"] = sni
            }
            let alpn = profile.tlsALPN.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !alpn.isEmpty {
                tlsDict["alpn"] = alpn
            }
            streamSettings["tlsSettings"] = tlsDict
        }

        switch profile.network {
        case .tcp:
            if let data = profile.tcpHeaderJSON.data(using: .utf8),
               let headerObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                streamSettings["tcpSettings"] = ["header": headerObj]
            } else {
                streamSettings["tcpSettings"] = ["header": ["type": "none"]]
            }
        case .ws:
            var wsDict: [String: Any] = [
                "path": profile.wsPath.trimmingCharacters(in: .whitespacesAndNewlines)
            ]
            if let data = profile.wsHeadersJSON.data(using: .utf8),
               let headersObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               !headersObj.isEmpty {
                wsDict["headers"] = headersObj
            }
            streamSettings["wsSettings"] = wsDict
        case .grpc:
            streamSettings["grpcSettings"] = [
                "serviceName": profile.grpcServiceName.trimmingCharacters(in: .whitespacesAndNewlines)
            ]
        case .http:
            var httpDict: [String: Any] = ["path": profile.httpPath]
            let hosts = profile.httpHosts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !hosts.isEmpty {
                httpDict["host"] = hosts
            }
            streamSettings["httpSettings"] = httpDict
        case .kcp:
            let k = profile.kcpSettings
            var kcpDict: [String: Any] = [
                "mtu": k.mtu,
                "tti": k.tti,
                "uplinkCapacity": k.uplinkCapacity,
                "downlinkCapacity": k.downlinkCapacity,
                "congestion": k.congestion,
                "readBufferSize": k.readBufferSize,
                "writeBufferSize": k.writeBufferSize,
                "header": ["type": k.headerType]
            ]
            if !k.seed.isEmpty {
                kcpDict["seed"] = k.seed
            }
            streamSettings["kcpSettings"] = kcpDict
        case .quic:
            let q = profile.quicSettings
            streamSettings["quicSettings"] = [
                "security": q.security,
                "key": q.key,
                "header": ["type": q.headerType]
            ] as [String: Any]
        }

        if profile.tcpFastOpen {
            streamSettings["sockopt"] = ["tcpFastOpen": true]
        }

        var outbound: [String: Any] = [
            "tag": profile.tag,
            "protocol": profile.protocolType.rawValue,
            "settings": settingsDict,
            "streamSettings": streamSettings,
            "mux": [
                "enabled": profile.muxEnabled,
                "concurrency": profile.muxConcurrency
            ] as [String: Any]
        ]

        let sendThrough = profile.sendThrough.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sendThrough.isEmpty && sendThrough != "0.0.0.0" {
            outbound["sendThrough"] = sendThrough
        }

        return outbound
    }

    public static func extractInboundPorts(fromCustomConfigData data: Data) -> (socksPort: Int, httpPort: Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (0, 0)
        }
        var socksPort = 0
        var httpPort = 0

        if let inbounds = root["inbounds"] as? [[String: Any]] {
            for inbound in inbounds {
                guard let proto = inbound["protocol"] as? String,
                      let port = inbound["port"] as? Int else { continue }
                if proto == "socks", socksPort == 0 {
                    socksPort = port
                } else if proto == "http", httpPort == 0 {
                    httpPort = port
                }
            }
        }

        // Backward compatibility with legacy v3/v4 inbound + inboundDetour format
        if let legacyInbound = root["inbound"] as? [String: Any],
           let proto = legacyInbound["protocol"] as? String,
           let port = legacyInbound["port"] as? Int {
            if proto == "socks", socksPort == 0 { socksPort = port }
            if proto == "http", httpPort == 0 { httpPort = port }
        }
        if let detours = root["inboundDetour"] as? [[String: Any]] {
            for detour in detours {
                guard let proto = detour["protocol"] as? String,
                      let port = detour["port"] as? Int else { continue }
                if proto == "socks", socksPort == 0 { socksPort = port }
                if proto == "http", httpPort == 0 { httpPort = port }
            }
        }

        return (socksPort, httpPort)
    }
}
