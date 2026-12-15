import SwiftUI

struct ServerEditorView: View {
    @Binding var profile: ServerProfile

    var body: some View {
        Form {
            Section("General") {
                TextField("Tag", text: $profile.tag)
                Picker("Protocol", selection: $profile.protocolType) {
                    ForEach(OutboundProtocol.allCases) { proto in
                        Text(proto.displayName).tag(proto)
                    }
                }
            }

            if profile.protocolType == .custom {
                Section("Custom Outbound JSON") {
                    TextEditor(text: $profile.customOutboundJSON)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 240)
                }
            } else {
                Section("Endpoint & Credentials") {
                    TextField("Address", text: $profile.address)
                    TextField("Port", value: $profile.port, format: .number.grouping(.never))

                    switch profile.protocolType {
                    case .vmess:
                        TextField("User ID (UUID)", text: $profile.userId)
                        TextField("AlterID (0 recommended for v5)", value: $profile.alterId, format: .number.grouping(.never))
                        Picker("Security", selection: $profile.vmessSecurity) {
                            ForEach(VMessSecurity.allCases) { sec in
                                Text(sec.rawValue).tag(sec)
                            }
                        }
                        TextField("Level", value: $profile.level, format: .number.grouping(.never))
                    case .vless:
                        TextField("User ID (UUID)", text: $profile.userId)
                        TextField("Encryption", text: $profile.vlessEncryption)
                        TextField("Flow (optional)", text: $profile.flow)
                        TextField("Level", value: $profile.level, format: .number.grouping(.never))
                    case .shadowsocks:
                        Picker("Method", selection: $profile.ssMethod) {
                            ForEach(ServerProfile.supportedShadowsocksMethods, id: \.self) { method in
                                Text(method).tag(method)
                            }
                        }
                        SecureField("Password", text: $profile.password)
                    case .trojan:
                        SecureField("Password", text: $profile.password)
                        TextField("Level", value: $profile.level, format: .number.grouping(.never))
                    case .custom:
                        EmptyView()
                    }
                }

                Section("Transport") {
                    Picker("Network", selection: $profile.network) {
                        ForEach(TransportNetwork.allCases) { net in
                            Text(net.displayName).tag(net)
                        }
                    }

                    switch profile.network {
                    case .tcp:
                        TextField("TCP Header JSON", text: $profile.tcpHeaderJSON)
                            .font(.system(.body, design: .monospaced))
                    case .ws:
                        TextField("WebSocket Path", text: $profile.wsPath)
                        TextField("WebSocket Headers JSON", text: $profile.wsHeadersJSON)
                            .font(.system(.body, design: .monospaced))
                    case .grpc:
                        TextField("gRPC Service Name", text: $profile.grpcServiceName)
                    case .http:
                        TextField("HTTP/2 Path", text: $profile.httpPath)
                        TextField("HTTP/2 Hosts (comma-separated)", text: httpHostsBinding)
                    case .kcp:
                        TextField("MTU", value: $profile.kcpSettings.mtu, format: .number.grouping(.never))
                        TextField("TTI", value: $profile.kcpSettings.tti, format: .number.grouping(.never))
                        TextField("Uplink Capacity (MB/s)", value: $profile.kcpSettings.uplinkCapacity, format: .number.grouping(.never))
                        TextField("Downlink Capacity (MB/s)", value: $profile.kcpSettings.downlinkCapacity, format: .number.grouping(.never))
                        Toggle("Congestion Control", isOn: $profile.kcpSettings.congestion)
                        Picker("Header Type", selection: $profile.kcpSettings.headerType) {
                            ForEach(KCPSettings.headerTypes, id: \.self) { t in
                                Text(t).tag(t)
                            }
                        }
                        TextField("Seed (optional)", text: $profile.kcpSettings.seed)
                    case .quic:
                        Picker("QUIC Security", selection: $profile.quicSettings.security) {
                            ForEach(QUICSettings.securityTypes, id: \.self) { s in
                                Text(s).tag(s)
                            }
                        }
                        TextField("QUIC Key", text: $profile.quicSettings.key)
                        Picker("Header Type", selection: $profile.quicSettings.headerType) {
                            ForEach(KCPSettings.headerTypes, id: \.self) { t in
                                Text(t).tag(t)
                            }
                        }
                    }
                }

                Section("TLS") {
                    Picker("Security", selection: $profile.security) {
                        ForEach(TLSSecurity.allCases) { sec in
                            Text(sec.displayName).tag(sec)
                        }
                    }
                    if profile.security == .tls {
                        TextField("Server Name (SNI)", text: $profile.tlsServerName)
                        TextField("ALPN (comma-separated)", text: alpnBinding)
                        Toggle("Allow Insecure Certificates", isOn: $profile.tlsAllowInsecure)
                    }
                }

                Section("Mux & Socket") {
                    Toggle("Enable Mux", isOn: $profile.muxEnabled)
                    if profile.muxEnabled {
                        TextField("Mux Concurrency", value: $profile.muxConcurrency, format: .number.grouping(.never))
                    }
                    Toggle("TCP Fast Open", isOn: $profile.tcpFastOpen)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var httpHostsBinding: Binding<String> {
        Binding(
            get: { profile.httpHosts.joined(separator: ",") },
            set: { val in
                profile.httpHosts = val
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        )
    }

    private var alpnBinding: Binding<String> {
        Binding(
            get: { profile.tlsALPN.joined(separator: ",") },
            set: { val in
                profile.tlsALPN = val
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        )
    }
}
