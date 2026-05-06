#include <windows.h>
#include "Models/HANAAdapter.h"
#include "Services/Python/PythonSubprocessBridge.h"
#include <chrono>
#include <sstream>
#include <cstdlib>

namespace DBModels {

// ── String conversion helpers ─────────────────────────────────────────────────
std::wstring HANAAdapter::toWstring(const std::string& s)
{
    if (s.empty()) return {};
    int size = MultiByteToWideChar(CP_UTF8, 0, s.c_str(),
        static_cast<int>(s.size()), nullptr, 0);
    std::wstring result(size, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.c_str(),
        static_cast<int>(s.size()), &result[0], size);
    return result;
}

std::string HANAAdapter::toUtf8(const std::wstring& wstr)
{
    if (wstr.empty()) return {};
    int size = WideCharToMultiByte(CP_UTF8, 0, wstr.c_str(),
        static_cast<int>(wstr.size()), nullptr, 0, nullptr, nullptr);
    std::string result(size, '\0');
    WideCharToMultiByte(CP_UTF8, 0, wstr.c_str(),
        static_cast<int>(wstr.size()), &result[0], size, nullptr, nullptr);
    return result;
}

// ── Identifier/Literal quoting helpers ───────────────────────────────────────
std::string HANAAdapter::quoteIdentifier(const std::wstring& name)
{
    // HANA uses double quotes for identifiers
    return "\"" + toUtf8(name) + "\"";
}

std::string HANAAdapter::quoteLiteral(const std::wstring& value)
{
    // HANA uses single quotes with escaped single quotes ('')
    std::string utf8 = toUtf8(value);
    std::string escaped;
    escaped.reserve(utf8.size() + 2);
    escaped += '\'';
    for (char c : utf8)
    {
        if (c == '\'') escaped += "''";
        else escaped += c;
    }
    escaped += '\'';
    return escaped;
}

std::wstring HANAAdapter::quoteIdentifierW(const std::wstring& name)
{
    return L"\"" + name + L"\"";
}

std::wstring HANAAdapter::quoteLiteralW(const std::wstring& value)
{
    std::wstring escaped;
    escaped.reserve(value.size() + 2);
    escaped += L'\'';
    for (wchar_t c : value)
    {
        if (c == L'\'') escaped += L"''";
        else escaped += c;
    }
    escaped += L'\'';
    return escaped;
}

// ── Constructor / Destructor ────────────────────────────────────────────────────
HANAAdapter::HANAAdapter() = default;

HANAAdapter::~HANAAdapter()
{
    disconnect();
}

// ── Bridge helpers ─────────────────────────────────────────────────────────────
void HANAAdapter::ensureConnected() const
{
    if (!connected_)
        throw DatabaseError(DatabaseError::Code::ConnectionFailed, "Not connected to HANA");
}

std::string HANAAdapter::executeViaBridge(const std::string& sql)
{
    ensureConnected();

    // NDJSON protocol: send command JSON to stdin, read response JSON from stdout
    std::ostringstream cmd;
    cmd << "{\"command\":\"execute\",\"id\":1,\"sql\":";
    // Escape the SQL for JSON - escape backslashes and quotes
    for (char c : sql)
    {
        if (c == '\\') cmd << "\\\\";
        else if (c == '"') cmd << "\\\"";
        else cmd << c;
    }
    cmd << "\"}";

    return bridge_->sendCommand(cmd.str(), "1");
}

QueryResult HANAAdapter::parseJSONResponse(const std::string& json, const std::wstring& sql)
{
    QueryResult result;
    result.sql = sql;

    // Simple JSON parsing without external dependencies
    // Expected format: {"status": "ok", "columns": [...], "rows": [...], "row_count": N}
    //              or: {"status": "error", "message": "..."}

    if (json.find("\"status\":\"ok\"") == std::string::npos &&
        json.find("\"status\": \"ok\"") == std::string::npos)
    {
        // Check for error
        size_t msgStart = json.find("\"message\":\"");
        if (msgStart != std::string::npos)
        {
            msgStart += 10;
            size_t msgEnd = json.find("\"", msgStart);
            if (msgEnd != std::string::npos)
            {
                result.error = toWstring(json.substr(msgStart, msgEnd - msgStart));
            }
        }
        else
        {
            result.error = toWstring(json);
        }
        result.success = false;
        return result;
    }

    // Parse columns
    size_t colsStart = json.find("\"columns\":");
    if (colsStart != std::string::npos)
    {
        size_t arrStart = json.find("[", colsStart);
        size_t arrEnd = json.find("]", arrStart);
        if (arrStart != std::string::npos && arrEnd != std::string::npos)
        {
            std::string colsStr = json.substr(arrStart + 1, arrEnd - arrStart - 1);
            // Parse quoted column names
            size_t pos = 0;
            while (pos < colsStr.size())
            {
                size_t quoteStart = colsStr.find("\"", pos);
                if (quoteStart == std::string::npos) break;
                size_t quoteEnd = colsStr.find("\"", quoteStart + 1);
                if (quoteEnd == std::string::npos) break;
                std::string colName = colsStr.substr(quoteStart + 1, quoteEnd - quoteStart - 1);
                result.columnNames.push_back(toWstring(colName));
                pos = quoteEnd + 1;
            }
        }
    }

    // Parse rows
    size_t rowsStart = json.find("\"rows\":");
    if (rowsStart != std::string::npos)
    {
        size_t arrStart = json.find("[[", rowsStart);
        size_t arrEnd = json.find("]]", arrStart);
        if (arrStart != std::string::npos && arrEnd != std::string::npos)
        {
            std::string rowsStr = json.substr(arrStart + 2, arrEnd - arrStart - 2);

            // Split into rows by "],["
            size_t rowPos = 0;
            while (rowPos < rowsStr.size())
            {
                size_t rowEnd = rowsStr.find("],[", rowPos);
                if (rowEnd == std::string::npos) rowEnd = rowsStr.size();

                std::string rowStr = rowsStr.substr(rowPos, rowEnd - rowPos);
                TableRow tableRow;

                // Parse row values
                size_t valPos = 0;
                size_t colIdx = 0;
                while (valPos < rowStr.size() && colIdx < result.columnNames.size())
                {
                    // Find next value (skip whitespace and commas)
                    while (valPos < rowStr.size() && (rowStr[valPos] == ' ' || rowStr[valPos] == ','))
                        valPos++;

                    if (valPos >= rowStr.size()) break;

                    if (rowStr[valPos] == 'n' && rowStr.compare(valPos, 4, "null") == 0)
                    {
                        // SQL NULL value
                        tableRow.emplace(result.columnNames[colIdx], nullValue());
                        valPos += 4;
                    }
                    else if (rowStr[valPos] == '"')
                    {
                        // Quoted string value
                        size_t sStart = valPos + 1;
                        size_t sEnd = sStart;
                        while (sEnd < rowStr.size())
                        {
                            if (rowStr[sEnd] == '"')
                            {
                                if (sEnd + 1 < rowStr.size() && rowStr[sEnd + 1] == '"')
                                    sEnd++; // escaped quote
                                else
                                    break;
                            }
                            sEnd++;
                        }
                        std::string val = rowStr.substr(sStart, sEnd - sStart);
                        // Unescape double quotes
                        std::string unescaped;
                        for (size_t i = 0; i < val.size(); ++i)
                        {
                            if (val[i] == '"' && i + 1 < val.size() && val[i + 1] == '"')
                            {
                                unescaped += '"';
                                i++;
                            }
                            else
                            {
                                unescaped += val[i];
                            }
                        }
                        tableRow.emplace(result.columnNames[colIdx], toWstring(unescaped));
                        valPos = sEnd + 1;
                    }
                    else
                    {
                        // Unquoted value (number, etc.)
                        size_t valEnd = valPos;
                        while (valEnd < rowStr.size() && rowStr[valEnd] != ',')
                            valEnd++;
                        std::string val = rowStr.substr(valPos, valEnd - valPos);
                        tableRow.emplace(result.columnNames[colIdx], toWstring(val));
                        valPos = valEnd;
                    }
                    colIdx++;
                }

                result.rows.push_back(std::move(tableRow));
                rowPos = rowEnd + (rowEnd < rowsStr.size() ? 3 : 0);
            }
        }
    }

    // Parse row_count
    size_t rcStart = json.find("\"row_count\":");
    if (rcStart != std::string::npos)
    {
        size_t numStart = rcStart + 12;
        size_t numEnd = json.find_first_of(",}", numStart);
        if (numEnd != std::string::npos)
        {
            std::string numStr = json.substr(numStart, numEnd - numStart);
            result.totalRows = std::stoi(numStr);
        }
    }

    result.success = true;
    return result;
}

// ── Connection ─────────────────────────────────────────────────────────────────
void HANAAdapter::connect(const ConnectionConfig& config, const std::wstring& password)
{
    disconnect();

    config_ = config;

    // Launch Python subprocess bridge
    std::wstring pythonPath = L"python"; // rely on PATH
    std::wstring scriptPath = L"C:\\Dev\\git-leo\\gridex\\scripts\\hana_bridge.py";

    bridge_ = std::make_unique<Gridex::PythonSubprocessBridge>();
    bridge_->launch(pythonPath, scriptPath);

    // Build connect command
    std::string host = toUtf8(config.host);
    std::string user = toUtf8(config.username);
    std::string pass = toUtf8(password);
    std::string database = toUtf8(config.database);

    std::ostringstream cmd;
    cmd << "{\"command\":\"connect\",\"id\":1,";
    cmd << "\"host\":\"" << host << "\",";
    cmd << "\"port\":" << config.port << ",";
    cmd << "\"user\":\"" << user << "\",";
    cmd << "\"password\":\"" << pass << "\",";
    cmd << "\"database\":\"" << database << "\"}";

    std::string response = bridge_->sendCommand(cmd.str(), "1");

    // Parse response
    if (response.find("\"status\":\"ok\"") == std::string::npos &&
        response.find("\"status\": \"ok\"") == std::string::npos)
    {
        std::string errMsg = "Connection failed: ";
        size_t msgStart = response.find("\"message\":\"");
        if (msgStart != std::string::npos)
        {
            msgStart += 10;
            size_t msgEnd = response.find("\"", msgStart);
            if (msgEnd != std::string::npos)
                errMsg += response.substr(msgStart, msgEnd - msgStart);
        }
        else
        {
            errMsg += response;
        }
        bridge_->terminate();
        bridge_.reset();
        throw DatabaseError(DatabaseError::Code::ConnectionFailed, errMsg);
    }

    connected_ = true;
}

void HANAAdapter::disconnect()
{
    if (bridge_ && bridge_->isRunning())
    {
        bridge_->sendCommand("{\"command\":\"disconnect\",\"id\":1}", "1");
        bridge_->terminate();
    }
    bridge_.reset();
    connected_ = false;
}

bool HANAAdapter::testConnection(const ConnectionConfig& config, const std::wstring& password)
{
    try
    {
        connect(config, password);
        auto result = execute(L"SELECT 1");
        disconnect();
        return result.success;
    }
    catch (...)
    {
        disconnect();
        return false;
    }
}

bool HANAAdapter::isConnected() const { return connected_ && bridge_ && bridge_->isRunning(); }

// ── Query Execution ────────────────────────────────────────────────────────────
QueryResult HANAAdapter::execute(const std::wstring& sql)
{
    auto start = std::chrono::high_resolution_clock::now();
    std::string response = executeViaBridge(toUtf8(sql));
    auto end = std::chrono::high_resolution_clock::now();
    double durationMs = std::chrono::duration<double, std::milli>(end - start).count();

    QueryResult result = parseJSONResponse(response, sql);
    result.executionTimeMs = durationMs;
    return result;
}

QueryResult HANAAdapter::fetchRows(
    const std::wstring& table, const std::wstring& schema,
    int limit, int offset,
    const std::wstring& orderBy, bool ascending)
{
    std::string sql = buildSelectSQL(table, schema, limit, offset, orderBy, ascending);
    auto result = execute(toWstring(sql));

    // Get total count via separate query
    std::string countSql = "SELECT COUNT(*) AS cnt FROM " +
        quoteIdentifier(schema) + "." + quoteIdentifier(table);
    auto countResult = execute(toWstring(countSql));
    if (countResult.success && !countResult.rows.empty())
    {
        auto it = countResult.rows[0].find(L"cnt");
        if (it != countResult.rows[0].end() && !isNullCell(it->second))
            result.totalRows = std::stoi(toUtf8(it->second));
    }

    result.currentPage = (offset / limit) + 1;
    result.pageSize = limit;
    return result;
}

std::string HANAAdapter::buildSelectSQL(
    const std::wstring& table, const std::wstring& schema,
    int limit, int offset, const std::wstring& orderBy, bool ascending)
{
    std::string sql = "SELECT * FROM " +
        quoteIdentifier(schema) + "." + quoteIdentifier(table);

    if (!orderBy.empty())
        sql += " ORDER BY " + quoteIdentifier(orderBy) + (ascending ? " ASC" : " DESC");

    sql += " LIMIT " + std::to_string(limit) + " OFFSET " + std::to_string(offset);
    return sql;
}

// ── Schema Inspection ───────────────────────────────────────────────────────────
std::vector<std::wstring> HANAAdapter::listDatabases()
{
    // HANA typically has a single database; return current
    auto result = execute(L"SELECT CURRENT_DATABASE AS DB_NAME FROM DUMMY");
    std::vector<std::wstring> dbs;
    for (auto& row : result.rows)
    {
        auto it = row.find(L"DB_NAME");
        if (it != row.end()) dbs.push_back(it->second);
    }
    return dbs;
}

std::vector<std::wstring> HANAAdapter::listSchemas()
{
    auto result = execute(
        L"SELECT SCHEMA_NAME FROM INFORMATION_SCHEMA.SCHEMATA "
        L"WHERE SCHEMA_NAME NOT LIKE 'SYS%' AND SCHEMA_NAME NOT LIKE '_SYS%' "
        L"ORDER BY SCHEMA_NAME");

    std::vector<std::wstring> schemas;
    for (auto& row : result.rows)
    {
        auto it = row.find(L"SCHEMA_NAME");
        if (it != row.end()) schemas.push_back(it->second);
    }
    return schemas;
}

std::vector<TableInfo> HANAAdapter::listTables(const std::wstring& schema)
{
    std::wstring sql = L"SELECT TABLE_NAME, TABLE_TYPE FROM " +
        quoteIdentifierW(schema) + L".TABLES WHERE TABLE_TYPE = 'TABLE' ORDER BY TABLE_NAME";

    auto result = execute(sql);
    std::vector<TableInfo> tables;
    for (auto& row : result.rows)
    {
        TableInfo info;
        info.name = row[L"TABLE_NAME"];
        info.schema = schema;
        info.type = L"table";
        tables.push_back(info);
    }
    return tables;
}

std::vector<TableInfo> HANAAdapter::listViews(const std::wstring& schema)
{
    std::wstring sql = L"SELECT TABLE_NAME FROM " +
        quoteIdentifierW(schema) + L".VIEWS ORDER BY TABLE_NAME";

    auto result = execute(sql);
    std::vector<TableInfo> views;
    for (auto& row : result.rows)
    {
        TableInfo info;
        info.name = row[L"TABLE_NAME"];
        info.schema = schema;
        info.type = L"view";
        views.push_back(info);
    }
    return views;
}

std::vector<ColumnInfo> HANAAdapter::describeTable(
    const std::wstring& table, const std::wstring& schema)
{
    std::wstring sql =
        L"SELECT COLUMN_NAME, DATA_TYPE_NAME, IS_NULLABLE, DEFAULT_VALUE, POSITION "
        L"FROM " + quoteIdentifierW(schema) + L".TABLE_COLUMNS "
        L"WHERE TABLE_NAME = " + quoteLiteralW(table) + L" "
        L"ORDER BY POSITION";

    auto result = execute(sql);
    std::vector<ColumnInfo> columns;
    for (auto& row : result.rows)
    {
        ColumnInfo col;
        col.name = row[L"COLUMN_NAME"];
        col.dataType = row[L"DATA_TYPE_NAME"];
        col.nullable = (row[L"IS_NULLABLE"] == L"YES");
        col.defaultValue = !isNullCell(row[L"DEFAULT_VALUE"]) ? row[L"DEFAULT_VALUE"] : L"";
        auto ordIt = row.find(L"POSITION");
        if (ordIt != row.end() && !isNullCell(ordIt->second))
            col.ordinalPosition = std::stoi(toUtf8(ordIt->second));
        columns.push_back(col);
    }

    // Mark FK columns
    auto fks = listForeignKeys(table, schema);
    for (auto& fk : fks)
        for (auto& col : columns)
            if (col.name == fk.column)
            {
                col.isForeignKey = true;
                col.fkReferencedTable = fk.referencedTable;
                col.fkReferencedColumn = fk.referencedColumn;
            }

    return columns;
}

std::vector<IndexInfo> HANAAdapter::listIndexes(
    const std::wstring& table, const std::wstring& schema)
{
    std::wstring sql =
        L"SELECT INDEX_NAME, COLUMNS, IS_UNIQUE, INDEX_TYPE FROM " +
        quoteIdentifierW(schema) + L".INDEX_COLUMNS "
        L"WHERE TABLE_NAME = " + quoteLiteralW(table);

    auto result = execute(sql);
    std::vector<IndexInfo> indexes;
    for (auto& row : result.rows)
    {
        IndexInfo idx;
        idx.name = row[L"INDEX_NAME"];
        idx.columns = row[L"COLUMNS"];
        idx.isUnique = (row[L"IS_UNIQUE"] == L"TRUE");
        idx.algorithm = !isNullCell(row[L"INDEX_TYPE"]) ? row[L"INDEX_TYPE"] : L"";
        idx.isPrimary = (idx.name.find(L"PRIMARY") != std::wstring::npos);
        indexes.push_back(idx);
    }
    return indexes;
}

std::vector<ForeignKeyInfo> HANAAdapter::listForeignKeys(
    const std::wstring& table, const std::wstring& schema)
{
    std::wstring sql =
        L"SELECT CONSTRAINT_NAME, COLUMN_NAME, REFERENCED_TABLE_NAME, "
        L"REFERENCED_COLUMN_NAME, ON_UPDATE, ON_DELETE "
        L"FROM " + quoteIdentifierW(schema) + L".REFERENTIAL_CONSTRAINTS "
        L"WHERE TABLE_NAME = " + quoteLiteralW(table);

    auto result = execute(sql);
    std::vector<ForeignKeyInfo> fks;
    for (auto& row : result.rows)
    {
        ForeignKeyInfo fk;
        fk.name = row[L"CONSTRAINT_NAME"];
        fk.column = row[L"COLUMN_NAME"];
        fk.referencedTable = row[L"REFERENCED_TABLE_NAME"];
        fk.referencedColumn = row[L"REFERENCED_COLUMN_NAME"];
        fk.onUpdate = !isNullCell(row[L"ON_UPDATE"]) ? row[L"ON_UPDATE"] : L"RESTRICT";
        fk.onDelete = !isNullCell(row[L"ON_DELETE"]) ? row[L"ON_DELETE"] : L"RESTRICT";
        fks.push_back(fk);
    }
    return fks;
}

std::vector<std::wstring> HANAAdapter::listFunctions(const std::wstring& schema)
{
    std::wstring sql =
        L"SELECT FUNCTION_NAME FROM " + quoteIdentifierW(schema) +
        L".FUNCTIONS ORDER BY FUNCTION_NAME";

    auto result = execute(sql);
    std::vector<std::wstring> funcs;
    for (auto& row : result.rows)
    {
        auto it = row.find(L"FUNCTION_NAME");
        if (it != row.end()) funcs.push_back(it->second);
    }
    return funcs;
}

std::wstring HANAAdapter::getFunctionSource(
    const std::wstring& name, const std::wstring& schema)
{
    std::wstring sql =
        L"SELECT FUNCTION_CONTENT FROM " + quoteIdentifierW(schema) +
        L".FUNCTIONS WHERE FUNCTION_NAME = " + quoteLiteralW(name);

    auto result = execute(sql);
    if (!result.rows.empty())
    {
        auto it = result.rows[0].find(L"FUNCTION_CONTENT");
        if (it != result.rows[0].end()) return it->second;
    }
    return L"";
}

std::wstring HANAAdapter::getCreateTableSQL(
    const std::wstring& table, const std::wstring& schema)
{
    std::wstring sql =
        L"SELECT EXPORTED_CONTENT FROM " + quoteIdentifierW(schema) +
        L".EXPORTED_OBJECTS WHERE OBJECT_NAME = " + quoteLiteralW(table) +
        L" AND OBJECT_TYPE = 'TABLE'";

    auto result = execute(sql);
    if (!result.rows.empty())
    {
        auto it = result.rows[0].find(L"EXPORTED_CONTENT");
        if (it != result.rows[0].end()) return it->second;
    }
    return L"";
}

// ── DML ────────────────────────────────────────────────────────────────────────────
QueryResult HANAAdapter::insertRow(
    const std::wstring& table, const std::wstring& schema,
    const TableRow& values)
{
    std::wstring sql = L"INSERT INTO " + quoteIdentifierW(schema) + L"." +
        quoteIdentifierW(table) + L" (";
    std::wstring valsSql;
    bool first = true;
    for (auto& [col, val] : values)
    {
        if (!first) { sql += L", "; valsSql += L", "; }
        sql += quoteIdentifierW(col);
        valsSql += isNullCell(val) ? L"NULL" : quoteLiteralW(val);
        first = false;
    }
    sql += L") VALUES (" + valsSql + L")";
    return execute(sql);
}

QueryResult HANAAdapter::updateRow(
    const std::wstring& table, const std::wstring& schema,
    const TableRow& setValues, const TableRow& whereValues)
{
    std::wstring sql = L"UPDATE " + quoteIdentifierW(schema) + L"." +
        quoteIdentifierW(table) + L" SET ";
    bool first = true;
    for (auto& [col, val] : setValues)
    {
        if (!first) sql += L", ";
        sql += quoteIdentifierW(col) + L" = " +
            (isNullCell(val) ? L"NULL" : quoteLiteralW(val));
        first = false;
    }
    sql += L" WHERE ";
    first = true;
    for (auto& [col, val] : whereValues)
    {
        if (!first) sql += L" AND ";
        if (isNullCell(val))
            sql += quoteIdentifierW(col) + L" IS NULL";
        else
            sql += quoteIdentifierW(col) + L" = " + quoteLiteralW(val);
        first = false;
    }
    return execute(sql);
}

QueryResult HANAAdapter::deleteRow(
    const std::wstring& table, const std::wstring& schema,
    const TableRow& whereValues)
{
    std::wstring sql = L"DELETE FROM " + quoteIdentifierW(schema) + L"." +
        quoteIdentifierW(table) + L" WHERE ";
    bool first = true;
    for (auto& [col, val] : whereValues)
    {
        if (!first) sql += L" AND ";
        if (isNullCell(val))
            sql += quoteIdentifierW(col) + L" IS NULL";
        else
            sql += quoteIdentifierW(col) + L" = " + quoteLiteralW(val);
        first = false;
    }
    return execute(sql);
}

// ── Transactions ───────────────────────────────────────────────────────────────
void HANAAdapter::beginTransaction()
{
    execute(L"BEGIN");
}

void HANAAdapter::commitTransaction()
{
    execute(L"COMMIT");
}

void HANAAdapter::rollbackTransaction()
{
    execute(L"ROLLBACK");
}

// ── Server Info ────────────────────────────────────────────────────────────────
std::wstring HANAAdapter::serverVersion()
{
    auto result = execute(L"SELECT CURRENT_VERSION() AS VERSION FROM DUMMY");
    if (!result.rows.empty())
    {
        auto it = result.rows[0].find(L"VERSION");
        if (it != result.rows[0].end()) return it->second;
    }
    return L"";
}

std::wstring HANAAdapter::currentDatabase()
{
    auto result = execute(L"SELECT CURRENT_DATABASE AS DB_NAME FROM DUMMY");
    if (!result.rows.empty())
    {
        auto it = result.rows[0].find(L"DB_NAME");
        if (it != result.rows[0].end()) return it->second;
    }
    return L"";
}

} // namespace DBModels