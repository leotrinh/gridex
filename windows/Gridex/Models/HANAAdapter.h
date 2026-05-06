#pragma once
#include "DatabaseAdapter.h"
#include <string>
#include <memory>

namespace Gridex {
    class PythonSubprocessBridge;
}

namespace DBModels {

class HANAAdapter : public DatabaseAdapter
{
public:
    HANAAdapter();
    ~HANAAdapter() override;

    // Connection
    void connect(const ConnectionConfig& config, const std::wstring& password) override;
    void disconnect() override;
    bool testConnection(const ConnectionConfig& config, const std::wstring& password) override;
    bool isConnected() const override;

    // Query Execution
    QueryResult execute(const std::wstring& sql) override;
    QueryResult fetchRows(const std::wstring& table, const std::wstring& schema,
                         int limit, int offset,
                         const std::wstring& orderBy, bool ascending) override;

    // Schema Inspection
    std::vector<std::wstring> listDatabases() override;
    std::vector<std::wstring> listSchemas() override;
    std::vector<TableInfo> listTables(const std::wstring& schema) override;
    std::vector<TableInfo> listViews(const std::wstring& schema) override;
    std::vector<ColumnInfo> describeTable(const std::wstring& table, const std::wstring& schema) override;
    std::vector<IndexInfo> listIndexes(const std::wstring& table, const std::wstring& schema) override;
    std::vector<ForeignKeyInfo> listForeignKeys(const std::wstring& table, const std::wstring& schema) override;
    std::vector<std::wstring> listFunctions(const std::wstring& schema) override;
    std::wstring getFunctionSource(const std::wstring& name, const std::wstring& schema) override;
    std::wstring getCreateTableSQL(const std::wstring& table, const std::wstring& schema) override;

    // Data Manipulation
    QueryResult insertRow(const std::wstring& table, const std::wstring& schema, const TableRow& values) override;
    QueryResult updateRow(const std::wstring& table, const std::wstring& schema, const TableRow& setValues, const TableRow& whereValues) override;
    QueryResult deleteRow(const std::wstring& table, const std::wstring& schema, const TableRow& whereValues) override;

    // Transactions
    void beginTransaction() override;
    void commitTransaction() override;
    void rollbackTransaction() override;

    // Server Info
    std::wstring serverVersion() override;
    std::wstring currentDatabase() override;

private:
    std::unique_ptr<Gridex::PythonSubprocessBridge> bridge_;
    ConnectionConfig config_;
    bool connected_ = false;

    std::string executeViaBridge(const std::string& sql);
    QueryResult parseJSONResponse(const std::string& json, const std::wstring& sql);
    static std::wstring toWstring(const std::string& s);
    static std::string toUtf8(const std::wstring& wstr);
    static std::string quoteIdentifier(const std::wstring& name);
    static std::string quoteLiteral(const std::wstring& value);
    static std::wstring quoteIdentifierW(const std::wstring& name);
    static std::wstring quoteLiteralW(const std::wstring& value);
    std::string buildSelectSQL(const std::wstring& table, const std::wstring& schema,
                               int limit, int offset, const std::wstring& orderBy, bool ascending);
    void ensureConnected() const;
};

}