#include "protocol.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace {
void putBE(Bytes& out, uint64_t value, int bytes) {
    for (int shift = 8 * (bytes - 1); shift >= 0; shift -= 8) out.push_back(uint8_t(value >> shift));
}
bool startsWith(std::span<const uint8_t> bytes, const char* magic) { return std::memcmp(bytes.data(), magic, 4) == 0; }
}  // namespace

std::optional<ClientMessage> takeMessage(Bytes& buffer) {
    if (buffer.empty()) return {};
    ClientMessage message;
    size_t length = 1;
    const auto complete = [&](size_t needed) { length = needed; return buffer.size() >= needed; };

    switch (buffer[0]) {
    case 2: {
        if (buffer.size() < 2) return {};
        const size_t count = buffer[1];
        if (count < 1 || count > 2) break;
        if (!complete(2 + count * 8 + 4)) return {};
        message.type = ClientMessage::Touch;
        message.points.resize(count);
        std::memcpy(message.points.data(), &buffer[2], count * 8);  // little-endian floats
        std::memcpy(&message.action, &buffer[2 + count * 8], 4);
        const bool finite = std::all_of(message.points.begin(), message.points.end(),
                                        [](TouchPoint p) { return std::isfinite(p.x) && std::isfinite(p.y); });
        if (!finite) message.type = ClientMessage::Ignored;
        break;
    }
    case 4:
    case 21:
        if (!complete(9)) return {};
        message.type = buffer[0] == 4 ? ClientMessage::Ping : ClientMessage::FrameAck;
        std::copy_n(buffer.begin() + 1, 8, message.stamp.begin());
        break;
    case 7:
        if (!complete(2)) return {};
        message.type = ClientMessage::KeyframeRequest;
        break;
    case 8: message.type = ClientMessage::Start; break;
    case 9: message.type = ClientMessage::AvcOnly; break;
    case 11: {
        if (!complete(5)) return {};
        const auto value = [&](size_t at) { return (buffer[at] & 0x7F) << 7 | (buffer[at + 1] & 0x7F); };
        message.type = ClientMessage::DecoderLimit;
        message.limit = {value(1), value(3)};
        break;
    }
    default: break;  // Unknown payloads have the high bit set in every byte, so they are skipped one by one.
    }
    buffer.erase(buffer.begin(), buffer.begin() + ptrdiff_t(length));
    return message;
}

Handshake parseHandshake(std::span<const uint8_t, kHandshakePrefix> prefix) {
    Handshake result;
    const uint8_t nameLength = prefix[36];
    if (nameLength < 1 || nameLength > 64) return result;
    if (startsWith(prefix, "SSWA")) {
        result.kind = Handshake::Auth;
        std::copy_n(prefix.begin() + 4, 32, result.token.begin());
    } else if (startsWith(prefix, "SSPC")) {
        result.kind = Handshake::Pair;
        for (size_t i = 4; i < 36 && prefix[i] != 0; ++i) result.code.push_back(char(prefix[i]));
    }
    return result;
}

Bytes authResponse(bool accepted) { return {'S', 'S', 'W', 'R', uint8_t(accepted ? 0 : 1)}; }

Bytes pairingResponse(const Token* token, const std::string& hostName) {
    Bytes out{'S', 'S', 'P', 'R', uint8_t(token ? 0 : 1)};
    if (!token) return out;
    out.insert(out.end(), token->begin(), token->end());
    const std::string name = hostName.empty() || hostName.size() > 64 ? "Windows PC" : hostName;
    out.push_back(uint8_t(name.size()));
    out.insert(out.end(), name.begin(), name.end());
    return out;
}

Bytes displayConfig(Size size) {
    Bytes out{1};
    putBE(out, uint64_t(size.width), 4);
    putBE(out, uint64_t(size.height), 4);
    putBE(out, 0, 4);  // Windows rotates the desktop itself.
    return out;
}

Bytes desktopGeometry(Size size) {
    Bytes out{13};
    putBE(out, uint64_t(size.width), 4);
    putBE(out, uint64_t(size.height), 4);
    return out;
}

Bytes frameHeader(size_t size, bool keyframe, uint64_t timestamp) {
    Bytes out{6};
    putBE(out, size, 4);
    out.push_back(uint8_t((keyframe ? 1 : 0) | 2));  // 2: please acknowledge
    putBE(out, timestamp, 8);
    return out;
}

Size fit(Size size, Size limit) {
    double scale = 1;
    // Devices advertise their landscape size; a portrait desktop may use it turned.
    if (size.height > size.width) std::swap(limit.width, limit.height);
    if (limit.width > 0 && limit.height > 0) {
        scale = std::min({1.0, double(limit.width) / size.width, double(limit.height) / size.height});
    }
    return {std::max(2, int(size.width * scale + 0.001) & ~1), std::max(2, int(size.height * scale + 0.001) & ~1)};
}

bool equalConstantTime(std::span<const uint8_t> a, std::span<const uint8_t> b) {
    if (a.size() != b.size()) return false;
    uint8_t difference = 0;
    for (size_t i = 0; i < a.size(); ++i) difference |= a[i] ^ b[i];
    return difference == 0;
}
