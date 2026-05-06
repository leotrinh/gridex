#pragma once
#include <string>
#include "Models\ConnectionConfig.h"

namespace Gridex {

struct HanaConnectionInfo {
    std::wstring host;
    uint16_t port = 30013;
    std::wstring user;
    std::wstring password;
    std::wstring database;  // HDI container name
};

class VCAPParser {
public:
    // Parse VCAP_SERVICES format from SAP BTP
    static HanaConnectionInfo parseVCAPServices(const std::wstring& json);

    // Parse custom Gridex JSON format
    static HanaConnectionInfo parseGridexFormat(const std::wstring& json);

    // Convert HanaConnectionInfo to ConnectionConfig
    static DBModels::ConnectionConfig toConnectionConfig(
        const HanaConnectionInfo& info,
        const std::wstring& name);
};

} // namespace Gridex
