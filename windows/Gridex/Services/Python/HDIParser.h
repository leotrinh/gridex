#pragma once
#include <string>
#include <vector>
#include "Models\ConnectionConfig.h"
#include "Services\Python\VCAPParser.h"

namespace Gridex {

// HDI artifact types
enum class HDIArtifactType {
    Table,           // .hdbtables
    View,            // .hdbviews
    Procedure,       // .hdbprocedures
    TableFunction,   // .hdbti
    AnalyticPriv,    // .hdbanalyticpri
    Synonym,         // .hdbsynonym
    Sequence,        // .hdbsequence
    CalculatedView   // .hdbcalculationview
};

struct HDIArtifact {
    std::wstring name;
    HDIArtifactType type;
    std::wstring container;
    std::wstring status;  // DEPLOYED, MODIFIED, NEW, DELETED
    std::wstring createdBy;
    std::wstring modifiedAt;
};

struct HDIContainerInfo {
    std::wstring name;
    std::wstring schema;
    int artifactCount = 0;
    bool isActive = true;
};

class HDIParser {
public:
    // Parse VCAP_SERVICES JSON (SAP BTP format)
    static Gridex::HanaConnectionInfo parseVCAP(const std::wstring& json);

    // Parse custom Gridex HDI JSON format
    static Gridex::HanaConnectionInfo parseGridexFormat(const std::wstring& json);

    // Build ConnectionConfig from HDI parameters
    static DBModels::ConnectionConfig buildConfig(
        const std::wstring& host, uint16_t port,
        const std::wstring& user, const std::wstring& password,
        const std::wstring& container);

    // Validate container/artifact names
    static bool isValidContainerName(const std::wstring& name);
    static bool isValidArtifactName(const std::wstring& name);

    // Get artifact type from file extension
    static HDIArtifactType artifactTypeFromExtension(const std::wstring& ext);

    // Get file extension for artifact type
    static std::wstring extensionForType(HDIArtifactType type);
};

} // namespace Gridex
