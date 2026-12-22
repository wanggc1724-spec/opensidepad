#include "host.h"

#include <ws2tcpip.h>
#include <bcrypt.h>
#include <iphlpapi.h>

#include <algorithm>
#include <chrono>
#include <deque>
#include <stdexcept>

#include "capture.h"
#include "encoder.h"
#include "touch.h"

using Clock = std::chrono::steady_clock;

namespace {
constexpr wchar_t kRegistryKey[] = L"Software\\OpenSidePad";
constexpr int kFps = 60;
constexpr int kMaxFailedCodes = 5;
constexpr auto kCongestion = std::chrono::milliseconds(80);  // Same limit as the Mac host.

void randomBytes(std::span<uint8_t> out) {
    if (BCryptGenRandom(nullptr, out.data(), ULONG(out.size()), BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) std::abort();
}

// The secret a paired tablet proves it knows. Kept in the user's own registry hive.
Token loadToken() {
    Token token{};
    DWORD size = DWORD(token.size());
    if (RegGetValueW(HKEY_CURRENT_USER, kRegistryKey, L"Token", RRF_RT_REG_BINARY, nullptr, token.data(), &size) == ERROR_SUCCESS &&
        size == token.size()) return token;
    randomBytes(token);
    RegSetKeyValueW(HKEY_CURRENT_USER, kRegistryKey, L"Token", REG_BINARY, token.data(), DWORD(token.size()));
    return token;
}

std::string computerName() {
    char name[64]{};
    return gethostname(name, sizeof(name) - 1) == 0 ? name : "";
}

bool sendAll(SOCKET socket, std::span<const uint8_t> bytes) {
    while (!bytes.empty()) {
        const int sent = send(socket, reinterpret_cast<const char*>(bytes.data()), int(bytes.size()), 0);
        if (sent <= 0) return false;
        bytes = bytes.subspan(size_t(sent));
    }
    return true;
}

bool readExactly(SOCKET socket, std::span<uint8_t> bytes) {
    return recv(socket, reinterpret_cast<char*>(bytes.data()), int(bytes.size()), MSG_WAITALL) == int(bytes.size());
}

uint64_t nowNs() { return uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now().time_since_epoch()).count()); }
}  // namespace

struct Host::Connection {
    SOCKET socket;
    std::atomic<bool> open = true;
    std::atomic<bool> keyframeWanted = true;
    bool avcOnly = false;  // Settled before the stream starts.
    Size limit;

    std::mutex sendMutex;
    bool send(std::span<const uint8_t> bytes) {
        std::lock_guard lock(sendMutex);
        if (!sendAll(socket, bytes)) open = false;
        return open;
    }

    std::mutex stateMutex;  // Guards the group below.
    std::deque<uint64_t> unacknowledged;
    bool acknowledges = false;
    RECT bounds{};

    bool congested() {
        std::lock_guard lock(stateMutex);
        if (!acknowledges || unacknowledged.empty()) return false;
        return nowNs() - unacknowledged.front() > uint64_t(std::chrono::nanoseconds(kCongestion).count());
    }
};

Host::Host(std::function<void()> onChange) : onChange_(std::move(onChange)), token_(loadToken()) { newPairingCode(); }

Host::~Host() {
    stopping_ = true;
    if (listener_ != INVALID_SOCKET) closesocket(listener_);
    if (acceptThread_.joinable()) acceptThread_.join();
    std::unique_lock lock(mutex_);
    for (const SOCKET socket : sockets_) shutdown(socket, SD_BOTH);
    idle_.wait(lock, [&] { return running_ == 0; });
}

void Host::start() {
    listener_ = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    const BOOL yes = TRUE;
    setsockopt(listener_, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&yes), sizeof(yes));
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_port = htons(kPort);
    if (bind(listener_, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 || listen(listener_, 4) != 0) {
        throw std::runtime_error("Port 54321 is in use. Is OpenSidePad already running?");
    }
    acceptThread_ = std::thread([this] { acceptLoop(); });
}

void Host::setDisplay(const std::wstring& device) {
    { std::lock_guard lock(mutex_); display_ = device; }
    ++settingsVersion_;
}

void Host::setMegabits(int megabits) {
    megabits_ = megabits;
    ++settingsVersion_;
}

std::wstring Host::status() const { std::lock_guard lock(mutex_); return status_; }
std::string Host::pairingCode() const { std::lock_guard lock(mutex_); return code_; }

void Host::setStatus(std::wstring status) {
    { std::lock_guard lock(mutex_); status_ = std::move(status); }
    onChange_();
}

void Host::newPairingCode() {
    std::string code;
    while (code.size() < 8) {
        uint8_t byte;
        randomBytes({&byte, 1});
        if (byte < 250) code.push_back(char('0' + byte % 10));  // 250 and up would favour some digits.
    }
    std::lock_guard lock(mutex_);
    code_ = code;
    failedCodes_ = 0;
}

std::vector<std::wstring> Host::addresses() {
    std::vector<std::wstring> result;
    ULONG size = 16 * 1024;
    std::vector<uint8_t> buffer;
    ULONG error;
    do {
        buffer.resize(size);
        error = GetAdaptersAddresses(AF_INET, GAA_FLAG_INCLUDE_GATEWAYS, nullptr,
                                     reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()), &size);
    } while (error == ERROR_BUFFER_OVERFLOW);
    if (error != ERROR_SUCCESS) return result;
    for (auto* adapter = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()); adapter; adapter = adapter->Next) {
        // Adapters without a gateway are the internal ones of virtual machines and the like.
        if (adapter->OperStatus != IfOperStatusUp || !adapter->FirstGatewayAddress) continue;
        for (auto* address = adapter->FirstUnicastAddress; address; address = address->Next) {
            wchar_t text[INET_ADDRSTRLEN]{};
            const auto* ip = reinterpret_cast<sockaddr_in*>(address->Address.lpSockaddr);
            if (InetNtopW(AF_INET, &ip->sin_addr, text, INET_ADDRSTRLEN)) result.emplace_back(text);
        }
    }
    return result;
}

void Host::acceptLoop() {
    while (!stopping_) {
        sockaddr_in peer{};
        int length = sizeof(peer);
        const SOCKET socket = accept(listener_, reinterpret_cast<sockaddr*>(&peer), &length);
        if (socket == INVALID_SOCKET) {
            if (!stopping_) Sleep(100);
            continue;
        }
        const BOOL yes = TRUE;
        setsockopt(socket, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&yes), sizeof(yes));
        const bool isLocal = (ntohl(peer.sin_addr.s_addr) >> 24) == 127;
        {
            std::lock_guard lock(mutex_);
            if (sockets_.size() >= 8) { closesocket(socket); continue; }
            sockets_.insert(socket);
            ++running_;
        }
        std::thread([this, socket, isLocal] {
            serve(socket, isLocal);
            std::lock_guard lock(mutex_);
            sockets_.erase(socket);
            closesocket(socket);
            --running_;
            idle_.notify_all();
        }).detach();
    }
}

void Host::serve(SOCKET socket, bool isLocal) {
    if (!authenticate(socket, isLocal)) return;
    {
        std::lock_guard lock(mutex_);
        if (streaming_ != INVALID_SOCKET) shutdown(streaming_, SD_BOTH);
    }
    std::lock_guard turn(streamMutex_);
    { std::lock_guard lock(mutex_); streaming_ = socket; }
    Connection connection{socket};
    receive(connection);
    { std::lock_guard lock(mutex_); streaming_ = INVALID_SOCKET; }
    if (!stopping_) setStatus(L"Waiting for a tablet");
}

bool Host::authenticate(SOCKET socket, bool isLocal) {
    DWORD timeout = 10'000;
    setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&timeout), sizeof(timeout));
    // Over USB, adb connects from this computer and the tablet starts without a handshake.
    char first = 0;
    if (recv(socket, &first, 1, MSG_PEEK) != 1) return false;
    if (first != 'S') return isLocal;

    std::array<uint8_t, kHandshakePrefix> prefix{};
    if (!readExactly(socket, prefix)) return false;
    const Handshake request = parseHandshake(prefix);
    if (request.kind == Handshake::Invalid) return false;
    Bytes name(prefix[36]);
    if (!readExactly(socket, name)) return false;

    if (request.kind == Handshake::Auth) {
        const bool accepted = equalConstantTime(request.token, token_);
        sendAll(socket, authResponse(accepted));
        return accepted;
    }

    bool accepted = false, exhausted = false;
    {
        std::lock_guard lock(mutex_);
        const auto bytes = [](const std::string& text) { return std::span(reinterpret_cast<const uint8_t*>(text.data()), text.size()); };
        accepted = equalConstantTime(bytes(request.code), bytes(code_));
        exhausted = !accepted && ++failedCodes_ >= kMaxFailedCodes;
    }
    if (accepted || exhausted) {
        newPairingCode();
        onChange_();
    }
    sendAll(socket, pairingResponse(accepted ? &token_ : nullptr, computerName()));
    return false;  // The tablet connects again with the token.
}

void Host::receive(Connection& connection) {
    // Wakes up often enough to keep a resting finger down.
    DWORD timeout = 50;
    setsockopt(connection.socket, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&timeout), sizeof(timeout));
    TouchInjector touch;
    std::thread streamThread;
    Bytes buffer;
    std::array<uint8_t, 4096> chunk{};
    while (connection.open && !stopping_) {
        const int count = recv(connection.socket, reinterpret_cast<char*>(chunk.data()), int(chunk.size()), 0);
        if (count == 0 || (count < 0 && WSAGetLastError() != WSAETIMEDOUT)) break;
        if (count < 0) { touch.keepAlive(); continue; }
        buffer.insert(buffer.end(), chunk.begin(), chunk.begin() + count);
        while (const auto message = takeMessage(buffer)) {
            switch (message->type) {
            case ClientMessage::Touch: {
                RECT bounds;
                { std::lock_guard lock(connection.stateMutex); bounds = connection.bounds; }
                if (bounds.right > bounds.left) touch.handle(*message, bounds);
                break;
            }
            case ClientMessage::Ping: {
                Bytes pong{5};
                pong.insert(pong.end(), message->stamp.begin(), message->stamp.end());
                connection.send(pong);
                break;
            }
            case ClientMessage::FrameAck: {
                uint64_t stamp = 0;
                for (const uint8_t byte : message->stamp) stamp = stamp << 8 | byte;
                std::lock_guard lock(connection.stateMutex);
                connection.acknowledges = true;
                while (!connection.unacknowledged.empty() && connection.unacknowledged.front() <= stamp) connection.unacknowledged.pop_front();
                break;
            }
            case ClientMessage::KeyframeRequest: connection.keyframeWanted = true; break;
            case ClientMessage::AvcOnly: if (!streamThread.joinable()) connection.avcOnly = true; break;
            case ClientMessage::DecoderLimit: if (!streamThread.joinable()) connection.limit = message->limit; break;
            case ClientMessage::Start:
                if (!streamThread.joinable()) streamThread = std::thread([this, &connection] { stream(connection); });
                break;
            case ClientMessage::Ignored: break;
            }
        }
    }
    connection.open = false;
    shutdown(connection.socket, SD_BOTH);
    if (streamThread.joinable()) streamThread.join();
}

void Host::stream(Connection& connection) {
    winrt::init_apartment();
    SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED);
    int failures = 0;
    while (connection.open) {
        const auto started = Clock::now();
        try {
            streamDisplay(connection);  // Returns when the display or a setting changed.
            failures = 0;
        } catch (const winrt::hresult_error& error) {
            // The secure desktop and driver updates interrupt capture for a while.
            failures = Clock::now() - started > std::chrono::seconds(10) ? 1 : failures + 1;
            setStatus(L"Can't send the display: " + std::wstring(error.message()) + L" (" + std::to_wstring(uint32_t(error.code())) + L")");
            if (failures >= 10) break;
            Sleep(500);
        }
    }
    connection.open = false;
    shutdown(connection.socket, SD_BOTH);
    SetThreadExecutionState(ES_CONTINUOUS);
}

void Host::streamDisplay(Connection& connection) {
    const int version = settingsVersion_;
    std::wstring wanted;
    { std::lock_guard lock(mutex_); wanted = display_; }
    const auto displays = listDisplays();
    const auto display = std::find_if(displays.begin(), displays.end(), [&](const Display& d) { return d.device == wanted; });
    if (display == displays.end()) throw winrt::hresult_error(E_FAIL, L"The chosen display is gone.");

    const auto device = createDevice();
    Capture capture(device, display->monitor);
    Size limit = connection.limit;
    if (limit.width == 0) limit = {4096, 2304};
    limit = {std::min(limit.width, 4096), std::min(limit.height, 2304)};
    const Size size = fit(capture.size(), limit);
    Encoder encoder(device, {capture.size(), size, kFps, megabits_, !connection.avcOnly});

    { std::lock_guard lock(connection.stateMutex); connection.bounds = display->bounds; }
    connection.send(Bytes{10, uint8_t(encoder.codec())});
    connection.send(displayConfig(size));
    connection.send(desktopGeometry(capture.size()));
    setStatus(L"Streaming " + std::to_wstring(size.width) + L" x " + std::to_wstring(size.height) + L" with " + encoder.name());

    connection.keyframeWanted = true;
    bool haveFrame = false, fresh = false;
    int repeats = 0;
    auto next = Clock::now();
    while (connection.open && settingsVersion_ == version) {
        const auto result = capture.wait(fresh || connection.keyframeWanted ? 5 : 33);
        if (result == Capture::Result::SizeChanged) return;
        if (result == Capture::Result::NewFrame) {
            haveFrame = fresh = true;
            // When the picture stops changing, send the last one again: encoders may hold one back,
            // and it sharpens what motion left blurred.
            repeats = 5;
        }
        if (!haveFrame || (!fresh && !connection.keyframeWanted && repeats == 0)) continue;
        if (connection.congested() || Clock::now() < next) {
            fresh = true;
            if (Clock::now() < next) std::this_thread::sleep_until(next);
            continue;
        }
        next = Clock::now() + std::chrono::microseconds(1'000'000 / kFps - 1000);
        if (!fresh && repeats > 0) --repeats;
        fresh = false;
        encoder.encode(capture.texture(), connection.keyframeWanted.exchange(false), [&](const Bytes& frame, bool keyframe) {
            const uint64_t stamp = nowNs();
            { std::lock_guard lock(connection.stateMutex); connection.unacknowledged.push_back(stamp); }
            Bytes packet = frameHeader(frame.size(), keyframe, stamp);
            packet.insert(packet.end(), frame.begin(), frame.end());
            connection.send(packet);
        });
    }
}
