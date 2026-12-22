// The byte protocol shared with the Mac host (MacHost/Sources/StreamingServer.swift).
#pragma once
#include <array>
#include <cstdint>
#include <optional>
#include <span>
#include <string>
#include <vector>

using Bytes = std::vector<uint8_t>;
using Token = std::array<uint8_t, 32>;

enum class Codec : uint8_t { Hevc = 0, H264 = 1 };

struct Size {
    int width = 0, height = 0;
    bool operator==(const Size&) const = default;
};

struct TouchPoint { float x, y; };  // 0…1 within the display

struct ClientMessage {
    enum Type { Touch, Ping, KeyframeRequest, Start, AvcOnly, DecoderLimit, FrameAck, Ignored } type = Ignored;
    std::vector<TouchPoint> points;  // Touch
    int action = 0;                  // Touch: 0 down, 1 move, 2 up
    std::array<uint8_t, 8> stamp{};  // Ping, FrameAck
    Size limit;                      // DecoderLimit
};

// Takes one message off the front of `buffer`. Empty when it is incomplete.
std::optional<ClientMessage> takeMessage(Bytes& buffer);

constexpr size_t kHandshakePrefix = 37;  // magic 4, token or code 32, name length 1

struct Handshake {
    enum Kind { Invalid, Auth, Pair } kind = Invalid;
    Token token{};
    std::string code;
};
Handshake parseHandshake(std::span<const uint8_t, kHandshakePrefix> prefix);

Bytes authResponse(bool accepted);
Bytes pairingResponse(const Token* token, const std::string& hostName);  // null: code rejected
Bytes displayConfig(Size size);
Bytes desktopGeometry(Size size);
Bytes frameHeader(size_t size, bool keyframe, uint64_t timestamp);

// `size` scaled down to fit `limit`, with the even dimensions encoders need.
Size fit(Size size, Size limit);

// Compares every byte, so the time taken says nothing about where they differ.
bool equalConstantTime(std::span<const uint8_t> a, std::span<const uint8_t> b);
