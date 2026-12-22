#include "../src/protocol.h"

#include <cstdio>
#include <cstdlib>

#define CHECK(condition) \
    do { if (!(condition)) { std::printf("::error::protocol_test line %d: %s\n", __LINE__, #condition); std::exit(1); } } while (0)

int main() {
    // What an iPad sends on connecting: limits, geometry support, identity (all high-bit bytes), audio, start.
    Bytes input{11, 0x80 | 21, 0x80 | 44, 0x80 | 16, 0x80, 12, 18};
    input.insert(input.end(), 35, 0x81);
    input.insert(input.end(), {19, 8});
    auto message = takeMessage(input);
    CHECK(message && message->type == ClientMessage::DecoderLimit && message->limit == (Size{2732, 2048}));
    int ignored = 0;
    while ((message = takeMessage(input)) && message->type == ClientMessage::Ignored) ++ignored;
    CHECK(ignored == 38 && message && message->type == ClientMessage::Start && input.empty());

    // A touch split across two packets.
    Bytes touch{2, 1, 0, 0, 0, 0x3F, 0, 0, 0x80, 0x3E, 2, 0, 0};
    CHECK(!takeMessage(touch) && touch.size() == 13);
    touch.push_back(0);
    message = takeMessage(touch);
    CHECK(message && message->type == ClientMessage::Touch && message->points.size() == 1);
    CHECK(message->points[0].x == 0.5f && message->points[0].y == 0.25f && message->action == 2 && touch.empty());
    Bytes notANumber{2, 1, 0, 0, 0xC0, 0x7F, 0, 0, 0, 0, 0, 0, 0, 0};
    CHECK(takeMessage(notANumber)->type == ClientMessage::Ignored && notANumber.empty());

    Bytes prefix{'S', 'S', 'P', 'C', '1', '2', '3', '4', '5', '6', '7', '8'};
    prefix.resize(36);
    prefix.push_back(4);
    const auto parse = [&] { return parseHandshake(std::span<const uint8_t, kHandshakePrefix>(prefix)); };
    CHECK(parse().kind == Handshake::Pair && parse().code == "12345678");
    prefix[36] = 65;
    CHECK(parse().kind == Handshake::Invalid);
    prefix[36] = 1;
    prefix[0] = 'G';
    CHECK(parse().kind == Handshake::Invalid);

    const Token token{7};
    CHECK(pairingResponse(&token, "PC").size() == 5 + 32 + 1 + 2 && pairingResponse(nullptr, "PC").size() == 5);
    CHECK(frameHeader(0x010203, true, 5) == (Bytes{6, 0, 1, 2, 3, 3, 0, 0, 0, 0, 0, 0, 0, 5}));

    CHECK(fit({1920, 1080}, {2732, 2048}) == (Size{1920, 1080}));
    CHECK(fit({3840, 2160}, {1920, 1200}) == (Size{1920, 1080}));
    CHECK(fit({1080, 1920}, {1920, 1080}) == (Size{1080, 1920}));
    CHECK(fit({1367, 769}, {0, 0}) == (Size{1366, 768}));
    std::puts("protocol_test passed");
}
