#include "HDIContainerManager.h"
#include "Models\HANAAdapter.h"
#include <algorithm>

namespace Gridex {

HDIContainerManager::HDIContainerManager(std::shared_ptr<DBModels::HANAAdapter> adapter)
    : adapter_(std::move(adapter)) {}

HDIContainerManager::~HDIContainerManager() = default;

void HDIContainerManager::setCurrentContainer(const std::wstring& container) {
    currentContainer_ = container;
}

std::wstring HDIContainerManager::getCurrentContainer() const {
    return currentContainer_;
}

void HDIContainerManager::ensureConnected() const {
    if (!adapter_ || !adapter_->isConnected()) {
        throw std::runtime_error("Not connected to HANA database");
    }
}

std::vector<HDIContainerInfo> HDIContainerManager::listContainers() {
    ensureConnected();

    std::wstring sql = LR"(
        SELECT SCHEMA_NAME, CREATE_TIME, CURRENT_USER
        FROM INFORMATION_SCHEMA.SCHEMATA
        WHERE SCHEMA_NAME NOT LIKE 'SYS%'
        AND SCHEMA_NAME NOT LIKE '_SYS%'
        AND SCHEMA_NAME NOT LIKE 'SAP_%'
        ORDER BY SCHEMA_NAME
    )";

    DBModels::QueryResult result = adapter_->execute(sql);

    std::vector<HDIContainerInfo> containers;
    for (const auto& row : result.rows) {
        auto schemaIt = row.find(L"SCHEMA_NAME");
        if (schemaIt == row.end()) continue;

        std::wstring schemaName = schemaIt->second;
        if (DBModels::isNullCell(schemaName)) continue;

        int artifactCount = 0;
        std::wstring countSql = L"SELECT COUNT(*) FROM " + schemaName + L".ARTIFACTS";
        try {
            DBModels::QueryResult countResult = adapter_->execute(countSql);
            if (!countResult.rows.empty()) {
                auto countIt = countResult.rows[0].find(L"COUNT(*)");
                if (countIt != countResult.rows[0].end() && !DBModels::isNullCell(countIt->second)) {
                    try {
                        artifactCount = std::stoi(countIt->second);
                    } catch (...) {}
                }
            }
        } catch (...) {}

        HDIContainerInfo info;
        info.name = schemaName;
        info.schema = schemaName;
        info.artifactCount = artifactCount;
        info.isActive = true;
        containers.push_back(info);
    }

    return containers;
}

HDIContainerInfo HDIContainerManager::getContainerInfo(const std::wstring& container) {
    ensureConnected();

    HDIContainerInfo info;
    info.name = container;
    info.schema = container;

    std::wstring sql = L"SELECT SCHEMA_NAME, CREATE_TIME FROM INFORMATION_SCHEMA.SCHEMATA WHERE SCHEMA_NAME = '" + container + L"'";
    DBModels::QueryResult result = adapter_->execute(sql);

    if (result.rows.empty()) {
        throw std::runtime_error("HDI container '" + std::string(container.begin(), container.end()) + "' not found");
    }

    std::wstring countSql = L"SELECT COUNT(*) FROM " + container + L".ARTIFACTS";
    try {
        DBModels::QueryResult countResult = adapter_->execute(countSql);
        if (!countResult.rows.empty()) {
            auto countIt = countResult.rows[0].find(L"COUNT(*)");
            if (countIt != countResult.rows[0].end() && !DBModels::isNullCell(countIt->second)) {
                try {
                    info.artifactCount = std::stoi(countIt->second);
                } catch (...) {}
            }
        }
    } catch (...) {
        info.artifactCount = 0;
    }

    return info;
}

std::vector<HDIArtifact> HDIContainerManager::listArtifacts(const std::wstring& container) {
    ensureConnected();

    std::wstring sql = LR"(
        SELECT ARTIFACT_NAME, ARTIFACT_TYPE, CREATE_TIME, MODIFY_TIME, CREATED_BY, ARTIFACT_VERSION, STATUS
        FROM )" + container + LR"(.ARTIFACTS
        ORDER BY ARTIFACT_NAME
    )";

    try {
        DBModels::QueryResult result = adapter_->execute(sql);
        return parseArtifactRows(result.rows, container);
    } catch (...) {
        return listArtifactsFallback(container);
    }
}

std::vector<HDIArtifact> HDIContainerManager::listArtifactsFallback(const std::wstring& container) {
    std::wstring sql = LR"(
        SELECT ARTIFACT_NAME, ARTIFACT_TYPE, CREATE_TIMESTAMP, MODIFY_TIMESTAMP, CREATED_BY, VERSION, STATUS
        FROM SYS.M_HDI_ARTIFACTS
        WHERE SCHEMA_NAME = ?
        ORDER BY ARTIFACT_NAME
    )";

    DBModels::QueryResult result = adapter_->execute(sql);
    return parseArtifactRows(result.rows, container);
}

std::vector<HDIArtifact> HDIContainerManager::parseArtifactRows(
    const std::vector<DBModels::TableRow>& rows,
    const std::wstring& container) {

    std::vector<HDIArtifact> artifacts;

    for (const auto& row : rows) {
        auto nameIt = row.find(L"ARTIFACT_NAME");
        auto typeIt = row.find(L"ARTIFACT_TYPE");
        auto statusIt = row.find(L"STATUS");
        auto createdByIt = row.find(L"CREATED_BY");
        auto modifyTimeIt = row.find(L"MODIFY_TIME");

        if (nameIt == row.end()) continue;

        HDIArtifact artifact;
        artifact.name = nameIt->second;
        if (DBModels::isNullCell(artifact.name)) continue;
        artifact.container = container;

        if (typeIt != row.end() && !DBModels::isNullCell(typeIt->second)) {
            artifact.type = parseArtifactType(typeIt->second);
        }

        if (statusIt != row.end()) {
            artifact.status = DBModels::isNullCell(statusIt->second) ? L"DEPLOYED" : statusIt->second;
        } else {
            artifact.status = L"DEPLOYED";
        }

        if (createdByIt != row.end() && !DBModels::isNullCell(createdByIt->second)) {
            artifact.createdBy = createdByIt->second;
        }
        if (modifyTimeIt != row.end() && !DBModels::isNullCell(modifyTimeIt->second)) {
            artifact.modifiedAt = modifyTimeIt->second;
        }

        artifacts.push_back(artifact);
    }

    return artifacts;
}

HDIArtifactType HDIContainerManager::parseArtifactType(const std::wstring& typeStr) {
    std::wstring normalized = typeStr;
    std::transform(normalized.begin(), normalized.end(), normalized.begin(), ::towupper);
    normalized.erase(std::remove_if(normalized.begin(), normalized.end(), ::iswspace), normalized.end());

    if (normalized == L"TABLE" || normalized == L".HDBTABLES") return HDIArtifactType::Table;
    if (normalized == L"VIEW" || normalized == L".HDBVIEWS") return HDIArtifactType::View;
    if (normalized == L"PROCEDURE" || normalized == L".HDBPROCEDURES") return HDIArtifactType::Procedure;
    if (normalized == L"TABLEFUNCTION" || normalized == L".HDBTI") return HDIArtifactType::TableFunction;
    if (normalized == L"ANALYTICPRIVILEGE" || normalized == L".HDBANALYTICPRI") return HDIArtifactType::AnalyticPriv;
    if (normalized == L"SYNONYM" || normalized == L".HDBSYNONYM") return HDIArtifactType::Synonym;
    if (normalized == L"SEQUENCE" || normalized == L".HDBSEQUENCE") return HDIArtifactType::Sequence;
    if (normalized == L"CALCULATIONVIEW" || normalized == L".HDBCALCULATIONVIEW") return HDIArtifactType::CalculatedView;

    return HDIArtifactType::Table;
}

std::wstring HDIContainerManager::buildArtifactSQL(const std::wstring& sql, const std::wstring& container) {
    return sql;
}

void HDIContainerManager::deployArtifact(const std::wstring& container, const std::wstring& name,
                                        const std::wstring& content, HDIArtifactType type) {
    ensureConnected();

    if (!HDIParser::isValidArtifactName(name)) {
        throw std::runtime_error("Invalid artifact name: " + std::string(name.begin(), name.end()));
    }

    std::wstring ext = HDIParser::extensionForType(type);
    std::wstring artifactName = name;
    if (name.length() <= ext.length() || name.substr(name.length() - ext.length()) != ext) {
        artifactName = name + ext;
    }

    std::wstring insertSql = LR"(
        INSERT INTO )" + container + LR"(.ARTIFACTS
        (ARTIFACT_NAME, ARTIFACT_TYPE, ARTIFACT_CONTENT, CREATE_TIME, STATUS)
        VALUES (')" + artifactName + LR"(', ')" + artifactTypeCode(type) + LR"(', ')" + content + LR"(', CURRENT_TIMESTAMP, 'NEW')
    )";

    try {
        DBModels::QueryResult result = adapter_->execute(insertSql);
        (void)result;
    } catch (...) {
        deployViaHDIAPI(container, artifactName, content, type);
    }

    triggerHDIMake(container);
}

void HDIContainerManager::deployViaHDIAPI(const std::wstring& container, const std::wstring& name,
                                          const std::wstring& content, HDIArtifactType type) {
    std::wstring deployProc = container + L".hdi_artifacts=>deploy";

    std::wstring sql = L"CALL " + deployProc + L" ('" + name + L"', '" + artifactTypeCode(type) + L"', '" + content + L"')";

    DBModels::QueryResult result = adapter_->execute(sql);
    (void)result;
}

void HDIContainerManager::undeployArtifact(const std::wstring& container, const std::wstring& name) {
    ensureConnected();

    std::wstring existsSql = L"SELECT ARTIFACT_NAME FROM " + container + L".ARTIFACTS WHERE ARTIFACT_NAME = '" + name + L"'";
    DBModels::QueryResult result = adapter_->execute(existsSql);

    if (result.rows.empty()) {
        throw std::runtime_error("Artifact '" + std::string(name.begin(), name.end()) + "' not found");
    }

    std::wstring deleteSql = LR"(
        UPDATE )" + container + LR"(.ARTIFACTS
        SET STATUS = 'DELETED', MODIFY_TIME = CURRENT_TIMESTAMP
        WHERE ARTIFACT_NAME = ')" + name + LR"('
    )";

    adapter_->execute(deleteSql);
    triggerHDIMake(container);
}

void HDIContainerManager::redeployArtifact(const std::wstring& container, const std::wstring& name,
                                          const std::wstring& content, HDIArtifactType type) {
    ensureConnected();

    std::wstring ext = HDIParser::extensionForType(type);

    std::wstring existsSql = LR"(
        SELECT ARTIFACT_NAME FROM )" + container + LR"(.ARTIFACTS
        WHERE ARTIFACT_NAME = ')" + name + LR"(' OR ARTIFACT_NAME = ')" + name + ext + LR"('
    )";

    DBModels::QueryResult result = adapter_->execute(existsSql);

    if (result.rows.empty()) {
        deployArtifact(container, name, content, type);
    } else {
        auto nameIt = result.rows[0].find(L"ARTIFACT_NAME");
        if (nameIt == result.rows[0].end()) return;
        std::wstring actualName = nameIt->second;

        std::wstring updateSql = LR"(
            UPDATE )" + container + LR"(.ARTIFACTS
            SET ARTIFACT_CONTENT = ')" + content + LR"(', MODIFY_TIME = CURRENT_TIMESTAMP, STATUS = 'MODIFIED'
            WHERE ARTIFACT_NAME = ')" + actualName + LR"('
        )";

        adapter_->execute(updateSql);
        triggerHDIMake(container);
    }
}

bool HDIContainerManager::validateContainer(const std::wstring& container) {
    ensureConnected();

    std::wstring sql = L"SELECT SCHEMA_NAME FROM INFORMATION_SCHEMA.SCHEMATA WHERE SCHEMA_NAME = '" + container + L"'";
    DBModels::QueryResult result = adapter_->execute(sql);

    return !result.rows.empty();
}

bool HDIContainerManager::hasContainerAccess(const std::wstring& container) {
    ensureConnected();

    std::wstring sql = L"SELECT 1 FROM " + container + L".ARTIFACTS FETCH ROW ONLY";

    try {
        DBModels::QueryResult result = adapter_->execute(sql);
        return result.success;
    } catch (...) {
        return false;
    }
}

void HDIContainerManager::triggerHDIMake(const std::wstring& container) {
    std::wstring sql = L"CALL SYS.HDI_MAKE ('" + container + L"', 'DEFAULT')";

    try {
        DBModels::QueryResult result = adapter_->execute(sql);
        (void)result;
    } catch (...) {}
}

std::wstring HDIContainerManager::artifactTypeCode(HDIArtifactType type) {
    switch (type) {
        case HDIArtifactType::Table: return L"TABLE";
        case HDIArtifactType::View: return L"VIEW";
        case HDIArtifactType::Procedure: return L"PROCEDURE";
        case HDIArtifactType::TableFunction: return L"TABLE FUNCTION";
        case HDIArtifactType::AnalyticPriv: return L"ANALYTIC PRIVILEGE";
        case HDIArtifactType::Synonym: return L"SYNONYM";
        case HDIArtifactType::Sequence: return L"SEQUENCE";
        case HDIArtifactType::CalculatedView: return L"CALCULATION VIEW";
        default: return L"TABLE";
    }
}

} // namespace Gridex
