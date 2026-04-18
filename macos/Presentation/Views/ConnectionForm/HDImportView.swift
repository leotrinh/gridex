// HDImportView.swift
// Gridex
//
// Reusable HDI JSON import component for SAP HANA HDI container connections.

import SwiftUI

/// Preview component showing parsed HDI bindings in a compact format.
struct HDIBindingsPreview: View {
    let bindings: HDIBindings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Parsed bindings:")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)

            if let bindingList = bindings.bindings, !bindingList.isEmpty {
                ForEach(bindingList.prefix(3), id: \.id) { binding in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(bindingColor(for: binding))
                            .frame(width: 6, height: 6)

                        if let name = binding.name {
                            Text(name)
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                        }

                        if let host = binding.host {
                            Text("\(host):\(binding.port ?? 0)")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }

                        Spacer()

                        if binding.schema != nil {
                            Text("schema")
                                .font(.system(size: 8))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if bindingList.count > 3 {
                    Text("+ \(bindingList.count - 3) more")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 10)
                }
            } else {
                Text("No bindings found in JSON")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .background(Color.gray.opacity(0.08))
        .cornerRadius(4)
    }

    private func bindingColor(for binding: HDIServiceBinding) -> Color {
        if binding.user != nil && binding.password != nil {
            return .green
        } else if binding.certificate != nil {
            return .blue
        } else if binding.type != nil {
            return .orange
        }
        return .gray
    }
}

/// Standalone HDI JSON import view for use in settings or dedicated HDI import workflow.
struct HDImportView: View {
    @Binding var hdiContainerName: String
    @Binding var hdiBindingsJSON: String
    @Binding var parsedBindings: HDIBindings?
    @Binding var jsonError: String?

    @State private var isExpanded: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header with expand/collapse
            HStack {
                Text("HDI Configuration")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                Button(isExpanded ? "Collapse" : "Expand") {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                        isExpanded.toggle()
                    }
                }
                .font(.system(size: 11))
            }

            if isExpanded {
                // HDI Container Name
                TPRow(label: "Container", labelWidth: 100) {
                    TPTextField(placeholder: "my-hdi-container", text: $hdiContainerName)
                }

                // JSON Config Section
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button("Import File") { importJSONFile() }
                            .buttonStyle(.bordered)
                        Button("Validate") { validateJSON() }
                            .buttonStyle(.bordered)
                            .disabled(hdiBindingsJSON.isEmpty)
                        Button("Clear") {
                            hdiBindingsJSON = ""
                            parsedBindings = nil
                            jsonError = nil
                        }
                        .buttonStyle(.bordered)
                    }

                    Text("Paste VCAP_SERVICES JSON or HDI bindings JSON below:")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    TextEditor(text: $hdiBindingsJSON)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 120)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.gray.opacity(0.3), lineWidth: 1)
                        )

                    if let error = jsonError {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .font(.system(size: 10))
                            Text(error)
                                .font(.system(size: 10))
                                .foregroundStyle(.red)
                        }
                    }

                    if let bindings = parsedBindings {
                        HDIBindingsPreview(bindings: bindings)
                    }
                }
            }
        }
        .padding(16)
        .background(Color.gray.opacity(0.05))
        .cornerRadius(8)
    }

    private func importJSONFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Select HDI Bindings JSON file"
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try Data(contentsOf: url)
                hdiBindingsJSON = String(data: data, encoding: .utf8) ?? ""
                validateJSON()
            } catch {
                jsonError = "Failed to read file: \(error.localizedDescription)"
            }
        }
    }

    private func validateJSON() {
        jsonError = nil
        parsedBindings = nil

        guard !hdiBindingsJSON.isEmpty else { return }

        do {
            let data = Data(hdiBindingsJSON.utf8)
            parsedBindings = try JSONDecoder().decode(HDIBindings.self, from: data)
        } catch {
            jsonError = "Invalid JSON: \(error.localizedDescription)"
        }
    }
}
