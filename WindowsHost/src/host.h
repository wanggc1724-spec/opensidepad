#pragma once
#include <winsock2.h>
#include <windows.h>

#include <atomic>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <set>
#include <string>
#include <thread>

#include "displays.h"
#include "protocol.h"

constexpr uint16_t kPort = 54321;

// Serves one display to one tablet at a time. A tablet that connects later takes over.
class Host {
public:
    // `onChange` runs on any thread whenever status() or pairingCode() may have changed.
    explicit Host(std::function<void()> onChange);
    ~Host();
    Host(const Host&) = delete;
    Host& operator=(const Host&) = delete;

    void start();  // Throws std::runtime_error when the port can't be used.

    // Apply to a running stream too.
    void setDisplay(const std::wstring& device);
    void setMegabits(int megabits);

    std::wstring status() const;
    std::string pairingCode() const;

    static std::vector<std::wstring> addresses();

private:
    struct Connection;

    void acceptLoop();
    void serve(SOCKET socket, bool isLocal);
    bool authenticate(SOCKET socket, bool isLocal);
    void receive(Connection& connection);
    void stream(Connection& connection);
    void streamDisplay(Connection& connection);
    void newPairingCode();
    void setStatus(std::wstring status);

    const std::function<void()> onChange_;
    mutable std::mutex mutex_;  // Guards the group below.
    std::wstring status_ = L"Waiting for a tablet";
    std::wstring display_;
    std::string code_;
    int failedCodes_ = 0;
    std::set<SOCKET> sockets_;
    SOCKET streaming_ = INVALID_SOCKET;
    int running_ = 0;

    Token token_{};
    std::atomic<int> megabits_ = 20;
    std::atomic<int> settingsVersion_ = 0;
    std::atomic<bool> stopping_ = false;
    std::mutex streamMutex_;  // Held by the one connection that streams.
    SOCKET listener_ = INVALID_SOCKET;
    std::thread acceptThread_;
    std::condition_variable idle_;
};
