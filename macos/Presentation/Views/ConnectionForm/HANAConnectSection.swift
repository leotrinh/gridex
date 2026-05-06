// HANAConnectSection.swift
// Gridex
//
// 2-column HANA JSON import section matching SAP HANA DB Explorer UX.
// Left: JSON textarea + file controls. Right: auto-filled connection fields.

import SwiftUI
import AppKit

/// Toggle between JSON File import and manual entry modes.
enum HANAInputMode: String, CaseIterable {
    case jsonFile = "JSON File"
    case manual = "Manual"
}

/// Connection fields auto-filled from parsed JSON.
struct HANAParsedConnection: Equatable {
    var host: String = ""
    var port: String = ""
    var user: String = ""
    var database: String = ""
    var password: String = ""
    var encryptConnection: Bool = false

    var isEmpty: Bool {
        host.isEmpty && port.isEmpty && user.isEmpty && database.isEmpty
    }
}

/// 2-column HANA connection section with JSON import and auto-fill.
struct HANAConnectSection: View {
    @Binding var jsonContent: String
    @Binding var filePath: String
    @Binding var parsedConnection: HANAParsedConnection?
    @Binding var jsonError: String?
    @Binding var isEditing: Bool

    @State private var inputMode: HANAInputMode = .jsonFile
    @State private var isLoading: Bool = false
    @State private var autoEditEnabled: Bool = true

    private let vcapParser = VCAPParser()
    private let labelWidth: CGFloat = 110

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Section header
            HStack {
                Text("Connection Details")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(inputMode.rawValue)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 12)

            // 2-column layout
            HStack(alignment: .top, spacing: 16) {
                // LEFT: JSON input panel
                jsonInputPanel
                    .frame(minWidth: 280, maxWidth: .infinity)

                Divider()
                    .frame(height: 180)
                    .padding(.vertical, 4)

                // RIGHT: Auto-filled fields
                connectionFieldsPanel
                    .frame(minWidth: 200, maxWidth: 260)
            }
        }
        .padding(16)
        .background(Color.gray.opacity(0.05))
        .cornerRadius(8)
    }

    // MARK: - Left Panel: JSON Input

    @ViewBuilder
    private var jsonInputPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Mode toggle
            HStack(spacing: 4) {
                ForEach(HANAInputMode.allCases, id: \.self) { mode in
                    Button {
                        inputMode = mode
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 11, weight: inputMode == mode ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(inputMode == mode ? Color.accentColor.opacity(0.15) : Color.clear)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            if inputMode == .jsonFile {
                // File path + browse
                HStack(spacing: 6) {
                    TPTextField(placeholder: "No file selected", text: $filePath)
                        .frame(maxWidth: .infinity)

                    Button("Browse...") {
                        browseForFile()
                    }
                    .font(.system(size: 12))
                }

                // Content label
                Text("Content:")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                // JSON textarea
                TextEditor(text: $jsonContent)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(height: 100)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.gray.opacity(0.3), lineWidth: 1)
                    )
                    .disabled(inputMode != .jsonFile)

                // Action buttons
                HStack(spacing: 8) {
                    Button("Load from file") {
                        loadFromFile()
                    }
                    .disabled(filePath.isEmpty || isLoading)

                    Button("Load content") {
                        loadContent()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(jsonContent.isEmpty || isLoading)

                    if isLoading {
                        ProgressView()
                            .scaleEffect(0.6)
                    }
                }

                // Encrypt connection checkbox
                Toggle("Encrypt connection", isOn: Binding(
                    get: { parsedConnection?.encryptConnection ?? false },
                    set: { parsedConnection?.encryptConnection = $0 }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
            } else {
                // Manual mode — show fields directly
                TPRow(label: "Host", labelWidth: labelWidth) {
                    TPTextField(placeholder: "hostname", text: Binding(
                        get: { parsedConnection?.host ?? "" },
                        set: { parsedConnection?.host = $0 }
                    ))
                }

                TPRow(label: "Port", labelWidth: labelWidth) {
                    TPTextField(placeholder: "30013", text: Binding(
                        get: { parsedConnection?.port ?? "" },
                        set: { parsedConnection?.port = $0 }
                    ))
                    .frame(width: 80)
                }

                TPRow(label: "User", labelWidth: labelWidth) {
                    TPTextField(placeholder: "user", text: Binding(
                        get: { parsedConnection?.user ?? "" },
                        set: { parsedConnection?.user = $0 }
                    ))
                }

                TPRow(label: "Password", labelWidth: labelWidth) {
                    TPTextField(placeholder: "password", text: Binding(
                        get: { parsedConnection?.password ?? "" },
                        set: { parsedConnection?.password = $0 }
                    ), isSecure: true)
                }

                TPRow(label: "Database", labelWidth: labelWidth) {
                    TPTextField(placeholder: "database", text: Binding(
                        get: { parsedConnection?.database ?? "" },
                        set: { parsedConnection?.database = $0 }
                    ))
                }
            }

            // Error display
            if let error = jsonError {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.system(size: 10))
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                }
            }
        }
    }

    // MARK: - Right Panel: Connection Fields

    @ViewBuilder
    private var connectionFieldsPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Parsed Connection")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            if let parsed = parsedConnection, !parsed.isEmpty {
                // Read-only parsed values with Change button
                VStack(alignment: .leading, spacing: 6) {
                    connectionField(label: "Host", value: parsed.host)
                    connectionField(label: "Port", value: parsed.port)
                    connectionField(label: "User", value: parsed.user)
                    connectionField(label: "Current Database", value: parsed.database.isEmpty ? "—" : parsed.database)

                    HStack {
                        Spacer()
                        Button("Change") {
                            autoEditEnabled = true
                        }
                        .font(.system(size: 11))
                    }
                }
            } else {
                Text("Paste or load JSON to see parsed values")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 8)
            }

            Spacer()

            // Connect button (prominent blue)
            Button {
                // Connect action handled by parent
            } label: {
                HStack {
                    Image(systemName: "link")
                    Text("Connect")
                }
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
        }
    }

    @ViewBuilder
    private func connectionField(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .trailing)
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
        }
    }

    // MARK: - Actions

    private func browseForFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Select HANA JSON Configuration"
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url {
            filePath = url.path
            loadFromFile()
        }
    }

    private func loadFromFile() {
        guard !filePath.isEmpty else { return }
        isLoading = true
        jsonError = nil
        defer { isLoading = false }

        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
            jsonContent = String(data: data, encoding: .utf8) ?? ""
            loadContent()
        } catch {
            jsonError = "Failed to read file: \(error.localizedDescription)"
        }
    }

    private func loadContent() {
        jsonError = nil
        guard !jsonContent.isEmpty else { return }

        isLoading = true
        defer { isLoading = false }

        do {
            // Try VCAP format first, then custom JSON
            let config: ConnectionConfig
            if let vcapConfig = try? vcapParser.parseVCAP(jsonContent) {
                config = vcapConfig
            } else if let customConfig = try? vcapParser.parseCustomJSON(jsonContent) {
                config = customConfig
            } else {
                // Try parsing as HDI bindings JSON for extracted fields
                if let data = jsonContent.data(using: .utf8),
                   let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let host = dict["host"] as? String ?? ""
                    let port = dict["port"] as? Int ?? 30013
                    let user = dict["user"] as? String ?? dict["username"] as? String ?? ""
                    let database = dict["database"] as? String ?? ""

                    parsedConnection = HANAParsedConnection(
                        host: host,
                        port: String(port),
                        user: user,
                        database: database,
                        password: dict["password"] as? String ?? "",
                        encryptConnection: dict["encrypt"] as? Bool ?? false
                    )
                    return
                }
                throw VCAPParserError.invalidJSON("Cannot parse JSON")
            }

            parsedConnection = HANAParsedConnection(
                host: config.host ?? "",
                port: String(config.port ?? 30013),
                user: config.username ?? "",
                database: config.database ?? "",
                password: "",
                encryptConnection: false
            )
        } catch {
            jsonError = error.localizedDescription
        }
    }
}
