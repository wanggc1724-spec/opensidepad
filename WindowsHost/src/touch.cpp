#include "touch.h"

#include <algorithm>

namespace {
constexpr POINTER_FLAGS kDown = POINTER_FLAG_DOWN | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
constexpr POINTER_FLAGS kMove = POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
constexpr POINTER_FLAGS kUp = POINTER_FLAG_UP;
}  // namespace

TouchInjector::TouchInjector() : device_(CreateSyntheticPointerDevice(PT_TOUCH, 2, POINTER_FEEDBACK_DEFAULT)) {}

TouchInjector::~TouchInjector() {
    release();
    if (device_) DestroySyntheticPointerDevice(device_);
}

void TouchInjector::handle(const ClientMessage& message, const RECT& display) {
    const size_t count = message.points.size();
    // With two fingers down the message does not say which one lifted, so both end. What the other
    // finger does after that is ignored until the next touch.
    if (message.action != 0 && active_ == 0) return;
    // Windows only accepts a finger lifting where it last was.
    for (size_t i = 0; i < count && message.action != 2; ++i) {
        const LONG width = display.right - display.left, height = display.bottom - display.top;
        positions_[i].x = display.left + std::clamp(LONG(message.points[i].x * width), 0L, width - 1);
        positions_[i].y = display.top + std::clamp(LONG(message.points[i].y * height), 0L, height - 1);
    }
    switch (message.action) {
    case 0:
        if (active_ >= count) release();
        inject(count, active_ == 0 ? kDown : kMove, kDown);
        active_ = count;
        break;
    case 1: keepAlive(); break;  // Reports the new positions.
    case 2: release(); break;
    default: break;
    }
}

void TouchInjector::keepAlive() {
    if (active_) inject(active_, kMove, kMove);
}

void TouchInjector::release() {
    if (active_) inject(active_, kUp, kUp);
    active_ = 0;
}

void TouchInjector::inject(size_t count, POINTER_FLAGS first, POINTER_FLAGS second) {
    if (!device_) return;
    POINTER_TYPE_INFO fingers[2]{};
    for (size_t i = 0; i < count; ++i) {
        fingers[i].type = PT_TOUCH;
        POINTER_INFO& pointer = fingers[i].touchInfo.pointerInfo;
        pointer.pointerType = PT_TOUCH;
        pointer.pointerId = UINT32(i);
        pointer.ptPixelLocation = positions_[i];
        pointer.pointerFlags = i == 0 ? first : second;
    }
    InjectSyntheticPointerInput(device_, fingers, UINT32(count));
}
