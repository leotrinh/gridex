// HDIParser.swift
// Gridex
//
// Parses VCAP_SERVICES (Cloud Foundry) and custom Gridex JSON formats
// for HDI (HANA Deployment Infrastructure) container connections.

import Foundation

/// Errors specific to HDI parsing operations.
enum HDIParserError: Error, LocalizedError {
    case invalidJSON(String)
    case missingHost
    case missingPort
    case missingUser
    case missingContainer
    case missingBindings
    case invalidBindingsFormat

    var errorDescription: String? {
        switch self {
        case .invalidJSON(let msg): return "Invalid JSON: \(msg)"
        case .missingHost: return "Missing 'host' in credentials"
        case .missingPort: return "Missing 'port' in credentials"
        case .missingUser: return "Missing 'user' in credentials"
        case .missingContainer: return "Missing container name"
        case .missingBindings: return "Missing HDI container bindings"
        case .invalidBindingsFormat: return "Invalid HDI bindings format"
        }
    }
}

/// Supported HDI artifact types in HANA Deployment Infrastructure.
enum HDIArtifactType: String, CaseIterable, Sendable {
    case table = ".hdbtables"
    case view = ".hdbviews"
    case procedure = ".hdbprocedures"
    case tableFunctionImport = ".hdbti"
    case analyticPrivilege = ".hdbanalyticpri"
    case synonym = ".hdbsynonym"
    case sequence = ".hdbsequence"
    case index = ".hdbindex"
    case constraint = ".hdbconstraint"
    case trigger = ".hdbtrigger"
    case replication = ".hdbreplication"
    case graphWorkspace = ".hdbgraphworkspace"
    case fullTextIndex = ".hdbfulltextindex"
    case calculatedView = ".hdbcalculationview"
    case analyticView = ".hdbanalyticview"
    case dataFoundation = ".hdbdatafoundation"

    /// Display name for UI display.
    var displayName: String {
        switch self {
        case .table: return "Table"
        case .view: return "View"
        case .procedure: return "Procedure"
        case .tableFunctionImport: return "Table Function Import"
        case .analyticPrivilege: return "Analytic Privilege"
        case .synonym: return "Synonym"
        case .sequence: return "Sequence"
        case .index: return "Index"
        case .constraint: return "Constraint"
        case .trigger: return "Trigger"
        case .replication: return "Replication"
        case .graphWorkspace: return "Graph Workspace"
        case .fullTextIndex: return "Full-Text Index"
        case .calculatedView: return "Calculation View"
        case .analyticView: return "Analytic View"
        case .dataFoundation: return "Data Foundation"
        }
    }

    /// Artifact type code for HDI API.
    var typeCode: String {
        switch self {
        case .table: return "TABLE"
        case .view: return "VIEW"
        case .procedure: return "PROCEDURE"
        case .tableFunctionImport: return "TABLE FUNCTION"
        case .analyticPrivilege: return "ANALYTIC PRIVILEGE"
        case .synonym: return "SYNONYM"
        case .sequence: return "SEQUENCE"
        case .index: return "INDEX"
        case .constraint: return "CONSTRAINT"
        case .trigger: return "TRIGGER"
        case .replication: return "REPLICATION"
        case .graphWorkspace: return "GRAPH WORKSPACE"
        case .fullTextIndex: return "FULLTEXT INDEX"
        case .calculatedView: return "CALCULATION VIEW"
        case .analyticView: return "ANALYTIC VIEW"
        case .dataFoundation: return "DATA FOUNDATION"
        }
    }

    /// Parse artifact type from file extension.
    static func from(extension ext: String) -> HDIArtifactType? {
        let normalized = ext.hasPrefix(".") ? ext : ".\(ext)"
        return HDIArtifactType(rawValue: normalized)
    }
}

/// HDI artifact metadata returned from HDI API.
struct HDIArtifact: Identifiable, Sendable {
    let id: String
    let name: String
    let type: HDIArtifactType
    let container: String
    let createdAt: Date?
    let modifiedAt: Date?
    let createdBy: String?
    let artifactVersion: String?
    let status: HDIArtifactStatus

    init(
        name: String,
        type: HDIArtifactType,
        container: String,
        createdAt: Date? = nil,
        modifiedAt: Date? = nil,
        createdBy: String? = nil,
        artifactVersion: String? = nil,
        status: HDIArtifactStatus = .deployed
    ) {
        self.id = "\(container)::\(name)"
        self.name = name
        self.type = type
        self.container = container
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.createdBy = createdBy
        self.artifactVersion = artifactVersion
        self.status = status
    }

    /// Full HDI object name with container prefix.
    var fullName: String {
        "\(container)::\(name)"
    }
}

/// Status of an HDI artifact in the container.
enum HDIArtifactStatus: String, Sendable {
    case deployed = "DEPLOYED"
    case modified = "MODIFIED"
    case new = "NEW"
    case deleted = "DELETED"
    case error = "ERROR"
    case unknown = "UNKNOWN"
}

/// HDI container metadata.
struct HDIContainerInfo: Identifiable, Sendable {
    let id: String
    let name: String
    let schema: String
    let artifactCount: Int
    let createdAt: Date?
    let isActive: Bool

    init(
        name: String,
        schema: String,
        artifactCount: Int = 0,
        createdAt: Date? = nil,
        isActive: Bool = true
    ) {
        self.id = name
        self.name = name
        self.schema = schema
        self.artifactCount = artifactCount
        self.createdAt = createdAt
        self.isActive = isActive
    }
}

/// Parses connection configuration from VCAP_SERVICES and custom JSON formats
/// for HDI container connections.
struct HDIParser {
    private let vcapParser: VCAPParser

    init(vcapParser: VCAPParser = VCAPParser()) {
        self.vcapParser = vcapParser
    }

    /// Parse VCAP_SERVICES JSON (Cloud Foundry format).
    /// Returns the first HANA service credentials with HDI container support.
    func parseVCAP(_ json: String) throws -> ConnectionConfig {
        return try vcapParser.parseVCAP(json)
    }

    /// Parse custom Gridex JSON connection format for HDI.
    /// Supports both direct credentials and HDI container bindings.
    func parseCustomJSON(_ json: String) throws -> ConnectionConfig {
        return try vcapParser.parseCustomJSON(json)
    }

    /// Parse HDI bindings from VCAP_SERVICES credentials.
    /// Returns user, password, and container schema name.
    func parseHDIBindings(from credentials: [String: Any]) throws -> (user: String, password: String, schema: String) {
        guard let container = credentials["container"] as? String else {
            throw HDIParserError.missingContainer
        }

        // HDI bindings contain the container-specific user credentials
        guard let bindings = credentials["hdibindings"] as? [String: Any] ?? parseBindingsString(credentials["hdibindings"]) else {
            throw HDIParserError.missingBindings
        }

        guard let user = bindings["user"] as? String ?? bindings["username"] as? String else {
            throw HDIParserError.missingUser
        }

        guard let password = bindings["password"] as? String else {
            throw HDIParserError.missingBindings
        }

        return (user: user, password: password, schema: container)
    }

    /// Parse bindings from string format (JSON string in credentials).
    private func parseBindingsString(_ value: Any?) -> [String: Any]? {
        guard let bindingsStr = value as? String,
              let data = bindingsStr.data(using: .utf8),
              let bindings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return bindings
    }

    /// Build ConnectionConfig from HDI-specific parameters.
    func buildConnectionConfig(
        host: String,
        port: Int,
        user: String,
        password: String,
        container: String,
        bindings: String? = nil
    ) -> ConnectionConfig {
        var config = ConnectionConfig(
            name: container,
            databaseType: .hana,
            host: host,
            port: port,
            database: nil,
            username: user
        )
        config.hdiContainerName = container
        config.useHDI = true
        config.hdibindings = bindings ?? password
        return config
    }

    /// Extract container name from HDI user name.
    /// HDI container users follow pattern: `<CONTAINER_NAME>::<ROLE>`
    func extractContainerName(from userName: String) -> String? {
        let parts = userName.components(separatedBy: "::")
        guard parts.count >= 1 else { return nil }
        return parts[0]
    }

    /// Validate HDI container name format.
    /// Container names must be valid HANA schema identifiers (alphanumeric + underscore, max 127 chars).
    func isValidContainerName(_ name: String) -> Bool {
        let pattern = "^[A-Za-z_][A-Za-z0-9_]{0,126}$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return regex.firstMatch(in: name, range: range) != nil
    }

    /// Validate artifact name format.
    /// Artifact names follow HANA identifier rules with optional prefix.
    func isValidArtifactName(_ name: String) -> Bool {
        let pattern = "^[A-Za-z_][A-Za-z0-9_]{0,123}(::[A-Za-z_][A-Za-z0-9_]{0,123})?$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return regex.firstMatch(in: name, range: range) != nil
    }

    /// Determine artifact type from file extension.
    func artifactType(from filename: String) -> HDIArtifactType? {
        let ext = (filename as NSString).pathExtension
        return HDIArtifactType.from(extension: ext)
    }
}
