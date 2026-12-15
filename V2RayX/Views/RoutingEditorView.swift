import SwiftUI

struct RoutingEditorView: View {
    @Binding var ruleSets: [RoutingRuleSet]
    @State private var selectedSetID: UUID?
    @State private var selectedRuleID: UUID?

    var body: some View {
        HSplitView {
            // Left: Rule Sets
            VStack(spacing: 0) {
                List(selection: $selectedSetID) {
                    ForEach(ruleSets) { ruleSet in
                        Text(ruleSet.name)
                            .tag(ruleSet.id)
                    }
                }
                .listStyle(.inset)

                Divider()

                HStack(spacing: 6) {
                    Button {
                        let newSet = RoutingRuleSet(
                            name: "new_rule_set",
                            domainStrategy: .ipIfNonMatch,
                            rules: [RoutingRule(port: "0-65535", outboundTag: "main")]
                        )
                        ruleSets.append(newSet)
                        selectedSetID = newSet.id
                        selectedRuleID = newSet.rules.first?.id
                    } label: {
                        Image(systemName: "plus")
                    }

                    Button {
                        if let id = selectedSetID,
                           let idx = ruleSets.firstIndex(where: { $0.id == id }),
                           ruleSets.count > 1 {
                            ruleSets.remove(at: idx)
                            selectedSetID = ruleSets.first?.id
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(ruleSets.count <= 1)

                    Spacer()

                    Button("Reset Presets") {
                        ruleSets = RoutingRuleSet.defaultPresets
                        selectedSetID = ruleSets.first?.id
                        selectedRuleID = ruleSets.first?.rules.first?.id
                    }
                }
                .padding(8)
            }
            .frame(minWidth: 180, idealWidth: 200, maxWidth: 240)

            // Right: Selected Rule Set & Rules
            if let setIdx = ruleSets.firstIndex(where: { $0.id == selectedSetID }) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        TextField("Rule Set Name", text: $ruleSets[setIdx].name)
                            .textFieldStyle(.roundedBorder)
                        Picker("Domain Strategy", selection: $ruleSets[setIdx].domainStrategy) {
                            ForEach(DomainStrategy.allCases) { s in
                                Text(s.rawValue).tag(s)
                            }
                        }
                        .frame(width: 220)
                    }

                    HSplitView {
                        VStack(spacing: 0) {
                            List(selection: $selectedRuleID) {
                                ForEach(Array(ruleSets[setIdx].rules.enumerated()), id: \.element.id) { idx, rule in
                                    let isLast = idx + 1 == ruleSets[setIdx].rules.count
                                    Text(isLast ? "final → \(rule.targetDisplay)" : "#\(idx + 1) → \(rule.targetDisplay)")
                                        .tag(rule.id)
                                }
                            }
                            .listStyle(.inset)

                            Divider()

                            HStack {
                                Button {
                                    let insertIdx = max(0, ruleSets[setIdx].rules.count - 1)
                                    let newRule = RoutingRule(outboundTag: "direct")
                                    ruleSets[setIdx].rules.insert(newRule, at: insertIdx)
                                    selectedRuleID = newRule.id
                                } label: {
                                    Image(systemName: "plus")
                                }

                                Button {
                                    if let rId = selectedRuleID,
                                       let rIdx = ruleSets[setIdx].rules.firstIndex(where: { $0.id == rId }),
                                       rIdx + 1 < ruleSets[setIdx].rules.count {
                                        ruleSets[setIdx].rules.remove(at: rIdx)
                                        selectedRuleID = ruleSets[setIdx].rules.first?.id
                                    }
                                } label: {
                                    Image(systemName: "minus")
                                }
                                Spacer()
                            }
                            .padding(6)
                        }
                        .frame(minWidth: 160, idealWidth: 180, maxWidth: 220)

                        if let rIdx = ruleSets[setIdx].rules.firstIndex(where: { $0.id == selectedRuleID }) {
                            RuleDetailView(rule: $ruleSets[setIdx].rules[rIdx])
                        } else {
                            ContentUnavailableView("Select a Rule", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                }
                .padding(8)
            } else {
                ContentUnavailableView("Select a Rule Set", systemImage: "arrow.triangle.branch")
            }
        }
        .onAppear {
            if selectedSetID == nil {
                selectedSetID = ruleSets.first?.id
                selectedRuleID = ruleSets.first?.rules.first?.id
            }
        }
    }
}

private struct RuleDetailView: View {
    @Binding var rule: RoutingRule

    var body: some View {
        Form {
            Section("Action") {
                TextField("Outbound Tag (main / direct / decline / server tag)", text: $rule.outboundTag)
                TextField("Balancer Tag (optional, overrides outbound)", text: balancerBinding)
            }

            Section("Match Conditions") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Domains (one per line, e.g. geosite:cn, domain:apple.com)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: domainsBinding)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 80)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("IPs / CIDRs (one per line, e.g. geoip:private, geoip:cn)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: ipsBinding)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 70)
                }

                TextField("Port (e.g. 0-65535, 443)", text: $rule.port)
                TextField("Network (tcp / udp / tcp,udp)", text: $rule.network)
                TextField("Inbound Tags (comma-separated)", text: inboundBinding)
                TextField("Sniffing Protocols (comma-separated: http,tls)", text: protocolsBinding)
            }
        }
        .formStyle(.grouped)
    }

    private var balancerBinding: Binding<String> {
        Binding(
            get: { rule.balancerTag ?? "" },
            set: { val in
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                rule.balancerTag = trimmed.isEmpty ? nil : trimmed
            }
        )
    }

    private var domainsBinding: Binding<String> {
        Binding(
            get: { rule.domains.joined(separator: "\n") },
            set: { val in
                rule.domains = val
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        )
    }

    private var ipsBinding: Binding<String> {
        Binding(
            get: { rule.ips.joined(separator: "\n") },
            set: { val in
                rule.ips = val
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        )
    }

    private var inboundBinding: Binding<String> {
        Binding(
            get: { rule.inboundTags.joined(separator: ",") },
            set: { val in
                rule.inboundTags = val
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        )
    }

    private var protocolsBinding: Binding<String> {
        Binding(
            get: { rule.protocols.joined(separator: ",") },
            set: { val in
                rule.protocols = val
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        )
    }
}
