#include <winsock2.h>
#include <windows.h>
#include <commctrl.h>
#include <mfapi.h>
#include <shellapi.h>
#include <winrt/base.h>

#include <memory>
#include <stdexcept>
#include <thread>

#include "displays.h"
#include "host.h"

namespace {
constexpr UINT kHostChanged = WM_APP;
constexpr UINT kUsbDone = WM_APP + 1;
constexpr wchar_t kDriverUrl[] = L"https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest";
constexpr int kMegabits[] = {5, 10, 20, 40, 80};

enum Control { DisplayList = 100, BitrateList, UsbButton, DriverButton, StatusText, PairingText };

struct Window {
    HWND handle = nullptr;
    HFONT font = nullptr;
    std::unique_ptr<Host> host;
    std::vector<Display> displays;
    std::wstring selected;
};
Window window;

int scaled(int value) { return MulDiv(value, int(GetDpiForWindow(window.handle)), 96); }

HWND add(const wchar_t* type, const wchar_t* text, DWORD style, int x, int y, int width, int height, int id = 0) {
    const HWND control = CreateWindowExW(0, type, text, WS_CHILD | WS_VISIBLE | style, scaled(x), scaled(y), scaled(width), scaled(height),
                                         window.handle, reinterpret_cast<HMENU>(INT_PTR(id)), nullptr, nullptr);
    SendMessageW(control, WM_SETFONT, WPARAM(window.font), TRUE);
    return control;
}

void refreshDisplays() {
    window.displays = listDisplays();
    const HWND list = GetDlgItem(window.handle, DisplayList);
    SendMessageW(list, CB_RESETCONTENT, 0, 0);
    size_t index = 0;
    for (size_t i = 0; i < window.displays.size(); ++i) {
        SendMessageW(list, CB_ADDSTRING, 0, LPARAM(window.displays[i].label.c_str()));
        if (window.displays[i].device == window.selected) index = i;
    }
    SendMessageW(list, CB_SETCURSEL, index, 0);
    if (window.displays.empty()) return;
    if (window.displays[index].device != window.selected) {
        window.selected = window.displays[index].device;
        window.host->setDisplay(window.selected);
    }
    ShowWindow(GetDlgItem(window.handle, DriverButton), window.displays[0].isVirtual ? SW_HIDE : SW_SHOW);
}

void refreshText() {
    SetDlgItemTextW(window.handle, StatusText, window.host->status().c_str());
    std::wstring addresses;
    for (const auto& address : Host::addresses()) addresses += (addresses.empty() ? L"" : L"  or  ") + address;
    const std::string code = window.host->pairingCode();
    const std::wstring wide(code.begin(), code.end());
    const std::wstring text = L"Address:  " + (addresses.empty() ? L"no network" : addresses) + L"\nPort:  " + std::to_wstring(kPort) +
                              L"\nPairing code:  " + wide.substr(0, 4) + L"-" + wide.substr(4);
    SetDlgItemTextW(window.handle, PairingText, text.c_str());
}

// Lets an Android tablet reach this computer through its USB cable.
void connectUsb() {
    EnableWindow(GetDlgItem(window.handle, UsbButton), FALSE);
    std::thread([target = window.handle] {
        std::wstring command = L"adb reverse tcp:" + std::to_wstring(kPort) + L" tcp:" + std::to_wstring(kPort);
        STARTUPINFOW startup{};
        startup.cb = sizeof(startup);
        PROCESS_INFORMATION process{};
        DWORD code = ERROR_FILE_NOT_FOUND;
        if (CreateProcessW(nullptr, command.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &startup, &process)) {
            if (WaitForSingleObject(process.hProcess, 15'000) == WAIT_OBJECT_0) GetExitCodeProcess(process.hProcess, &code);
            CloseHandle(process.hThread);
            CloseHandle(process.hProcess);
        }
        PostMessageW(target, kUsbDone, code, 0);
    }).detach();
}

void showUsbResult(DWORD code) {
    EnableWindow(GetDlgItem(window.handle, UsbButton), TRUE);
    const wchar_t* text = code == 0 ? L"Ready. On the tablet, choose USB and tap Connect."
        : code == ERROR_FILE_NOT_FOUND ? L"adb was not found. Install Android platform-tools and add it to PATH."
                                       : L"No tablet found. Connect one tablet with USB debugging turned on and allow this computer on it.";
    MessageBoxW(window.handle, text, L"OpenSidePad", code == 0 ? MB_ICONINFORMATION : MB_ICONWARNING);
}

void createControls() {
    NONCLIENTMETRICSW metrics{};
    metrics.cbSize = sizeof(metrics);
    SystemParametersInfoForDpi(SPI_GETNONCLIENTMETRICS, sizeof(metrics), &metrics, 0, GetDpiForWindow(window.handle));
    window.font = CreateFontIndirectW(&metrics.lfMessageFont);

    add(L"STATIC", L"Display to send", 0, 16, 16, 400, 18);
    add(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL | WS_TABSTOP, 16, 36, 408, 200, DisplayList);
    add(L"BUTTON", L"Get a virtual display for a real second screen…", WS_TABSTOP, 16, 68, 408, 28, DriverButton);
    add(L"STATIC", L"Bitrate", 0, 16, 112, 80, 18);
    const HWND bitrates = add(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_TABSTOP, 100, 108, 120, 200, BitrateList);
    for (const int value : kMegabits) SendMessageW(bitrates, CB_ADDSTRING, 0, LPARAM((std::to_wstring(value) + L" Mbps").c_str()));
    SendMessageW(bitrates, CB_SETCURSEL, 2, 0);
    add(L"BUTTON", L"Connect Android over USB", WS_TABSTOP, 236, 106, 188, 28, UsbButton);
    add(L"BUTTON", L"Pair over Wi-Fi: type this on the tablet", BS_GROUPBOX, 16, 146, 408, 92);
    add(L"STATIC", L"", 0, 32, 170, 376, 60, PairingText);
    add(L"STATIC", L"", 0, 16, 252, 408, 36, StatusText);
}

LRESULT CALLBACK procedure(HWND handle, UINT message, WPARAM wide, LPARAM longer) {
    switch (message) {
    case WM_CREATE:
        window.handle = handle;
        createControls();
        return 0;
    case WM_COMMAND:
        if (LOWORD(wide) == DisplayList && HIWORD(wide) == CBN_SELCHANGE) {
            const auto index = size_t(SendDlgItemMessageW(handle, DisplayList, CB_GETCURSEL, 0, 0));
            if (index < window.displays.size()) {
                window.selected = window.displays[index].device;
                window.host->setDisplay(window.selected);
            }
        } else if (LOWORD(wide) == BitrateList && HIWORD(wide) == CBN_SELCHANGE) {
            const auto index = size_t(SendDlgItemMessageW(handle, BitrateList, CB_GETCURSEL, 0, 0));
            if (index < std::size(kMegabits)) window.host->setMegabits(kMegabits[index]);
        } else if (LOWORD(wide) == UsbButton && HIWORD(wide) == BN_CLICKED) {
            connectUsb();
        } else if (LOWORD(wide) == DriverButton && HIWORD(wide) == BN_CLICKED) {
            ShellExecuteW(handle, L"open", kDriverUrl, nullptr, nullptr, SW_SHOWNORMAL);
        }
        return 0;
    case WM_DISPLAYCHANGE:
        if (window.host) refreshDisplays();
        return 0;
    case kHostChanged:
        if (window.host) refreshText();
        return 0;
    case kUsbDone:
        showUsbResult(DWORD(wide));
        return 0;
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    default:
        return DefWindowProcW(handle, message, wide, longer);
    }
}
}  // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int show) {
    winrt::init_apartment(winrt::apartment_type::single_threaded);
    WSADATA sockets{};
    if (WSAStartup(MAKEWORD(2, 2), &sockets) != 0 || FAILED(MFStartup(MF_VERSION))) {
        MessageBoxW(nullptr, L"Windows' media features are missing. On Windows N, install the Media Feature Pack.", L"OpenSidePad", MB_ICONERROR);
        return 1;
    }

    WNDCLASSW type{};
    type.lpfnWndProc = procedure;
    type.hInstance = instance;
    type.hIcon = LoadIconW(instance, MAKEINTRESOURCEW(1));
    type.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    type.hbrBackground = GetSysColorBrush(COLOR_BTNFACE);
    type.lpszClassName = L"OpenSidePad";
    RegisterClassW(&type);
    constexpr DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
    const UINT dpi = GetDpiForSystem();
    RECT area{0, 0, MulDiv(440, int(dpi), 96), MulDiv(300, int(dpi), 96)};
    AdjustWindowRectExForDpi(&area, style, FALSE, 0, dpi);
    const HWND handle = CreateWindowExW(0, type.lpszClassName, L"OpenSidePad", style, CW_USEDEFAULT, CW_USEDEFAULT,
                                        area.right - area.left, area.bottom - area.top, nullptr, nullptr, instance, nullptr);
    if (!handle) return 1;

    try {
        window.host = std::make_unique<Host>([handle] { PostMessageW(handle, kHostChanged, 0, 0); });
        refreshDisplays();
        window.host->start();
    } catch (const std::runtime_error& error) {
        MessageBoxA(handle, error.what(), "OpenSidePad", MB_ICONERROR);
        return 1;
    }
    refreshText();
    ShowWindow(handle, show);

    MSG message;
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        if (IsDialogMessageW(handle, &message)) continue;
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    window.host.reset();
    MFShutdown();
    WSACleanup();
    return 0;
}
