#include "HDIParser.h"
#include <regex>
#include <sstream>
#include <algorithm>

namespace Gridex {

static std::wstring getJsonString(const std::wstring& json, const wchar_t* fieldName) {
    std::wstring pattern = L"\"";
    pattern += fieldName;
    pattern += L"\":?\\s*\"?([^\"]*)\"?\\s*[,}]";
    std::wregex re(pattern);
    std::wsmatch match;
    if (std::regex_search(json, match, re)) {
        return match[1].str();
    }
    return L"";
}

static uint16_t getJsonInt(const std::wstring& json, const wchar_t* fieldName) {
    std::wstring pattern = L"\"";
    pattern += fieldName;
    pattern += L"\":?\\s*(\\d+)\\s*[,}]";
    std::wregex re(pattern);
    std::wsmatch match;
    if (std::regex_search(json, match, re)) {
        try {
            return static_cast<uint16_t>(std::stoi(match[1].str()));
        } catch (...) {}
    }
    return 0;
}

Gridex::HanaConnectionInfo HDIParser::parseVCAP(const std::wstring& json) {
    Gridex::HanaConnectionInfo info;

    size_t hanaStart = json.find(L"\"hana\"");
    if (hanaStart == std::wstring::npos) {
        hanaStart = json.find(L"\"enterprise-hana\"");
    }
    if (hanaStart == std::wstring::npos) {
        return info;
    }

    size_t credStart = json.find(L"\"credentials\"", hanaStart);
    if (credStart == std::wstring::npos) {
        return info;
    }

    std::wstring credsJson = json.substr(credStart, 500);

    info.host = getJsonString(credsJson, L"host");
    info.port = getJsonInt(credsJson, L"port");
    info.user = getJsonString(credsJson, L"user");
    if (info.user.empty()) {
        info.user = getJsonString(credsJson, L"username");
    }
    info.password = getJsonString(credsJson, L"password");
    info.database = getJsonString(credsJson, L"container");

    if (info.database.empty()) {
        size_t bindingsStart = credsJson.find(L"\"hdibindings\"");
        if (bindingsStart != std::wstring::npos) {
            std::wstring bindingsJson = credsJson.substr(bindingsStart, 300);
            info.user = getJsonString(bindingsJson, L"user");
            if (info.user.empty()) {
                info.user = getJsonString(bindingsJson, L"username");
            }
            info.password = getJsonString(bindingsJson, L"password");
            info.database = getJsonString(credsJson, L"container");
        }
    }

    return info;
}

Gridex::HanaConnectionInfo HDIParser::parseGridexFormat(const std::wstring& json) {
    Gridex::HanaConnectionInfo info;

    info.host = getJsonString(json, L"host");
    info.port = getJsonInt(json, L"port");
    info.user = getJsonString(json, L"user");
    if (info.user.empty()) {
        info.user = getJsonString(json, L"username");
    }
    info.password = getJsonString(json, L"password");
    info.database = getJsonString(json, L"container");
    if (info.database.empty()) {
        info.database = getJsonString(json, L"hdiContainerName");
    }
    if (info.database.empty()) {
        info.database = getJsonString(json, L"schema");
    }

    return info;
}

DBModels::ConnectionConfig HDIParser::buildConfig(
    const std::wstring& host, uint16_t port,
    const std::wstring& user, const std::wstring& password,
    const std::wstring& container) {

    DBModels::ConnectionConfig config;
    config.name = container;
    config.databaseType = DBModels::DatabaseType::HANA;
    config.host = host;
    config.port = port;
    config.username = user;
    config.password = password;
    config.database = container;

    return config;
}

bool HDIParser::isValidContainerName(const std::wstring& name) {
    if (name.empty() || name.length() > 127) {
        return false;
    }

    std::wregex re(L"^[A-Za-z_][A-Za-z0-9_]{0,126}$");
    return std::regex_match(name, re);
}

bool HDIParser::isValidArtifactName(const std::wstring& name) {
    if (name.empty() || name.length() > 127) {
        return false;
    }

    std::wregex re(L"^[A-Za-z_][A-Za-z0-9_]{0,123}(::[A-Za-z_][A-Za-z0-9_]{0,123})?$");
    return std::regex_match(name, re);
}

HDIArtifactType HDIParser::artifactTypeFromExtension(const std::wstring& ext) {
    std::wstring normalized = ext;
    if (!normalized.empty() && normalized[0] != L'.') {
        normalized = L"." + normalized;
    }

    std::transform(normalized.begin(), normalized.end(), normalized.begin(), ::towlower);

    if (normalized == L".hdbtables") return HDIArtifactType::Table;
    if (normalized == L".hdbviews") return HDIArtifactType::View;
    if (normalized == L".hdbprocedures") return HDIArtifactType::Procedure;
    if (normalized == L".hdbti") return HDIArtifactType::TableFunction;
    if (normalized == L".hdbanalyticpri") return HDIArtifactType::AnalyticPriv;
    if (normalized == L".hdbsynonym") return HDIArtifactType::Synonym;
    if (normalized == L".hdbsequence") return HDIArtifactType::Sequence;
    if (normalized == L".hdbcalculationview") return HDIArtifactType::CalculatedView;

    return HDIArtifactType::Table;
}

std::wstring HDIParser::extensionForType(HDIArtifactType type) {
    switch (type) {
        case HDIArtifactType::Table: return L".hdbtables";
        case HDIArtifactType::View: return L".hdbviews";
        case HDIArtifactType::Procedure: return L".hdbprocedures";
        case HDIArtifactType::TableFunction: return L".hdbti";
        case HDIArtifactType::AnalyticPriv: return L".hdbanalyticpri";
        case HDIArtifactType::Synonym: return L".hdbsynonym";
        case HDIArtifactType::Sequence: return L".hdbsequence";
        case HDIArtifactType::CalculatedView: return L".hdbcalculationview";
        default: return L".hdbtables";
    }
}

} // namespace Gridex
