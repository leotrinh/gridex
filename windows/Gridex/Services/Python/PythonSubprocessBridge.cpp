#include "PythonSubprocessBridge.h"
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <chrono>
#include <thread>

namespace Gridex {

namespace {

constexpr int DEFAULT_TIMEOUT_MS = 30000;
constexpr DWORD BUFFER_SIZE = 4096;

bool isProcessRunning(HANDLE hProcess) {
    if (hProcess == nullptr) return false;
    DWORD exitCode = 0;
    return GetExitCodeProcess(hProcess, &exitCode) && exitCode == STILL_ACTIVE;
}

} // anonymous namespace

PythonSubprocessBridge::PythonSubprocessBridge() = default;

PythonSubprocessBridge::~PythonSubprocessBridge() {
    terminate();
}

void PythonSubprocessBridge::launch(const std::wstring& pythonPath, const std::wstring& scriptPath) {
    terminate();

    // Convert wstring to UTF-8 string for storage
    auto toUtf8String = [](const std::wstring& wstr) -> std::string {
        if (wstr.empty()) return {};
        int size = WideCharToMultiByte(CP_UTF8, 0, wstr.c_str(),
            static_cast<int>(wstr.size()), nullptr, 0, nullptr, nullptr);
        std::string result(size, '\0');
        WideCharToMultiByte(CP_UTF8, 0, wstr.c_str(),
            static_cast<int>(wstr.size()), &result[0], size, nullptr, nullptr);
        return result;
    };

    scriptPath_ = toUtf8String(scriptPath);

    // Try primary python path, then fallback to py -3 launcher
    std::wstring command;
    if (!pythonPath.empty()) {
        command = L"\"" + pythonPath + L"\" \"" + scriptPath + L"\"";
    } else {
        command = L"py -3 \"" + scriptPath + L"\"";
    }

    // Setup security attributes for inheritable handles
    SECURITY_ATTRIBUTES sa = {};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;

    // Create pipes for stdin/stdout
    HANDLE hStdInRd = nullptr;
    HANDLE hStdInWr = nullptr;
    HANDLE hStdOutRd = nullptr;
    HANDLE hStdOutWr = nullptr;
    HANDLE hStdErrRd = nullptr;
    HANDLE hStdErrWr = nullptr;

    if (!CreatePipe(&hStdInRd, &hStdInWr, &sa, 0) ||
        !CreatePipe(&hStdOutRd, &hStdOutWr, &sa, 0) ||
        !CreatePipe(&hStdErrRd, &hStdErrWr, &sa, 0)) {
        throw std::runtime_error("Failed to create pipes");
    }

    // Ensure read handles are not inherited
    SetHandleInformation(hStdInRd, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(hStdOutRd, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(hStdErrRd, HANDLE_FLAG_INHERIT, 0);

    // Setup startup info
    STARTUPINFOW si = {};
    si.cb = sizeof(si);
    si.hStdInput = hStdInRd;
    si.hStdOutput = hStdOutWr;
    si.hStdError = hStdErrWr;
    si.dwFlags = STARTF_USESTDHANDLES;

    // Create the process
    PROCESS_INFORMATION pi = {};
    if (!CreateProcessW(
            nullptr,
            command.data(),
            nullptr,
            nullptr,
            TRUE,
            CREATE_NO_WINDOW | CREATE_DEFAULT_ERROR_MODE,
            nullptr,
            nullptr,
            &si,
            &pi)) {
        CloseHandle(hStdInRd); CloseHandle(hStdInWr);
        CloseHandle(hStdOutRd); CloseHandle(hStdOutWr);
        CloseHandle(hStdErrRd); CloseHandle(hStdErrWr);
        throw std::runtime_error("Failed to start Python process");
    }

    // Store handles
    hProcess_ = pi.hProcess;
    hStdIn_ = hStdInWr;
    hStdOut_ = hStdOutRd;
    hStdErr_ = hStdErrRd;

    // Close unused read end of stdin and write end of stdout
    CloseHandle(hStdInRd);
    CloseHandle(hStdOutWr);
    CloseHandle(hStdErrWr);

    // Create event for reader thread signaling
    hReadEvent_ = CreateEventW(nullptr, FALSE, FALSE, nullptr);

    running_ = true;

    // Start reader thread
    readerThread_ = std::jthread([this]() { readerThread(); });
}

std::string PythonSubprocessBridge::sendCommand(const std::string& command, const std::string& id) {
    return readResponse(id, DEFAULT_TIMEOUT_MS);
}

void PythonSubprocessBridge::sendCommandAsync(
    const std::string& command,
    const std::string& id,
    std::function<void(const std::string&)> callback) {

    // Dispatch callback asynchronously
    std::thread([this, command, id, callback]() {
        try {
            std::string response = readResponse(id, DEFAULT_TIMEOUT_MS);
            callback(response);
        } catch (const std::exception& e) {
            callback(R"({"status":"error","message":")" + std::string(e.what()) + R"("})");
        }
    }).detach();
}

void PythonSubprocessBridge::terminate() {
    running_ = false;

    if (readerThread_.joinable()) {
        readerThread_.request_stop();
        cv_.notify_all();
        readerThread_.join();
    }

    if (hProcess_ != nullptr) {
        TerminateProcess(hProcess_, 1);
        CloseHandle(hProcess_);
        hProcess_ = nullptr;
    }

    if (hStdIn_ != nullptr) {
        CloseHandle(hStdIn_);
        hStdIn_ = nullptr;
    }

    if (hStdOut_ != nullptr) {
        CloseHandle(hStdOut_);
        hStdOut_ = nullptr;
    }

    if (hStdErr_ != nullptr) {
        CloseHandle(hStdErr_);
        hStdErr_ = nullptr;
    }

    if (hReadEvent_ != nullptr) {
        CloseHandle(hReadEvent_);
        hReadEvent_ = nullptr;
    }
}

bool PythonSubprocessBridge::isRunning() const {
    return running_ && isProcessRunning(hProcess_);
}

void PythonSubprocessBridge::readerThread() {
    char buffer[BUFFER_SIZE];
    DWORD bytesRead = 0;
    std::string lineBuffer;

    while (running_ && isProcessRunning(hProcess_)) {
        // Wait for data available or stop signal
        HANDLE handles[2] = { hStdOut_, hReadEvent_ };
        DWORD waitResult = WaitForMultipleObjects(2, handles, FALSE, 100);

        if (waitResult == WAIT_TIMEOUT) {
            continue;
        }

        if (waitResult == WAIT_OBJECT_0 + 1) {
            // Stop event signaled
            break;
        }

        // Read available data
        while (ReadFile(hStdOut_, buffer, BUFFER_SIZE - 1, &bytesRead, NULL) && bytesRead > 0) {
            buffer[bytesRead] = '\0';
            lineBuffer += buffer;

            // Process complete lines (NDJSON)
            size_t pos = 0;
            while ((pos = lineBuffer.find('\n')) != std::string::npos) {
                std::string line = lineBuffer.substr(0, pos);
                lineBuffer.erase(0, pos + 1);

                // Remove carriage return if present
                if (!line.empty() && line.back() == '\r') {
                    line.pop_back();
                }

                if (line.empty()) continue;

                // Extract id from response to match with pending request
                // Format: {"status":"...", "id":"...", ...}
                size_t idPos = line.find(R"("id":")");
                if (idPos != std::string::npos) {
                    idPos += 5;
                    size_t idEnd = line.find('"', idPos);
                    if (idEnd != std::string::npos) {
                        std::string respId = line.substr(idPos, idEnd - idPos);

                        std::lock_guard<std::mutex> lock(mutex_);
                        pending_.push_back({respId, line});
                        cv_.notify_one();
                    }
                }
            }
        }

        // Check if process ended
        if (!isProcessRunning(hProcess_)) {
            running_ = false;
            break;
        }
    }

    cv_.notify_all();
}

std::string PythonSubprocessBridge::readResponse(const std::string& id, int timeoutMs) {
    auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);

    std::unique_lock<std::mutex> lock(mutex_);

    while (true) {
        // Check pending queue for matching id
        for (auto it = pending_.begin(); it != pending_.end(); ++it) {
            if (it->first == id) {
                std::string response = it->second;
                pending_.erase(it);
                return response;
            }
        }

        // Check if process is still running
        if (!isProcessRunning(hProcess_)) {
            running_ = false;
            throw std::runtime_error("Python process terminated");
        }

        // Wait with timeout
        auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(
            deadline - std::chrono::steady_clock::now()).count();

        if (remaining <= 0) {
            throw std::runtime_error("Command timeout");
        }

        cv_.wait_for(lock, std::chrono::milliseconds(remaining),
            [this, &id]() {
                for (const auto& p : pending_) {
                    if (p.first == id) return true;
                }
                return !running_;
            });
    }
}

} // namespace Gridex
