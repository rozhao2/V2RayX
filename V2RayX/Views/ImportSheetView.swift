import SwiftUI
import UniformTypeIdentifiers

struct ImportSheetView: View {
    let onImport: (ImportResult) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var rawInput: String = ""
    @State private var statusText: String = ""
    @State private var isImporting = false
    @State private var showingFileImporter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Servers & Rules")
                .font(.headline)

            Text("Paste vmess://, vless://, ss://, trojan:// URIs (one per line), an HTTP(S) subscription URL, or import V2Ray JSON files.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $rawInput)
                .font(.system(.body, design: .monospaced))
                .frame(height: 150)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))

            if !statusText.isEmpty {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Choose JSON Files...") {
                    showingFileImporter = true
                }

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                Button(isImporting ? "Importing..." : "Import Text / URL") {
                    importFromText()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isImporting || rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                let accessed = urls.map { url -> (URL, Bool) in
                    (url, url.startAccessingSecurityScopedResource())
                }
                defer {
                    for (url, ok) in accessed where ok {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                let imported = ConfigImporter.importFromJSONFiles(urls)
                if imported.profiles.isEmpty && imported.ruleSets.isEmpty {
                    statusText = "No valid outbounds or routing rules found in selected JSON file(s)."
                } else {
                    onImport(imported)
                    dismiss()
                }
            case .failure(let error):
                statusText = "File selection error: \(error.localizedDescription)"
            }
        }
    }

    private func importFromText() {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            isImporting = true
            statusText = "Fetching subscription..."
            Task {
                defer { isImporting = false }
                do {
                    let profiles = try await ConfigImporter.fetchHTTPSubscription(trimmed)
                    if profiles.isEmpty {
                        statusText = "No supported server URIs found in subscription."
                    } else {
                        onImport(ImportResult(profiles: profiles))
                        dismiss()
                    }
                } catch {
                    statusText = "Subscription fetch failed: \(error.localizedDescription)"
                }
            }
            return
        }

        if let data = trimmed.data(using: .utf8), trimmed.hasPrefix("{") {
            let imported = ConfigImporter.importFromJSONData(data)
            if !imported.profiles.isEmpty || !imported.ruleSets.isEmpty {
                onImport(imported)
                dismiss()
                return
            }
        }

        let profiles = ConfigImporter.parseSubscriptionBody(trimmed)
        if profiles.isEmpty {
            statusText = "No valid vmess://, vless://, ss://, or trojan:// links found."
        } else {
            onImport(ImportResult(profiles: profiles))
            dismiss()
        }
    }
}
