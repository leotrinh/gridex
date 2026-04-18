// HANAAdapter.swift
// Gridex
//
// SAP HANA database adapter using PythonProcessBridge + hdbcli.

import Foundation

final class HANAAdapter: DatabaseAdapter, @unchecked Sendable {
    let databaseType: DatabaseType = .hana
    private(set) var isConnected: Bool = false

    private var bridge: PythonProcessBridge?
    private var connectionConfig: ConnectionConfig?
    private let pythonPath: String
    private let scriptPath: String

    // MARK: - Initialization

    init(pythonPath: String = PythonProcessBridge.findPythonPathInternal(),
         scriptPath: String = Bundle.main.path(forResource: "hana_bridge", ofType: "py") ?? "") {
        self.pythonPath = pythonPath
        self.scriptPath = scriptPath
    }

    // MARK: - Connection Lifecycle

    func connect(config: ConnectionConfig, password: String?) async throws {
        let effectivePassword = password ?? config.hdibindings ?? ""

        // Build bridge if not exists
        let bridgePath: String
        if scriptPath.isEmpty {
            // Fallback: look in scripts directory relative to bundle
            if let bundlePath = Bundle.main.path(forResource: "hana_bridge", ofType: "py") {
                bridgePath = bundlePath
            } else {
                bridgePath = "/usr/local/bin/hana_bridge.py"
            }
        } else {
            bridgePath = scriptPath
        }

        let newBridge = PythonProcessBridge(pythonPath: pythonPath, scriptPath: bridgePath)
        self.bridge = newBridge

        // Connect to Python subprocess
        try await newBridge.connect()

        // Connect to HANA database
        let host = config.host ?? "localhost"
        let port = config.port ?? 30013
        let user = config.username ?? ""
        let database = config.useHDI ? nil : (config.database ?? config.hdiContainerName)

        let response = try await newBridge.connectToDatabase(
            host: host,
            port: port,
            user: user,
            password: effectivePassword,
            database: database
        )

        let result = try parseJSONResponse(response)
        if result["status"] as? String != "ok" {
            let msg = result["message"] as? String ?? "Connection failed"
            throw GridexError.connectionFailed("SAP HANA: \(msg)")
        }

        connectionConfig = config
        isConnected = true
    }

    func disconnect() async throws {
        guard let bridge = bridge else { return }
        try await bridge.disconnectDatabase()
        bridge.terminate()
        self.bridge = nil
        isConnected = false
    }

    func testConnection(config: ConnectionConfig, password: String?) async throws -> Bool {
        let adapter = HANAAdapter()
        do {
            try await adapter.connect(config: config, password: password)
            _ = try await adapter.serverVersion()
            try await adapter.disconnect()
            return true
        } catch {
            try? await adapter.disconnect()
            throw error
        }
    }

    // MARK: - Query Execution

    func execute(query: String, parameters: [QueryParameter]?) async throws -> QueryResult {
        try ensureConnected()

        let sql: String
        if let params = parameters, !params.isEmpty {
            sql = bindParameters(query, parameters: params)
        } else {
            sql = query
        }

        return try await executeRaw(sql: sql)
    }

    func executeRaw(sql: String) async throws -> QueryResult {
        try ensureConnected()
        guard let bridge = bridge else { throw GridexError.queryExecutionFailed("Not connected") }

        let startTime = CFAbsoluteTimeGetCurrent()
        let upper = sql.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let queryType = detectQueryType(upper)

        let response = try await bridge.executeQuery(sql)
        let result = try parseJSONResponse(response)

        if result["status"] as? String == "error" {
            let msg = result["message"] as? String ?? "Query failed"
            throw GridexError.queryExecutionFailed("SAP HANA: \(msg)")
        }

        let columns = (result["columns"] as? [String])?.enumerated().map { idx, name in
            ColumnHeader(name: name, dataType: "VARCHAR", isNullable: true, tableName: nil)
        } ?? []

        let rawRows = result["rows"] as? [[Any?]] ?? []
        let rows = rawRows.map { row -> [RowValue] in
            row.map { value -> RowValue in
                decodeJSONCell(value)
            }
        }

        let rowCount = result["row_count"] as? Int ?? rows.count
        let duration = CFAbsoluteTimeGetCurrent() - startTime

        return QueryResult(
            columns: columns,
            rows: rows,
            rowsAffected: queryType == .select ? rowCount : rowCount,
            executionTime: duration,
            queryType: queryType
        )
    }

    func executeWithRowValues(sql: String, parameters: [RowValue]) async throws -> QueryResult {
        try ensureConnected()
        guard let bridge = bridge else { throw GridexError.queryExecutionFailed("Not connected") }

        let startTime = CFAbsoluteTimeGetCurrent()
        let upper = sql.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let queryType = detectQueryType(upper)

        // Build parameter map for JSON payload
        let paramList = parameters.enumerated().map { idx, value -> Any? in
            rowValueToJSON(value)
        }

        // HANA uses ? placeholders, send with params
        let payload: [String: Any] = [
            "command": "execute_with_params",
            "sql": sql,
            "params": paramList
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw GridexError.queryExecutionFailed("Failed to encode query")
        }

        let response = try await bridge.sendCommand(jsonString)
        let result = try parseJSONResponse(response)

        if result["status"] as? String == "error" {
            let msg = result["message"] as? String ?? "Query failed"
            throw GridexError.queryExecutionFailed("SAP HANA: \(msg)")
        }

        let columns = (result["columns"] as? [String])?.enumerated().map { idx, name in
            ColumnHeader(name: name, dataType: "VARCHAR", isNullable: true, tableName: nil)
        } ?? []

        let rawRows = result["rows"] as? [[Any?]] ?? []
        let rows = rawRows.map { row -> [RowValue] in
            row.map { decodeJSONCell($0) }
        }

        let rowCount = result["row_count"] as? Int ?? rows.count
        let duration = CFAbsoluteTimeGetCurrent() - startTime

        return QueryResult(
            columns: columns,
            rows: rows,
            rowsAffected: rowCount,
            executionTime: duration,
            queryType: queryType
        )
    }

    // MARK: - Schema Inspection

    func listDatabases() async throws -> [String] {
        let result = try await executeRaw(sql: "SELECT SCHEMA_NAME FROM INFORMATION_SCHEMA.SCHEMATA ORDER BY SCHEMA_NAME")
        return result.rows.compactMap { $0.first?.stringValue }
    }

    func listSchemas(database: String?) async throws -> [String] {
        let sql = """
            SELECT SCHEMA_NAME FROM INFORMATION_SCHEMA.SCHEMATA
            WHERE SCHEMA_NAME NOT LIKE 'SYS%' AND SCHEMA_NAME NOT LIKE '_SYS%'
            ORDER BY SCHEMA_NAME
            """
        let result = try await executeRaw(sql: sql)
        return result.rows.compactMap { $0.first?.stringValue }
    }

    func listTables(schema: String?) async throws -> [TableInfo] {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"
        let sql = """
            SELECT TABLE_NAME, TABLE_TYPE
            FROM \(schemaFilter).TABLES
            WHERE TABLE_TYPE IN ('TABLE', 'VIEW')
            ORDER BY TABLE_NAME
            """
        let result = try await executeRaw(sql: sql)
        return result.rows.compactMap { row -> TableInfo? in
            guard let name = row.first?.stringValue else { return nil }
            let typeStr = row.count > 1 ? row[1].stringValue ?? "TABLE" : "TABLE"
            let kind: TableKind = (typeStr == "VIEW" || typeStr == "CALC VIEW") ? .view : .table
            return TableInfo(name: name, schema: schema, type: kind, estimatedRowCount: nil)
        }
    }

    func listViews(schema: String?) async throws -> [ViewInfo] {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"
        let sql = """
            SELECT VIEW_NAME, VIEW_definition
            FROM \(schemaFilter).VIEWS
            ORDER BY VIEW_NAME
            """
        let result = try await executeRaw(sql: sql)
        return result.rows.compactMap { row -> ViewInfo? in
            guard let name = row.first?.stringValue else { return nil }
            let def = row.count > 1 ? row[1].stringValue : nil
            return ViewInfo(name: name, schema: schema, definition: def, isMaterialized: false)
        }
    }

    func describeTable(name: String, schema: String?) async throws -> TableDescription {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"

        async let colsTask = describeColumns(table: name, schema: schemaFilter)
        async let indexesTask = listIndexes(table: name, schema: schemaFilter)
        async let fksTask = listForeignKeys(table: name, schema: schemaFilter)

        let columns = try await colsTask
        let indexes = try await indexesTask
        let foreignKeys = try await fksTask

        return TableDescription(
            name: name,
            schema: schema,
            columns: columns,
            indexes: indexes,
            foreignKeys: foreignKeys,
            constraints: [],
            comment: nil,
            estimatedRowCount: nil
        )
    }

    private func describeColumns(table: String, schema: String) async throws -> [ColumnInfo] {
        let sql = """
            SELECT COLUMN_NAME, DATA_TYPE_NAME, IS_NULLABLE, DEFAULT_VALUE,
                   POSITION, DATA_TYPE_ID, LENGTH, SCALE, COMMENTS
            FROM \(schema).TABLE_COLUMNS
            WHERE TABLE_NAME = ?
            ORDER BY POSITION
            """
        let result = try await executeWithRowValues(
            sql: sql,
            parameters: [.string(table)]
        )

        return result.rows.enumerated().compactMap { idx, row -> ColumnInfo? in
            guard let colName = row[safe: 0]?.stringValue else { return nil }
            let dataType = row[safe: 1]?.stringValue ?? "VARCHAR"
            let nullable = row[safe: 2]?.stringValue == "TRUE" || row[safe: 2]?.stringValue == "X"
            let defaultVal = row[safe: 3]?.stringValue
            let ordinal = row[safe: 4]?.intValue ?? idx
            let precision = row[safe: 6]?.intValue
            let scale = row[safe: 7]?.intValue
            let comment = row[safe: 8]?.stringValue

            return ColumnInfo(
                name: colName,
                dataType: formatHanaType(dataType, precision: precision, scale: scale),
                isNullable: nullable,
                defaultValue: defaultVal,
                isPrimaryKey: false,
                isAutoIncrement: defaultVal?.contains("NEXTVAL") == true,
                comment: comment,
                ordinalPosition: ordinal,
                characterMaxLength: precision
            )
        }
    }

    func listIndexes(table: String, schema: String?) async throws -> [IndexInfo] {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"
        let sql = """
            SELECT INDEX_NAME, COLUMNS, IS_UNIQUE, INDEX_TYPE
            FROM \(schemaFilter).INDEXES
            WHERE TABLE_NAME = ? AND INDEX_NAME NOT LIKE '$$%'
            ORDER BY INDEX_NAME
            """
        let result = try await executeWithRowValues(
            sql: sql,
            parameters: [.string(table)]
        )

        return result.rows.compactMap { row -> IndexInfo? in
            guard let name = row[safe: 0]?.stringValue else { return nil }
            let colsStr = row[safe: 1]?.stringValue ?? ""
            let columns = colsStr.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            let unique = row[safe: 2]?.stringValue == "TRUE"
            let type = row[safe: 3]?.stringValue
            return IndexInfo(name: name, columns: columns, isUnique: unique, type: type, tableName: table, condition: nil, include: nil, comment: nil)
        }
    }

    func listForeignKeys(table: String, schema: String?) async throws -> [ForeignKeyInfo] {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"
        let sql = """
            SELECT CONSTRAINT_NAME, COLUMN_NAME, REFERENCED_TABLE_NAME, REFERENCED_COLUMN_NAME,
                   REFERENCED_SCHEMA_NAME, DELETE_RULE, UPDATE_RULE
            FROM \(schemaFilter).REFERENTIAL_CONSTRAINTS
            WHERE TABLE_NAME = ?
            ORDER BY CONSTRAINT_NAME
            """
        let result = try await executeWithRowValues(
            sql: sql,
            parameters: [.string(table)]
        )

        return result.rows.compactMap { row -> ForeignKeyInfo? in
            guard let name = row[safe: 0]?.stringValue,
                  let col = row[safe: 1]?.stringValue,
                  let refTable = row[safe: 2]?.stringValue,
                  let refCol = row[safe: 3]?.stringValue else { return nil }
            let onDelete = parseFKAction(row[safe: 5]?.stringValue)
            let onUpdate = parseFKAction(row[safe: 6]?.stringValue)
            return ForeignKeyInfo(
                name: name,
                columns: [col],
                referencedTable: refTable,
                referencedColumns: [refCol],
                onDelete: onDelete,
                onUpdate: onUpdate
            )
        }
    }

    func listFunctions(schema: String?) async throws -> [String] {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"
        let sql = """
            SELECT PROCEDURE_NAME || '(' || PARAMETER_LIST || ')' AS SIGNATURE
            FROM \(schemaFilter).PROCEDURES
            WHERE IS_FUNCTION = 'TRUE'
            ORDER BY PROCEDURE_NAME
            """
        let result = try await executeRaw(sql: sql)
        return result.rows.compactMap { $0.first?.stringValue }
    }

    func getFunctionSource(name: String, schema: String?) async throws -> String {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"
        let sql = """
            SELECT DEFINITION FROM \(schemaFilter).OBJECT_URESENTATION
            WHERE OBJECT_NAME = ? AND OBJECT_TYPE = 'FUNCTION'
            """
        let result = try await executeWithRowValues(
            sql: sql,
            parameters: [.string(name)]
        )
        return result.rows.first?.first?.stringValue ?? ""
    }

    func listProcedures(schema: String?) async throws -> [String] {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"
        let sql = """
            SELECT PROCEDURE_NAME FROM \(schemaFilter).PROCEDURES
            WHERE IS_FUNCTION = 'FALSE'
            ORDER BY PROCEDURE_NAME
            """
        let result = try await executeRaw(sql: sql)
        return result.rows.compactMap { $0.first?.stringValue }
    }

    func getProcedureSource(name: String, schema: String?) async throws -> String {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"
        let sql = """
            SELECT DEFINITION FROM \(schemaFilter).OBJECT_URESENTATION
            WHERE OBJECT_NAME = ? AND OBJECT_TYPE = 'PROCEDURE'
            """
        let result = try await executeWithRowValues(
            sql: sql,
            parameters: [.string(name)]
        )
        return result.rows.first?.first?.stringValue ?? ""
    }

    func listProcedureParameters(name: String, schema: String?) async throws -> [String] {
        let schemaFilter = schema ?? "CURRENT_SCHEMA"
        let sql = """
            SELECT PARAMETER_NAME, DATA_TYPE_NAME, PARAMETER_TYPE, POSITION
            FROM \(schemaFilter).PROCEDURE_URESENTETERS
            WHERE PROCEDURE_NAME = ?
            ORDER BY POSITION
            """
        let result = try await executeWithRowValues(
            sql: sql,
            parameters: [.string(name)]
        )
        return result.rows.compactMap { row -> String? in
            guard let pname = row[safe: 0]?.stringValue,
                  let dtype = row[safe: 1]?.stringValue,
                  let ptype = row[safe: 2]?.stringValue else { return nil }
            return "\(pname) \(dtype) \(ptype)"
        }
    }

    // MARK: - Data Manipulation

    func insertRow(table: String, schema: String?, values: [String: RowValue]) async throws -> QueryResult {
        let d = SQLDialect.hana
        let schemaPrefix = schema.map { d.quoteIdentifier($0) + "." } ?? ""
        let cols = values.keys.map { d.quoteIdentifier($0) }.joined(separator: ", ")
        let placeholders = (1...values.count).map { "?" }.joined(separator: ", ")
        let sql = "INSERT INTO \(schemaPrefix)\(d.quoteIdentifier(table)) (\(cols)) VALUES (\(placeholders))"
        return try await executeWithRowValues(sql: sql, parameters: Array(values.values))
    }

    func updateRow(table: String, schema: String?, set values: [String: RowValue], where conditions: [String: RowValue]) async throws -> QueryResult {
        let d = SQLDialect.hana
        let schemaPrefix = schema.map { d.quoteIdentifier($0) + "." } ?? ""
        let setClauses = values.keys.enumerated().map { idx, k in "\(d.quoteIdentifier(k)) = ?" }.joined(separator: ", ")
        let whereClauses = conditions.keys.enumerated().map { idx, k in "\(d.quoteIdentifier(k)) = ?" }.joined(separator: " AND ")
        let sql = "UPDATE \(schemaPrefix)\(d.quoteIdentifier(table)) SET \(setClauses) WHERE \(whereClauses)"
        let params = Array(values.values) + Array(conditions.values)
        return try await executeWithRowValues(sql: sql, parameters: params)
    }

    func deleteRow(table: String, schema: String?, where conditions: [String: RowValue]) async throws -> QueryResult {
        let d = SQLDialect.hana
        let schemaPrefix = schema.map { d.quoteIdentifier($0) + "." } ?? ""
        let whereClauses = conditions.keys.enumerated().map { idx, k in "\(d.quoteIdentifier(k)) = ?" }.joined(separator: " AND ")
        let sql = "DELETE FROM \(schemaPrefix)\(d.quoteIdentifier(table)) WHERE \(whereClauses)"
        return try await executeWithRowValues(sql: sql, parameters: Array(conditions.values))
    }

    // MARK: - Transaction Support

    func beginTransaction() async throws {
        _ = try await executeRaw(sql: "BEGIN")
    }

    func commitTransaction() async throws {
        _ = try await executeRaw(sql: "COMMIT")
    }

    func rollbackTransaction() async throws {
        _ = try await executeRaw(sql: "ROLLBACK")
    }

    // MARK: - Pagination

    func fetchRows(table: String, schema: String?, columns: [String]?, where filter: FilterExpression?, orderBy: [QuerySortDescriptor]?, limit: Int, offset: Int) async throws -> QueryResult {
        let d = SQLDialect.hana
        let schemaPrefix = schema.map { d.quoteIdentifier($0) + "." } ?? ""
        let colList = columns?.map { d.quoteIdentifier($0) }.joined(separator: ", ") ?? "*"
        var sql = "SELECT \(colList) FROM \(schemaPrefix)\(d.quoteIdentifier(table))"
        if let filter, !filter.conditions.isEmpty {
            sql += " WHERE \(filter.toSQL(dialect: d))"
        }
        if let orderBy, !orderBy.isEmpty {
            sql += " ORDER BY " + orderBy.map { $0.toSQL(dialect: d) }.joined(separator: ", ")
        }
        sql += " LIMIT \(limit) OFFSET \(offset)"
        return try await executeRaw(sql: sql)
    }

    // MARK: - Database Management

    func createDatabase(name: String) async throws {
        _ = try await executeRaw(sql: "CREATE DATABASE \(SQLDialect.hana.quoteIdentifier(name))")
    }

    func dropDatabase(name: String) async throws {
        _ = try await executeRaw(sql: "DROP DATABASE \(SQLDialect.hana.quoteIdentifier(name))")
    }

    // MARK: - Database-Specific

    func serverVersion() async throws -> String {
        let r = try await executeRaw(sql: "SELECT VERSION FROM SYS.M_DATABASE")
        return r.rows.first?.first?.stringValue ?? "SAP HANA"
    }

    func currentDatabase() async throws -> String? {
        let r = try await executeRaw(sql: "SELECT CURRENT_SCHEMA FROM DUMMY")
        return r.rows.first?.first?.stringValue
    }

    // MARK: - Helpers

    private func ensureConnected() throws {
        guard isConnected, bridge != nil else {
            throw GridexError.queryExecutionFailed("Not connected to SAP HANA")
        }
    }

    private func detectQueryType(_ upper: String) -> QueryType {
        if upper.hasPrefix("SELECT") || upper.hasPrefix("WITH") { return .select }
        if upper.hasPrefix("INSERT") { return .insert }
        if upper.hasPrefix("UPDATE") { return .update }
        if upper.hasPrefix("DELETE") { return .delete }
        if upper.hasPrefix("CREATE") || upper.hasPrefix("ALTER") || upper.hasPrefix("DROP") { return .ddl }
        return .other
    }

    private func parseJSONResponse(_ response: String) throws -> [String: Any] {
        guard let data = response.data(using: .utf8) else {
            throw GridexError.queryExecutionFailed("Invalid response encoding")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GridexError.queryExecutionFailed("Malformed JSON response: \(response.prefix(200))")
        }
        return json
    }

    private func decodeJSONCell(_ value: Any?) -> RowValue {
        guard let value = value else { return .null }
        if let s = value as? String { return .string(s) }
        if let i = value as? Int { return .integer(Int64(i)) }
        if let i64 = value as? Int64 { return .integer(i64) }
        if let d = value as? Double { return .double(d) }
        if let b = value as? Bool { return .boolean(b) }
        return .string(String(describing: value))
    }

    private func rowValueToJSON(_ value: RowValue) -> Any? {
        switch value {
        case .null: return nil
        case .string(let v): return v
        case .integer(let v): return v
        case .double(let v): return v
        case .boolean(let v): return v
        case .date(let v):
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
            fmt.timeZone = TimeZone(identifier: "UTC")
            return fmt.string(from: v)
        case .uuid(let v): return v.uuidString
        case .json(let v): return v
        case .data(let v): return v.base64EncodedString()
        case .array(let v): return v.map { rowValueToJSON($0) }
        }
    }

    private func bindParameters(_ sql: String, parameters: [QueryParameter]) -> String {
        var result = sql
        for (i, param) in parameters.enumerated() {
            let placeholder = "$\(i + 1)"
            let value: String
            switch param.value {
            case .null: value = "NULL"
            case .string(let v): value = "'\(v.replacingOccurrences(of: "'", with: "''"))'"
            case .integer(let v): value = "\(v)"
            case .double(let v): value = "\(v)"
            case .boolean(let v): value = v ? "TRUE" : "FALSE"
            case .date(let v):
                let fmt = DateFormatter()
                fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
                fmt.timeZone = TimeZone(identifier: "UTC")
                value = "'\(fmt.string(from: v))'"
            case .uuid(let v): value = "'\(v.uuidString)'"
            case .json(let v): value = "'\(v.replacingOccurrences(of: "'", with: "''"))'"
            case .data, .array: value = "NULL"
            }
            result = result.replacingOccurrences(of: placeholder, with: value)
        }
        return result
    }

    private func formatHanaType(_ type: String, precision: Int?, scale: Int?) -> String {
        if let prec = precision, let scl = scale {
            return "\(type)(\(prec),\(scl))"
        } else if let prec = precision {
            return "\(type)(\(prec))"
        }
        return type
    }

    private func parseFKAction(_ code: String?) -> ForeignKeyAction {
        switch code?.uppercased() {
        case "CASCADE": return .cascade
        case "SET NULL": return .setNull
        case "SET DEFAULT": return .setDefault
        case "RESTRICT": return .restrict
        default: return .noAction
        }
    }
}

// MARK: - Array Extension for Safe Index

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
