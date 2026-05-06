#pragma once
#include "HDIParser.h"
#include "Models\ConnectionConfig.h"
#include "Models\TableRow.h"
#include <memory>
#include <string>
#include <vector>

namespace DBModels {
    class HANAAdapter;
}

namespace Gridex {

class HDIContainerManager {
public:
    HDIContainerManager(std::shared_ptr<DBModels::HANAAdapter> adapter);
    ~HDIContainerManager();

    void setCurrentContainer(const std::wstring& container);
    std::wstring getCurrentContainer() const;

    std::vector<HDIContainerInfo> listContainers();
    HDIContainerInfo getContainerInfo(const std::wstring& container);

    std::vector<HDIArtifact> listArtifacts(const std::wstring& container);

    void deployArtifact(const std::wstring& container, const std::wstring& name,
                       const std::wstring& content, HDIArtifactType type);
    void undeployArtifact(const std::wstring& container, const std::wstring& name);
    void redeployArtifact(const std::wstring& container, const std::wstring& name,
                          const std::wstring& content, HDIArtifactType type);

    bool validateContainer(const std::wstring& container);
    bool hasContainerAccess(const std::wstring& container);

private:
    std::shared_ptr<DBModels::HANAAdapter> adapter_;
    std::wstring currentContainer_;

    void ensureConnected() const;
    std::wstring buildArtifactSQL(const std::wstring& sql, const std::wstring& container);
    std::vector<HDIArtifact> parseArtifactRows(const std::vector<DBModels::TableRow>& rows, const std::wstring& container);
    void triggerHDIMake(const std::wstring& container);
    HDIArtifactType parseArtifactType(const std::wstring& typeStr);
    std::wstring artifactTypeCode(HDIArtifactType type);
    std::vector<HDIArtifact> listArtifactsFallback(const std::wstring& container);
    void deployViaHDIAPI(const std::wstring& container, const std::wstring& name,
                         const std::wstring& content, HDIArtifactType type);
};

} // namespace Gridex
