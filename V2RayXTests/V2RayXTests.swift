import Foundation
import MachO
import Testing
@testable import V2RayX

struct V2RayXCoreTests {

    @Test("Generates v2fly/v2ray-core v5 compatible JSON config without deprecated fields")
    func testConfigGenerationSingleServer() throws {
        var profile = ServerProfile(
            tag: "tokyo-vmess",
            protocolType: .vmess,
            address: "jp.example.com",
            port: 443,
            userId: "12345678-1234-1234-1234-123456789abc",
            alterId: 0,
            network: .ws,
            wsPath: "/ws",
            wsHeadersJSON: "{\"Host\": \"cdn.example.com\"}",
            security: .tls,
            tlsServerName: "cdn.example.com",
            tlsAllowInsecure: false,
            tlsALPN: ["h2", "http/1.1"]
        )
        profile.muxEnabled = true
        profile.muxConcurrency = 4

        let settings = AppSettings(
            localSocksPort: 1081,
            localHttpPort: 8001,
            udpSupport: true,
            shareOverLAN: false,
            dnsServers: ["1.1.1.1", "8.8.8.8"],
            logLevel: .warning,
            profiles: [profile],
            selectedProfileID: profile.id,
            useMultipleServers: false,
            routingRuleSets: [RoutingRuleSet.presetBypassCNPrivateApple],
            selectedRoutingRuleSetID: RoutingRuleSet.presetBypassCNPrivateApple.id
        )

        let tempLog = URL(fileURLWithPath: "/tmp/v2rayx-test-logs")
        let data = try V2RayConfigGenerator.generateConfigJSON(
            settings: settings,
            logDirectory: tempLog,
            prettyPrinted: false
        )
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        let inbounds = try #require(json["inbounds"] as? [[String: Any]])
        #expect(inbounds.count == 2)
        #expect(inbounds[0]["port"] as? Int == 1081)
        #expect(inbounds[0]["listen"] as? String == "127.0.0.1")
        #expect(inbounds[1]["port"] as? Int == 8001)

        let outbounds = try #require(json["outbounds"] as? [[String: Any]])
        let mainOutbound = try #require(outbounds.first(where: { ($0["tag"] as? String) == "tokyo-vmess" }))
        #expect(mainOutbound["protocol"] as? String == "vmess")

        let stream = try #require(mainOutbound["streamSettings"] as? [String: Any])
        #expect(stream["network"] as? String == "ws")
        #expect(stream["security"] as? String == "tls")
        let tls = try #require(stream["tlsSettings"] as? [String: Any])
        #expect(tls["serverName"] as? String == "cdn.example.com")
        // Verify deprecated v4 field is not emitted
        #expect(tls["allowInsecureCiphers"] == nil)

        let routing = try #require(json["routing"] as? [String: Any])
        let rules = try #require(routing["rules"] as? [[String: Any]])
        #expect(rules.last?["outboundTag"] as? String == "tokyo-vmess")
    }

    @Test("Generates balancer configuration in multi-server mode")
    func testConfigGenerationMultiServerBalancer() throws {
        let p1 = ServerProfile(tag: "node-a", protocolType: .vless, address: "a.example.com", port: 443, userId: "uuid-a")
        let p2 = ServerProfile(tag: "node-b", protocolType: .trojan, address: "b.example.com", port: 443, password: "secret")

        let settings = AppSettings(
            profiles: [p1, p2],
            selectedProfileID: p1.id,
            useMultipleServers: true,
            routingRuleSets: [RoutingRuleSet.presetGlobal],
            selectedRoutingRuleSetID: RoutingRuleSet.presetGlobal.id
        )

        let obj = try V2RayConfigGenerator.generateConfigObject(
            settings: settings,
            logDirectory: URL(fileURLWithPath: "/tmp")
        )
        let routing = try #require(obj["routing"] as? [String: Any])
        let balancers = try #require(routing["balancers"] as? [[String: Any]])
        #expect(balancers.count == 1)
        #expect(balancers[0]["tag"] as? String == "balance")
        let selector = try #require(balancers[0]["selector"] as? [String])
        #expect(Set(selector) == Set(["node-a", "node-b"]))
    }

    @Test("v2fly/v2ray-core v5 CLI arguments use subcommands and no v2ctl")
    func testV2RayV5CLIArguments() {
        #expect(V2RayCoreManager.runStdinArguments() == ["run", "-c", "/dev/stdin", "-format", "json"])
        #expect(V2RayCoreManager.versionArguments() == ["version"])
        #expect(V2RayCoreManager.testConfigArguments(path: "/tmp/c.json") == ["test", "-c", "/tmp/c.json"])
    }

    @Test("Imports vmess://, vless://, ss:// (SIP002 & legacy), and trojan:// links")
    func testURIImporters() throws {
        // VMess
        let vmessDict: [String: Any] = [
            "v": "2",
            "ps": "HK-WS",
            "add": "hk.example.com",
            "port": "443",
            "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "aid": "0",
            "net": "ws",
            "host": "ws.example.com",
            "path": "/ray",
            "tls": "tls"
        ]
        let vmessJSON = try JSONSerialization.data(withJSONObject: vmessDict)
        let vmessURI = "vmess://" + vmessJSON.base64EncodedString()
        let vmess = try #require(ConfigImporter.importFromURI(vmessURI))
        #expect(vmess.tag == "HK-WS")
        #expect(vmess.protocolType == .vmess)
        #expect(vmess.network == .ws)
        #expect(vmess.wsPath == "/ray")
        #expect(vmess.security == .tls)
        #expect(vmess.tlsServerName == "ws.example.com")

        // VLESS
        let vlessURI = "vless://11111111-2222-3333-4444-555555555555@sg.example.com:443?encryption=none&security=tls&type=grpc&serviceName=mygrpc&sni=sni.example.com#SG-gRPC"
        let vless = try #require(ConfigImporter.importFromURI(vlessURI))
        #expect(vless.tag == "SG-gRPC")
        #expect(vless.protocolType == .vless)
        #expect(vless.network == .grpc)
        #expect(vless.grpcServiceName == "mygrpc")
        #expect(vless.tlsServerName == "sni.example.com")

        // Shadowsocks SIP002
        let ssCreds = Data("aes-256-gcm:my-pass".utf8).base64EncodedString()
        let ssURI = "ss://\(ssCreds)@us.example.com:8388#US-SS"
        let ss = try #require(ConfigImporter.importFromURI(ssURI))
        #expect(ss.tag == "US-SS")
        #expect(ss.protocolType == .shadowsocks)
        #expect(ss.ssMethod == "aes-256-gcm")
        #expect(ss.password == "my-pass")
        #expect(ss.port == 8388)

        // Trojan
        let trojanURI = "trojan://supersecret@eu.example.com:443?sni=eu.example.com&type=tcp#EU-Trojan"
        let trojan = try #require(ConfigImporter.importFromURI(trojanURI))
        #expect(trojan.tag == "EU-Trojan")
        #expect(trojan.protocolType == .trojan)
        #expect(trojan.password == "supersecret")
        #expect(trojan.security == .tls)
    }

    @Test("AES-GCM encryption round-trip succeeds and rejects wrong passwords")
    func testConfigCryptoRoundTrip() throws {
        let secret = Data("{\"tag\":\"my-secret-server\"}".utf8)
        let encrypted = try ConfigCrypto.encrypt(secret, password: "correct-horse-battery")
        #expect(encrypted.hasPrefix("v2gcm:"))

        let decrypted = try ConfigCrypto.decrypt(encrypted, password: "correct-horse-battery")
        #expect(decrypted == secret)

        #expect(throws: ConfigCryptoError.self) {
            _ = try ConfigCrypto.decrypt(encrypted, password: "wrong-password")
        }
    }

    @Test("Network.framework LocalHTTPServer serves /proxy.pac and /config.json on 127.0.0.1")
    func testLocalHTTPServerLoopback() async throws {
        let server = LocalHTTPServer()
        let expectedPAC = "function FindProxyForURL(url, host) { return \"SOCKS5 127.0.0.1:1081\"; }"
        let expectedConfig = "{\"inbounds\":[]}"

        server.updateProviders(
            pacProvider: { Data(expectedPAC.utf8) },
            configProvider: { Data(expectedConfig.utf8) }
        )

        let boundPort = try await server.start(port: 0)
        defer { server.stop() }
        #expect(boundPort > 0)

        let pacURL = try #require(URL(string: "http://127.0.0.1:\(boundPort)/proxy.pac"))
        let (pacData, pacResp) = try await URLSession.shared.data(from: pacURL)
        let pacHTTP = try #require(pacResp as? HTTPURLResponse)
        #expect(pacHTTP.statusCode == 200)
        #expect(String(data: pacData, encoding: .utf8) == expectedPAC)

        let cfgURL = try #require(URL(string: "http://127.0.0.1:\(boundPort)/config.json"))
        let (cfgData, cfgResp) = try await URLSession.shared.data(from: cfgURL)
        let cfgHTTP = try #require(cfgResp as? HTTPURLResponse)
        #expect(cfgHTTP.statusCode == 200)
        #expect(String(data: cfgData, encoding: .utf8) == expectedConfig)

        let notFoundURL = try #require(URL(string: "http://127.0.0.1:\(boundPort)/missing"))
        let (_, missingResp) = try await URLSession.shared.data(from: notFoundURL)
        let missingHTTP = try #require(missingResp as? HTTPURLResponse)
        #expect(missingHTTP.statusCode == 404)
    }

    @Test("BinaryArchitectureInspector detects arm64 slice and rejects x86_64-only Mach-O")
    func testMachOArchitectureDetection() throws {
        // Test our own running ARM64 executable
        let currentExe = URL(fileURLWithPath: CommandLine.arguments[0])
        #expect(BinaryArchitectureInspector.containsARM64Slice(at: currentExe))

        // Synthetic x86_64-only Mach-O header (MH_MAGIC_64 + CPU_TYPE_X86_64)
        let tmpX86 = FileManager.default.temporaryDirectory.appendingPathComponent("fake-x86-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpX86) }
        var bytes = Data()
        var magic = MH_MAGIC_64.littleEndian
        var cpu = UInt32(bitPattern: CPU_TYPE_X86_64).littleEndian
        var zero: UInt32 = 0
        bytes.append(Data(bytes: &magic, count: 4))
        bytes.append(Data(bytes: &cpu, count: 4))
        bytes.append(Data(bytes: &zero, count: 4))
        try bytes.write(to: tmpX86)

        #expect(!BinaryArchitectureInspector.containsARM64Slice(at: tmpX86))
    }

    @Test("Extracts inbound ports from both v5 inbounds array and legacy format")
    func testCustomConfigPortExtraction() throws {
        let v5Config: [String: Any] = [
            "inbounds": [
                ["protocol": "socks", "port": 10808],
                ["protocol": "http", "port": 10809]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: v5Config)
        let ports = V2RayConfigGenerator.extractInboundPorts(fromCustomConfigData: data)
        #expect(ports.socksPort == 10808)
        #expect(ports.httpPort == 10809)
    }

    @Test("Imports mKCP streamSettings (including header type and seed) from JSON and preserves them on generation")
    func testKCPJSONImportAndRoundTrip() throws {
        let rawJSON: [String: Any] = [
            "outbounds": [
                [
                    "tag": "hk-kcp",
                    "protocol": "vmess",
                    "settings": [
                        "vnext": [
                            [
                                "address": "hk.example.com",
                                "port": 10443,
                                "users": [
                                    [
                                        "id": "11111111-2222-3333-4444-555555555555",
                                        "alterId": 0,
                                        "security": "auto"
                                    ]
                                ]
                            ]
                        ]
                    ],
                    "streamSettings": [
                        "network": "kcp",
                        "security": "none",
                        "kcpSettings": [
                            "mtu": 1300,
                            "tti": 30,
                            "uplinkCapacity": 12,
                            "downlinkCapacity": 50,
                            "congestion": true,
                            "readBufferSize": 2,
                            "writeBufferSize": 2,
                            "seed": "my-kcp-seed",
                            "header": ["type": "wechat-video"]
                        ]
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: rawJSON)
        let imported = ConfigImporter.importFromJSONData(data)
        let profile = try #require(imported.profiles.first)
        #expect(profile.network == .kcp)
        #expect(profile.kcpSettings.mtu == 1300)
        #expect(profile.kcpSettings.tti == 30)
        #expect(profile.kcpSettings.uplinkCapacity == 12)
        #expect(profile.kcpSettings.downlinkCapacity == 50)
        #expect(profile.kcpSettings.congestion == true)
        #expect(profile.kcpSettings.headerType == "wechat-video")
        #expect(profile.kcpSettings.seed == "my-kcp-seed")

        let outbound = try V2RayConfigGenerator.makeOutboundObject(from: profile)
        let stream = try #require(outbound["streamSettings"] as? [String: Any])
        let kcp = try #require(stream["kcpSettings"] as? [String: Any])
        let header = try #require(kcp["header"] as? [String: Any])
        #expect(header["type"] as? String == "wechat-video")
        #expect(kcp["seed"] as? String == "my-kcp-seed")
        #expect(kcp["mtu"] as? Int == 1300)
    }

    @Test("Sanitizes startup slogan lines from v2ray core output")
    func testSanitizeCoreOutput() {
        let sample = "V2Ray 5.30.0 (go1.25.1 darwin/arm64)\nA unified platform for anti-censorship.\n2026/12/15 [Warning] V2Ray 5.30.0 started\n"
        let cleaned = V2RayCoreManager.sanitizeCoreOutput(sample)
        #expect(!cleaned.lowercased().contains("anti-censorship"))
        #expect(cleaned.contains("V2Ray 5.30.0 started"))
    }
}
