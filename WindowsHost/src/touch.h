#pragma once
#include <windows.h>

#include <vector>

#include "protocol.h"

// Replays the tablet's touches as real Windows touch input, so Windows' own gestures work.
class TouchInjector {
public:
    TouchInjector();
    ~TouchInjector();
    TouchInjector(const TouchInjector&) = delete;
    TouchInjector& operator=(const TouchInjector&) = delete;

    void handle(const ClientMessage& message, const RECT& display);
    void keepAlive();  // Windows cancels a finger that is not refreshed.
    void release();

private:
    void inject(size_t count, POINTER_FLAGS first, POINTER_FLAGS second);

    HSYNTHETICPOINTERDEVICE device_ = nullptr;
    POINT positions_[2]{};
    size_t active_ = 0;
};
