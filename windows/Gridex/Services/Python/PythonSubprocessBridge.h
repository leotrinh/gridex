#pragma once
#include <windows.h>
#include <string>
#include <memory>
#include <mutex>
#include <deque>
#include <functional>
#include <thread>

namespace Gridex {

class PythonSubprocessBridge {
public:
    PythonSubprocessBridge();
    ~PythonSubprocessBridge();

    void launch(const std::wstring& pythonPath, const std::wstring& scriptPath);
    std::string sendCommand(const std::string& command, const std::string& id);
    void sendCommandAsync(const std::string& command, const std::string& id,
                          std::function<void(const std::string&)> callback);
    void terminate();
    bool isRunning() const;

private:
    void readerThread();
    std::string readResponse(const std::string& id, int timeoutMs);

    HANDLE hProcess_ = nullptr;
    HANDLE hStdIn_ = nullptr;
    HANDLE hStdOut_ = nullptr;
    HANDLE hStdErr_ = nullptr;
    HANDLE hReadEvent_ = nullptr;
    std::jthread readerThread_;
    std::mutex mutex_;
    std::condition_variable cv_;
    std::deque<std::pair<std::string, std::string>> pending_;
    bool running_ = false;
    std::string scriptPath_;
};

} // namespace Gridex
