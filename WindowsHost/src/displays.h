#pragma once
#include <windows.h>

#include <string>
#include <vector>

struct Display {
    std::wstring device;  // \\.\DISPLAY2
    std::wstring label;
    HMONITOR monitor = nullptr;
    RECT bounds{};
    bool isVirtual = false;
    bool isPrimary = false;
};

// Virtual displays first: those are the ones worth sending to a tablet.
std::vector<Display> listDisplays();
