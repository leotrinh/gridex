#include "VCAPParser.h"
#include <algorithm>

namespace Gridex {

namespace {

constexpr wchar_t HANA_SERVICE_TAG[] = L"hana";
constexpr wchar_t XS_ENGINE_TAG[] = L"xsuaa";

std::wstring trim(const std::wstring& str) {
    auto start = std::find_if(str.begin(), str.end(), [](wchar_t c) { return !iswspace(c); });
    auto end = std::find_if(str.rbegin(), str.rend(), [](wchar_t c) { return !iswspace(c); }).base();
    return (start < end) ? std::wstring(start, end) : std::wstring();
}

std::string toLower(const std::string& str) {
    std::string result = str;
    std::transform(result.begin(), result.end(), result.begin(), ::tolower);
    return result;
}

} // anonymous namespace

HanaConnectionInfo VCAPParser::parseVCAPServices(const std::wstring& json) {
    HanaConnectionInfo info;
    info.port = 30013; // Default HANA port

    // Simplified JSON parsing without external dependencies
    // Expected format: {"VCAP_SERVICES": {"hana":[{"credentials":{"host":"...","port":...,"user":"...","password":"...","database":"..."}}]}}

    std::wstring vcap = json;

    // Find "hana" section
    size_t hanaPos = vcap.find(L"\"hana\"");
    if (hanaPos == std::wstring::npos) {
        // Try alternative format with "S/4HANA" or other hana-like tags
        hanaPos = vcap.find(L"\"s4hana\"");
    }

    if (hanaPos == std::wstring::npos) {
        return info;
    }

    // Find credentials object within hana section
    size_t credPos = vcap.find(L"\"credentials\"", hanaPos);
    if (credPos == std::wstring::npos) {
        return info;
    }

    // Helper to extract string value for a key
    auto extractString = [](const std::wstring& text, const wchar_t* key) -> std::wstring {
        std::wstring keyStr = L"\"" + std::wstring(key) + L"\"";
        size_t keyPos = text.find(keyStr);
        if (keyPos == std::wstring::npos) return L"";

        size_t colonPos = text.find(L":", keyPos);
        if (colonPos == std::wstring::npos) return L"";

        size_t valueStart = colonPos + 1;
        while (valueStart < text.size() && iswspace(text[valueStart])) valueStart++;

        if (valueStart >= text.size()) return L"";

        // String value - find quotes
        if (text[valueStart] == L'"') {
            size_t valueEnd = text.find(L'"', valueStart + 1);
            if (valueEnd == std::wstring::npos) return L"";
            return text.substr(valueStart + 1, valueEnd - valueStart - 1);
        }

        return L"";
    };

    // Helper to extract integer value for a key
    auto extractInt = [](const std::wstring& text, const wchar_t* key, uint16_t defaultVal) -> uint16_t {
        std::wstring keyStr = L"\"" + std::wstring(key) + L"\"";
        size_t keyPos = text.find(keyStr);
        if (keyPos == std::wstring::npos) return defaultVal;

        size_t colonPos = text.find(L":", keyPos);
        if (colonPos == std::wstring::npos) return defaultVal;

        size_t valueStart = colonPos + 1;
        while (valueStart < text.size() && iswspace(text[valueStart])) valueStart++;

        size_t valueEnd = valueStart;
        while (valueEnd < text.size() && iswdigit(text[valueEnd])) valueEnd++;

        if (valueEnd > valueStart) {
            try {
                return static_cast<uint16_t>(std::stoi(text.substr(valueStart, valueEnd - valueStart)));
            } catch (...) {
                return defaultVal;
            }
        }
        return defaultVal;
    };

    // Extract HANA connection parameters
    info.host = extractString(vcap, L"host");
    info.port = extractInt(vcap, L"port", 30013);
    info.user = extractString(vcap, L"user");
    info.password = extractString(vcap, L"password");
    info.database = extractString(vcap, L"database");

    return info;
}

HanaConnectionInfo VCAPParser::parseGridexFormat(const std::wstring& json) {
    HanaConnectionInfo info;
    info.port = 30013;

    // Gridex format: {"host":"...","port":...,"user":"...","password":"...","database":"..."}
    // or nested: {"hana":{"host":"...","port":...,"user":"...","password":"...","database":"..."}}

    std::wstring text = json;

    auto extractString = [](const std::wstring& text, const wchar_t* key) -> std::wstring {
        std::wstring keyStr = L"\"" + std::wstring(key) + L"\"";
        size_t keyPos = text.find(keyStr);
        if (keyPos == std::wstring::npos) return L"";

        size_t colonPos = text.find(L":", keyPos);
        if (colonPos == std::wstring::npos) return L"";

        size_t valueStart = colonPos + 1;
        while (valueStart < text.size() && iswspace(text[valueStart])) valueStart++;

        if (valueStart >= text.size()) return L"";

        if (text[valueStart] == L'"') {
            size_t valueEnd = text.find(L'"', valueStart + 1);
            if (valueEnd == std::wstring::npos) return L"";
            return text.substr(valueStart + 1, valueEnd - valueStart - 1);
        }

        return L"";
    };

    auto extractInt = [](const std::wstring& text, const wchar_t* key, uint16_t defaultVal) -> uint16_t {
        std::wstring keyStr = L"\"" + std::wstring(key) + L"\"";
        size_t keyPos = text.find(keyStr);
        if (keyPos == std::wstring::npos) return defaultVal;

        size_t colonPos = text.find(L":", keyPos);
        if (colonPos == std::wstring::npos) return defaultVal;

        size_t valueStart = colonPos + 1;
        while (valueStart < text.size() && iswspace(text[valueStart])) valueStart++;

        size_t valueEnd = valueStart;
        while (valueEnd < text.size() && iswdigit(text[valueEnd])) valueEnd++;

        if (valueEnd > valueStart) {
            try {
                return static_cast<uint16_t>(std::stoi(text.substr(valueStart, valueEnd - valueStart)));
            } catch (...) {
                return defaultVal;
            }
        }
        return defaultVal;
    };

    // Check if nested in "hana" object first
    size_t hanaPos = text.find(L"\"hana\"");
    if (hanaPos != std::wstring::npos) {
        size_t bracePos = text.find(L"{", hanaPos);
        if (bracePos != std::wstring::npos) {
            // Extract just the hana object portion
            int depth = 0;
            size_t endPos = bracePos;
            for (size_t i = bracePos; i < text.size(); i++) {
                if (text[i] == L'{') depth++;
                else if (text[i] == L'}') {
                    depth--;
                    if (depth == 0) {
                        endPos = i + 1;
                        break;
                    }
                }
            }
            text = text.substr(bracePos, endPos - bracePos);
        }
    }

    info.host = extractString(text, L"host");
    info.port = extractInt(text, L"port", 30013);
    info.user = extractString(text, L"user");
    info.password = extractString(text, L"password");
    info.database = extractString(text, L"database");

    return info;
}

DBModels::ConnectionConfig VCAPParser::toConnectionConfig(
    const HanaConnectionInfo& info,
    const std::wstring& name) {

    DBModels::ConnectionConfig config;
    config.name = name;
    config.databaseType = DBModels::DatabaseType::HANA;
    config.host = info.host;
    config.port = info.port;
    config.username = info.user;
    config.database = info.database;
    // Password should be set separately via DPAPI encryption
    config.sslEnabled = true; // HANA requires SSL by default

    return config;
}

} // namespace Gridex
