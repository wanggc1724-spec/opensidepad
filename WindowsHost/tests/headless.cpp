// Runs the host without its window and prints what the window would show. Used by e2e.py.
#include <mfapi.h>

#include <cstdio>
#include <iostream>

#include "../src/host.h"

int main() {
    std::setvbuf(stdout, nullptr, _IONBF, 0);
    WSADATA sockets{};
    if (WSAStartup(MAKEWORD(2, 2), &sockets) != 0 || FAILED(MFStartup(MF_VERSION))) return 1;
    const auto displays = listDisplays();
    if (displays.empty()) { std::puts("no display"); return 1; }
    for (const auto& d : displays) {
        std::printf("display %ls virtual=%d bounds=%ld,%ld,%ld,%ld %ls\n", d.device.c_str(), d.isVirtual, d.bounds.left, d.bounds.top,
                    d.bounds.right, d.bounds.bottom, d.label.c_str());
    }
    Host* current = nullptr;
    Host host([&] { if (current) std::printf("status %ls\ncode %s\n", current->status().c_str(), current->pairingCode().c_str()); });
    current = &host;
    host.setDisplay(displays[0].device);
    host.start();
    std::printf("code %s\n", host.pairingCode().c_str());
    std::string line;
    std::getline(std::cin, line);  // Runs until its input closes.
}
