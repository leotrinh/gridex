// HDIContainerManager.swift
// Gridex
//
// HDI (HANA Deployment Infrastructure) container lifecycle operations.
// Uses HANA SQL via HANAAdapter for artifact management.

import Foundation

/// Errors specific to HDI container operations.
enum HDIError: Error, LocalizedError {
    case notConnected
    case containerNotFound(String)
    case artifactNotFound(String)
    case artifactDeployFailed(String)
    case artifactUndeployFailed(String)
    case invalidArtifactContent(String)
    case containerAccessDenied(String)
    case queryFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected to HANA database"
        case .containerNotFound(let name): return "HDI container '\(name)' not found"
        case .artifactNotFound(let name): return "HDI artifact '\(name)' not found"
        case .artifactDeployFailed(let msg): return "Failed to deploy artifact: \(msg)"
        case .artifactUndeployFailed(let msg): return "Failed to undeploy artifact: \(msg)"
        case .invalidArtifactContent(let msg): return "Invalid artifact content: \(msg)"
        case .containerAccessDenied(let name): return "Access denied to container '\(name)'"
        case .queryFailed(let msg): return "HDI query failed: \(msg)"
        }
    }
}

/// Manages HDI container lifecycle operations including deploy/undeploy of artifacts.
/// Uses composition with HANAAdapter to execute HANA SQL for HDI operations.
actor HDIContainerManager {
    private let adapter: HANAAdapter
    private let parser: HDIParser
    private var currentContainer: String?

    init(adapter: HANAAdapter, parser: HDIParser = HDIParser()) {
        self.adapter = adapter
        self.parser = parser
    }

    // MARK: - Connection State

    /// Set the current HDI container context.
    func setCurrentContainer(_ container: String?) {
        currentContainer = container
    }

    /// Get the current HDI container context.
    func getCurrentContainer() -> String? {
        return currentContainer
    }

    // MARK: - Container Inspection

    /// List all HDI containers accessible to the current user.
    /// Returns container metadata including name, schema, and artifact counts.
    func listHDIContainers() async throws -> [HDIContainerInfo] {
        try ensureConnected()

        // Query HDI container information from system views
        // HDI containers appear as schemas with specific properties
        let sql = """
            SELECT SCHEMA_NAME, CREATE_TIME, CURRENT_USER
            FROM INFORMATION_SCHEMA.SCHEMATA
            WHERE SCHEMA_NAME NOT LIKE 'SYS%'
            AND SCHEMA_NAME NOT LIKE '_SYS%'
            AND SCHEMA_NAME NOT LIKE 'SAP_%'
            ORDER BY SCHEMA_NAME
            """

        let result = try await adapter.executeRaw(sql: sql)

        var containers: [HDIContainerInfo] = []
        for row in result.rows {
            guard let schemaName = row[safe: 0]?.stringValue else { continue }

            // Check if this schema is an HDI container by querying artifact count
            let artifactCount = try? await countArtifacts(in: schemaName)

            let createdAt: Date?
            if let timestampStr = row[safe: 1]?.stringValue {
                createdAt = parseTimestamp(timestampStr)
            } else {
                createdAt = nil
            }

            let container = HDIContainerInfo(
                name: schemaName,
                schema: schemaName,
                artifactCount: artifactCount ?? 0,
                createdAt: createdAt,
                isActive: true
            )
            containers.append(container)
        }

        return containers
    }

    /// List all artifacts in an HDI container.
    /// Returns artifact metadata including name, type, and status.
    func listHDIArtifacts(in container: String) async throws -> [HDIArtifact] {
        try ensureConnected()

        // HDI artifacts are stored in the container's artifact tables
        // Use HDI system views to get artifact information
        let sql = """
            SELECT ARTIFACT_NAME, ARTIFACT_TYPE, CREATE_TIME, MODIFY_TIME, CREATED_BY, ARTIFACT_VERSION, STATUS
            FROM \(container).ARTIFACTS
            ORDER BY ARTIFACT_NAME
            """

        do {
            let result = try await adapter.executeRaw(sql: sql)
            return parseArtifactRows(result.rows, container: container)
        } catch {
            // Fallback: try querying via HDI API compatible query
            return try await listHDIArtifactsFallback(in: container)
        }
    }

    /// Fallback method to list artifacts using HDI API compatible approach.
    private func listHDIArtifactsFallback(in container: String) async throws -> [HDIArtifact] {
        // Query artifacts from M_HDI_ARTIFACTS if available
        let sql = """
            SELECT ARTIFACT_NAME, ARTIFACT_TYPE, CREATE_TIMESTAMP, MODIFY_TIMESTAMP, CREATED_BY, VERSION, STATUS
            FROM SYS.M_HDI_ARTIFACTS
            WHERE SCHEMA_NAME = ?
            ORDER BY ARTIFACT_NAME
            """

        let result = try await adapter.executeWithRowValues(
            sql: sql,
            parameters: [.string(container)]
        )

        return parseArtifactRows(result.rows, container: container)
    }

    /// Parse artifact rows into HDIArtifact objects.
    private func parseArtifactRows(_ rows: [[RowValue]], container: String) -> [HDIArtifact] {
        return rows.compactMap { row -> HDIArtifact? in
            guard let name = row[safe: 0]?.stringValue else { return nil }

            let typeStr = row[safe: 1]?.stringValue ?? ""
            let artifactType = parseArtifactType(typeStr)

            let createdAt: Date?
            if let ts = row[safe: 2]?.stringValue {
                createdAt = parseTimestamp(ts)
            } else {
                createdAt = nil
            }

            let modifiedAt: Date?
            if let ts = row[safe: 3]?.stringValue {
                modifiedAt = parseTimestamp(ts)
            } else {
                modifiedAt = nil
            }

            let createdBy = row[safe: 4]?.stringValue
            let version = row[safe: 5]?.stringValue
            let statusStr = row[safe: 6]?.stringValue ?? "DEPLOYED"
            let status = HDIArtifactStatus(rawValue: statusStr.uppercased()) ?? .unknown

            return HDIArtifact(
                name: name,
                type: artifactType,
                container: container,
                createdAt: createdAt,
                modifiedAt: modifiedAt,
                createdBy: createdBy,
                artifactVersion: version,
                status: status
            )
        }
    }

    /// Parse artifact type string to HDIArtifactType enum.
    private func parseArtifactType(_ typeStr: String) -> HDIArtifactType {
        let normalized = typeStr.uppercased().replacingOccurrences(of: " ", with: "")

        switch normalized {
        case "TABLE", ".HDBTABLES": return .table
        case "VIEW", ".HDBVIEWS": return .view
        case "PROCEDURE", ".HDBPROCEDURES": return .procedure
        case "TABLEFUNCTION", "TABLE FUNCTION", ".HDBTI": return .tableFunctionImport
        case "ANALYTICPRIVILEGE", "ANALYTIC PRIVILEGE", ".HDBANALYTICPRI": return .analyticPrivilege
        case "SYNONYM", ".HDBSYNONYM": return .synonym
        case "SEQUENCE", ".HDBSEQUENCE": return .sequence
        case "INDEX", ".HDBINDEX": return .index
        case "CONSTRAINT", ".HDBCONSTRAINT": return .constraint
        case "TRIGGER", ".HDBTRIGGER": return .trigger
        case "REPLICATION", ".HDBREPLICATION": return .replication
        case "GRAPHWORKSPACE", "GRAPH WORKSPACE", ".HDBGRAPHWORKSPACE": return .graphWorkspace
        case "FULLTEXTINDEX", "FULLTEXT INDEX", ".HDBFULLTEXTINDEX": return .fullTextIndex
        case "CALCULATIONVIEW", "CALCULATION VIEW", ".HDBCALCULATIONVIEW": return .calculatedView
        case "ANALYTICVIEW", "ANALYTIC VIEW", ".HDBANALYTICVIEW": return .analyticView
        case "DATAFOUNDATION", "DATA FOUNDATION", ".HDBDATAFOUNDATION": return .dataFoundation
        default: return .table
        }
    }

    /// Get container metadata including artifact count and properties.
    func getContainerInfo(container: String) async throws -> HDIContainerInfo {
        try ensureConnected()

        // Query container schema information
        let schemaSql = """
            SELECT SCHEMA_NAME, CREATE_TIME
            FROM INFORMATION_SCHEMA.SCHEMATA
            WHERE SCHEMA_NAME = ?
            """

        let schemaResult = try await adapter.executeWithRowValues(
            sql: schemaSql,
            parameters: [.string(container)]
        )

        guard let schemaName = schemaResult.rows.first?.first?.stringValue else {
            throw HDIError.containerNotFound(container)
        }

        let createdAt: Date?
        if let timestampStr = schemaResult.rows.first?[safe: 1]?.stringValue {
            createdAt = parseTimestamp(timestampStr)
        } else {
            createdAt = nil
        }

        let artifactCount = try await countArtifacts(in: container)

        return HDIContainerInfo(
            name: schemaName,
            schema: schemaName,
            artifactCount: artifactCount,
            createdAt: createdAt,
            isActive: true
        )
    }

    /// Count total artifacts in a container.
    private func countArtifacts(in container: String) async throws -> Int {
        let sql = "SELECT COUNT(*) FROM \(container).ARTIFACTS"

        do {
            let result = try await adapter.executeRaw(sql: sql)
            return result.rows.first?.first?.intValue ?? 0
        } catch {
            // Container might not have ARTIFACTS table yet
            return 0
        }
    }

    // MARK: - Artifact Deployment

    /// Deploy an HDI artifact to a container.
    /// The artifact content should be valid HDI artifact definition (JSON or SQL).
    func deployHDIArtifact(
        container: String,
        name: String,
        content: String,
        type: HDIArtifactType
    ) async throws {
        try ensureConnected()

        // Validate artifact name
        guard parser.isValidArtifactName(name) else {
            throw HDIError.invalidArtifactContent("Invalid artifact name: \(name)")
        }

        // HDI deployment uses the CONTAINER_ARTIFACTS API
        // Insert artifact into the container's artifacts table
        let artifactName = name.hasSuffix(type.rawValue) ? name : "\(name)\(type.rawValue)"

        let insertSql = """
            INSERT INTO \(container).ARTIFACTS
            (ARTIFACT_NAME, ARTIFACT_TYPE, ARTIFACT_CONTENT, CREATE_TIME, STATUS)
            VALUES (?, ?, ?, CURRENT_TIMESTAMP, 'NEW')
            """

        do {
            // Content is stored as CLOB
            try await adapter.executeWithRowValues(
                sql: insertSql,
                parameters: [.string(artifactName), .string(type.typeCode), .string(content)]
            )
        } catch {
            // Try alternative approach: use HDI API procedure
            try await deployViaHDIAPI(container: container, name: artifactName, content: content, type: type)
        }

        // Trigger HDI deployment
        try await triggerHDIProcess(container: container)
    }

    /// Deploy artifact using HDI API procedure call.
    private func deployViaHDIAPI(
        container: String,
        name: String,
        content: String,
        type: HDIArtifactType
    ) async throws {
        // Call HDI API to deploy artifact
        let deployProc = "\(container).hdi_artifacts=>deploy"

        // Use direct SQL to call HDI API
        let sql = """
            CALL \(deployProc) (?, ?, ?)
            """

        try await adapter.executeWithRowValues(
            sql: sql,
            parameters: [.string(name), .string(type.typeCode), .string(content)]
        )
    }

    /// Trigger HDI make process to apply pending artifact changes.
    private func triggerHDIProcess(container: String) async throws {
        // Call HDI make procedure to process pending artifacts
        let makeProc = "SYS.HDI_MAKE"

        let sql = """
            CALL \(makeProc) (?, ?)
            """

        do {
            try await adapter.executeWithRowValues(
                sql: sql,
                parameters: [.string(container), .string("DEFAULT")]
            )
        } catch {
            // HDI make might not be available in all configurations
            // Continue without triggering - artifact is staged
        }
    }

    /// Undeploy (remove) an HDI artifact from a container.
    func undeployHDIArtifact(container: String, name: String) async throws {
        try ensureConnected()

        // Validate artifact exists
        let existsSql = """
            SELECT ARTIFACT_NAME FROM \(container).ARTIFACTS
            WHERE ARTIFACT_NAME = ?
            """

        let result = try await adapter.executeWithRowValues(
            sql: existsSql,
            parameters: [.string(name)]
        )

        guard !result.rows.isEmpty else {
            throw HDIError.artifactNotFound(name)
        }

        // Mark artifact as deleted in HDI
        let deleteSql = """
            UPDATE \(container).ARTIFACTS
            SET STATUS = 'DELETED', MODIFY_TIME = CURRENT_TIMESTAMP
            WHERE ARTIFACT_NAME = ?
            """

        try await adapter.executeWithRowValues(
            sql: deleteSql,
            parameters: [.string(name)]
        )

        // Trigger HDI make to process the deletion
        try await triggerHDIProcess(container: container)
    }

    /// Redeploy an existing artifact (update with new content).
    func redeployHDIArtifact(
        container: String,
        name: String,
        content: String,
        type: HDIArtifactType
    ) async throws {
        try ensureConnected()

        // Check if artifact exists
        let existsSql = """
            SELECT ARTIFACT_NAME FROM \(container).ARTIFACTS
            WHERE ARTIFACT_NAME = ? OR ARTIFACT_NAME = ? OR ARTIFACT_NAME = ?
            """

        let nameVariants = [
            name,
            "\(name)\(type.rawValue)",
            name.replacingOccurrences(of: type.rawValue, with: "")
        ]

        let result = try await adapter.executeWithRowValues(
            sql: existsSql,
            parameters: nameVariants.map { .string($0) }
        )

        if result.rows.isEmpty {
            // Artifact doesn't exist, deploy new
            try await deployHDIArtifact(container: container, name: name, content: content, type: type)
        } else {
            // Artifact exists, update content
            let actualName = result.rows.first?[safe: 0]?.stringValue ?? name

            let updateSql = """
                UPDATE \(container).ARTIFACTS
                SET ARTIFACT_CONTENT = ?, MODIFY_TIME = CURRENT_TIMESTAMP, STATUS = 'MODIFIED'
                WHERE ARTIFACT_NAME = ?
                """

            try await adapter.executeWithRowValues(
                sql: updateSql,
                parameters: [.string(content), .string(actualName)]
            )

            // Trigger HDI make to apply changes
            try await triggerHDIProcess(container: container)
        }
    }

    // MARK: - Container Validation

    /// Validate that a container exists and is accessible.
    func validateContainer(_ container: String) async throws -> Bool {
        try ensureConnected()

        let sql = """
            SELECT SCHEMA_NAME FROM INFORMATION_SCHEMA.SCHEMATA
            WHERE SCHEMA_NAME = ?
            """

        let result = try await adapter.executeWithRowValues(
            sql: sql,
            parameters: [.string(container)]
        )

        return !result.rows.isEmpty
    }

    /// Check if the current user has access to a container.
    func hasContainerAccess(_ container: String) async throws -> Bool {
        try ensureConnected()

        // Check if user can select from container's artifacts
        let sql = "SELECT 1 FROM \(container).ARTIFACTS FETCH ROW ONLY"

        do {
            _ = try await adapter.executeRaw(sql: sql)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Helpers

    /// Ensure the adapter is connected before operations.
    private func ensureConnected() throws {
        if !adapter.isConnected {
            throw HDIError.notConnected
        }
    }

    /// Parse HANA timestamp string to Date.
    private func parseTimestamp(_ str: String) -> Date? {
        let formatters = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm:ss.SSS",
            "yyyy-MM-ddTHH:mm:ss",
            "yyyy-MM-ddTHH:mm:ssZ",
            "yyyy-MM-ddTHH:mm:ss.SSSZ"
        ]

        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "UTC")

        for format in formatters {
            df.dateFormat = format
            if let date = df.date(from: str) {
                return date
            }
        }

        return nil
    }
}

// MARK: - Array Extension for Safe Index

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
