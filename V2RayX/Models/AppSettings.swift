import Foundation

public enum ProxyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case pac
    case global
    case manual

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pac: return "PAC Mode"
        case .global: return "Global Mode"
        case .manual: return "Manual Mode"
        }
    }
}

public enum OutboundProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case vmess
    case vless
    case shadowsocks
    case trojan
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vmess: return "VMess"
        case .vless: return "VLESS"
        case .shadowsocks: return "Shadowsocks"
        case .trojan: return "Trojan"
        case .custom: return "Custom JSON"
        }
    }
}

public enum TransportNetwork: String, Codable, CaseIterable, Identifiable, Sendable {
    case tcp
    case ws
    case grpc
    case http
    case kcp
    case quic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tcp: return "TCP"
        case .ws: return "WebSocket"
        case .grpc: return "gRPC"
        case .http: return "HTTP/2"
        case .kcp: return "mKCP"
        case .quic: return "QUIC"
        }
    }
}

public enum TLSSecurity: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case tls

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "None"
        case .tls: return "TLS"
        }
    }
}

public enum VMessSecurity: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case aes128GCM = "aes-128-gcm"
    case chacha20Poly1305 = "chacha20-poly1305"
    case none
    case zero

    public var id: String { rawValue }
}

public enum LogLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case error
    case warning
    case info
    case debug

    public var id: String { rawValue }
}

public enum DomainStrategy: String, Codable, CaseIterable, Identifiable, Sendable {
    case asIs = "AsIs"
    case ipIfNonMatch = "IPIfNonMatch"
    case ipOnDemand = "IPOnDemand"

    public var id: String { rawValue }
}

public struct KCPSettings: Codable, Equatable, Sendable {
    public var mtu: Int = 1350
    public var tti: Int = 20
    public var uplinkCapacity: Int = 5
    public var downlinkCapacity: Int = 20
    public var congestion: Bool = false
    public var readBufferSize: Int = 1
    public var writeBufferSize: Int = 1
    public var headerType: String = "none"
    public var seed: String = ""

    public static let headerTypes = ["none", "srtp", "utp", "wechat-video", "dtls", "wireguard"]

    public init(
        mtu: Int = 1350,
        tti: Int = 20,
        uplinkCapacity: Int = 5,
        downlinkCapacity: Int = 20,
        congestion: Bool = false,
        readBufferSize: Int = 1,
        writeBufferSize: Int = 1,
        headerType: String = "none",
        seed: String = ""
    ) {
        self.mtu = mtu
        self.tti = tti
        self.uplinkCapacity = uplinkCapacity
        self.downlinkCapacity = downlinkCapacity
        self.congestion = congestion
        self.readBufferSize = readBufferSize
        self.writeBufferSize = writeBufferSize
        self.headerType = headerType
        self.seed = seed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mtu = try c.decodeIfPresent(Int.self, forKey: .mtu) ?? 1350
        self.tti = try c.decodeIfPresent(Int.self, forKey: .tti) ?? 20
        self.uplinkCapacity = try c.decodeIfPresent(Int.self, forKey: .uplinkCapacity) ?? 5
        self.downlinkCapacity = try c.decodeIfPresent(Int.self, forKey: .downlinkCapacity) ?? 20
        self.congestion = try c.decodeIfPresent(Bool.self, forKey: .congestion) ?? false
        self.readBufferSize = try c.decodeIfPresent(Int.self, forKey: .readBufferSize) ?? 1
        self.writeBufferSize = try c.decodeIfPresent(Int.self, forKey: .writeBufferSize) ?? 1
        self.headerType = try c.decodeIfPresent(String.self, forKey: .headerType) ?? "none"
        self.seed = try c.decodeIfPresent(String.self, forKey: .seed) ?? ""
    }
}

public struct QUICSettings: Codable, Equatable, Sendable {
    public var security: String = "none"
    public var key: String = ""
    public var headerType: String = "none"

    public static let securityTypes = ["none", "aes-128-gcm", "chacha20-poly1305"]

    public init(security: String = "none", key: String = "", headerType: String = "none") {
        self.security = security
        self.key = key
        self.headerType = headerType
    }
}

public struct ServerProfile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var tag: String
    public var protocolType: OutboundProtocol
    public var address: String
    public var port: Int
    public var sendThrough: String

    // VMess / VLESS
    public var userId: String
    public var alterId: Int
    public var level: Int
    public var vmessSecurity: VMessSecurity
    public var vlessEncryption: String
    public var flow: String

    // Shadowsocks / Trojan
    public var ssMethod: String
    public var password: String

    // Stream / Transport
    public var network: TransportNetwork
    public var tcpHeaderJSON: String
    public var wsPath: String
    public var wsHeadersJSON: String
    public var grpcServiceName: String
    public var httpHosts: [String]
    public var httpPath: String
    public var kcpSettings: KCPSettings
    public var quicSettings: QUICSettings

    // TLS
    public var security: TLSSecurity
    public var tlsServerName: String
    public var tlsAllowInsecure: Bool
    public var tlsALPN: [String]

    // Mux & Socket options
    public var muxEnabled: Bool
    public var muxConcurrency: Int
    public var tcpFastOpen: Bool

    // Custom raw JSON outbound
    public var customOutboundJSON: String

    public static let supportedShadowsocksMethods = [
        "aes-256-gcm",
        "aes-128-gcm",
        "chacha20-poly1305",
        "chacha20-ietf-poly1305",
        "2022-blake3-aes-128-gcm",
        "2022-blake3-aes-256-gcm",
        "2022-blake3-chacha20-poly1305",
        "none"
    ]

    public init(
        id: UUID = UUID(),
        tag: String = "new server",
        protocolType: OutboundProtocol = .vmess,
        address: String = "server.example.com",
        port: Int = 443,
        sendThrough: String = "0.0.0.0",
        userId: String = "00000000-0000-0000-0000-000000000000",
        alterId: Int = 0,
        level: Int = 0,
        vmessSecurity: VMessSecurity = .auto,
        vlessEncryption: String = "none",
        flow: String = "",
        ssMethod: String = "aes-256-gcm",
        password: String = "",
        network: TransportNetwork = .tcp,
        tcpHeaderJSON: String = "{\"type\": \"none\"}",
        wsPath: String = "",
        wsHeadersJSON: String = "{}",
        grpcServiceName: String = "",
        httpHosts: [String] = [],
        httpPath: String = "",
        kcpSettings: KCPSettings = KCPSettings(),
        quicSettings: QUICSettings = QUICSettings(),
        security: TLSSecurity = .none,
        tlsServerName: String = "",
        tlsAllowInsecure: Bool = false,
        tlsALPN: [String] = ["h2", "http/1.1"],
        muxEnabled: Bool = false,
        muxConcurrency: Int = 8,
        tcpFastOpen: Bool = false,
        customOutboundJSON: String = ""
    ) {
        self.id = id
        self.tag = tag
        self.protocolType = protocolType
        self.address = address
        self.port = port
        self.sendThrough = sendThrough
        self.userId = userId
        self.alterId = alterId
        self.level = level
        self.vmessSecurity = vmessSecurity
        self.vlessEncryption = vlessEncryption
        self.flow = flow
        self.ssMethod = ssMethod
        self.password = password
        self.network = network
        self.tcpHeaderJSON = tcpHeaderJSON
        self.wsPath = wsPath
        self.wsHeadersJSON = wsHeadersJSON
        self.grpcServiceName = grpcServiceName
        self.httpHosts = httpHosts
        self.httpPath = httpPath
        self.kcpSettings = kcpSettings
        self.quicSettings = quicSettings
        self.security = security
        self.tlsServerName = tlsServerName
        self.tlsAllowInsecure = tlsAllowInsecure
        self.tlsALPN = tlsALPN
        self.muxEnabled = muxEnabled
        self.muxConcurrency = muxConcurrency
        self.tcpFastOpen = tcpFastOpen
        self.customOutboundJSON = customOutboundJSON
    }

    public var displayTitle: String {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return "\(address):\(port)"
    }

    public func duplicated() -> ServerProfile {
        var copy = self
        copy.id = UUID()
        copy.tag = "\(tag) Copy"
        return copy
    }
}

public struct RoutingRule: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var domains: [String]
    public var ips: [String]
    public var port: String
    public var network: String
    public var inboundTags: [String]
    public var protocols: [String]
    public var outboundTag: String
    public var balancerTag: String?

    public init(
        id: UUID = UUID(),
        domains: [String] = [],
        ips: [String] = [],
        port: String = "",
        network: String = "",
        inboundTags: [String] = [],
        protocols: [String] = [],
        outboundTag: String = "main",
        balancerTag: String? = nil
    ) {
        self.id = id
        self.domains = domains
        self.ips = ips
        self.port = port
        self.network = network
        self.inboundTags = inboundTags
        self.protocols = protocols
        self.outboundTag = outboundTag
        self.balancerTag = balancerTag
    }

    public var targetDisplay: String {
        if let balancerTag, !balancerTag.isEmpty {
            return balancerTag
        }
        return outboundTag
    }
}

public struct RoutingRuleSet: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var domainStrategy: DomainStrategy
    public var rules: [RoutingRule]

    public init(
        id: UUID = UUID(),
        name: String,
        domainStrategy: DomainStrategy = .asIs,
        rules: [RoutingRule]
    ) {
        self.id = id
        self.name = name
        self.domainStrategy = domainStrategy
        self.rules = rules
    }

    public static let presetGlobal = RoutingRuleSet(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111101")!,
        name: "all_to_main",
        domainStrategy: .asIs,
        rules: [
            RoutingRule(port: "0-65535", outboundTag: "main")
        ]
    )

    public static let presetBypassCNPrivateApple = RoutingRuleSet(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111102")!,
        name: "bypasscn_private_apple",
        domainStrategy: .ipIfNonMatch,
        rules: [
            RoutingRule(
                domains: [
                    "localhost",
                    "domain:me.com",
                    "domain:lookup-api.apple.com",
                    "domain:icloud-content.com",
                    "domain:icloud.com",
                    "domain:cdn-apple.com",
                    "domain:apple-cloudkit.com",
                    "domain:apple.com",
                    "domain:apple.co",
                    "domain:aaplimg.com",
                    "domain:guzzoni.apple.com",
                    "geosite:cn"
                ],
                outboundTag: "direct"
            ),
            RoutingRule(
                ips: ["geoip:private", "geoip:cn"],
                outboundTag: "direct"
            ),
            RoutingRule(port: "0-65535", outboundTag: "main")
        ]
    )

    public static let presetDirect = RoutingRuleSet(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111103")!,
        name: "all_to_direct",
        domainStrategy: .asIs,
        rules: [
            RoutingRule(port: "0-65535", outboundTag: "direct")
        ]
    )

    public static var defaultPresets: [RoutingRuleSet] {
        [presetGlobal, presetBypassCNPrivateApple, presetDirect]
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public static let currentVersion = 5
    public static let reservedTags: Set<String> = ["main", "direct", "decline", "balance"]

    public var settingsVersion: Int
    public var proxyEnabled: Bool
    public var proxyMode: ProxyMode
    public var localSocksPort: Int
    public var localHttpPort: Int
    public var pacServerPort: UInt16
    public var udpSupport: Bool
    public var shareOverLAN: Bool
    public var dnsServers: [String]
    public var logLevel: LogLevel

    public var profiles: [ServerProfile]
    public var selectedProfileID: UUID?
    public var useMultipleServers: Bool

    public var customConfigPaths: [String]
    public var useCustomConfig: Bool
    public var selectedCustomConfigIndex: Int

    public var subscriptions: [String]
    public var routingRuleSets: [RoutingRuleSet]
    public var selectedRoutingRuleSetID: UUID?

    public var selectedPACFileName: String
    public var restoreSystemProxyOnStop: Bool
    public var encryptionEnabled: Bool

    public init(
        settingsVersion: Int = AppSettings.currentVersion,
        proxyEnabled: Bool = false,
        proxyMode: ProxyMode = .manual,
        localSocksPort: Int = 1081,
        localHttpPort: Int = 8001,
        pacServerPort: UInt16 = 8070,
        udpSupport: Bool = false,
        shareOverLAN: Bool = false,
        dnsServers: [String] = ["localhost"],
        logLevel: LogLevel = .warning,
        profiles: [ServerProfile] = [ServerProfile(tag: "test server")],
        selectedProfileID: UUID? = nil,
        useMultipleServers: Bool = false,
        customConfigPaths: [String] = [],
        useCustomConfig: Bool = false,
        selectedCustomConfigIndex: Int = -1,
        subscriptions: [String] = [],
        routingRuleSets: [RoutingRuleSet] = RoutingRuleSet.defaultPresets,
        selectedRoutingRuleSetID: UUID? = RoutingRuleSet.presetBypassCNPrivateApple.id,
        selectedPACFileName: String = "pac.js",
        restoreSystemProxyOnStop: Bool = false,
        encryptionEnabled: Bool = false
    ) {
        self.settingsVersion = settingsVersion
        self.proxyEnabled = proxyEnabled
        self.proxyMode = proxyMode
        self.localSocksPort = localSocksPort
        self.localHttpPort = localHttpPort
        self.pacServerPort = pacServerPort
        self.udpSupport = udpSupport
        self.shareOverLAN = shareOverLAN
        self.dnsServers = dnsServers
        self.logLevel = logLevel
        self.profiles = profiles
        self.selectedProfileID = selectedProfileID ?? profiles.first?.id
        self.useMultipleServers = useMultipleServers
        self.customConfigPaths = customConfigPaths
        self.useCustomConfig = useCustomConfig
        self.selectedCustomConfigIndex = selectedCustomConfigIndex
        self.subscriptions = subscriptions
        self.routingRuleSets = routingRuleSets
        self.selectedRoutingRuleSetID = selectedRoutingRuleSetID ?? routingRuleSets.first?.id
        self.selectedPACFileName = selectedPACFileName
        self.restoreSystemProxyOnStop = restoreSystemProxyOnStop
        self.encryptionEnabled = encryptionEnabled
    }
}
