#include "displays.h"

#include <algorithm>
#include <cwctype>

namespace {
bool looksVirtual(std::wstring name) {
    std::transform(name.begin(), name.end(), name.begin(), [](wchar_t c) { return wchar_t(std::towlower(c)); });
    for (const wchar_t* word : {L"virtual display", L"virtualdisplay", L"mttvdd", L"parsec", L"idd", L"sudomaker"}) {
        if (name.find(word) != std::wstring::npos) return true;
    }
    return false;
}

std::wstring adapterName(const std::wstring& device) {
    DISPLAY_DEVICEW adapter{sizeof(adapter)};
    for (DWORD i = 0; EnumDisplayDevicesW(nullptr, i, &adapter, 0); ++i) {
        if (device == adapter.DeviceName) return adapter.DeviceString;
    }
    return L"";
}

BOOL CALLBACK collect(HMONITOR monitor, HDC, LPRECT, LPARAM context) {
    MONITORINFOEXW info{};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(monitor, &info)) return TRUE;
    Display display;
    display.device = info.szDevice;
    display.monitor = monitor;
    display.bounds = info.rcMonitor;
    display.isPrimary = info.dwFlags & MONITORINFOF_PRIMARY;
    const std::wstring adapter = adapterName(display.device);
    display.isVirtual = looksVirtual(adapter);
    display.label = adapter + L" (" + std::to_wstring(info.rcMonitor.right - info.rcMonitor.left) + L" x " +
                    std::to_wstring(info.rcMonitor.bottom - info.rcMonitor.top) + (display.isPrimary ? L", main display)" : L")");
    reinterpret_cast<std::vector<Display>*>(context)->push_back(std::move(display));
    return TRUE;
}
}  // namespace

std::vector<Display> listDisplays() {
    std::vector<Display> displays;
    EnumDisplayMonitors(nullptr, nullptr, collect, reinterpret_cast<LPARAM>(&displays));
    std::stable_partition(displays.begin(), displays.end(), [](const Display& d) { return d.isVirtual; });
    return displays;
}
