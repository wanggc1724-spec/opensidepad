#pragma once
#include <d3d11_4.h>
#include <windows.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>

#include "protocol.h"

// Throws winrt::hresult_error on failure, like everything that uses the GPU here.
winrt::com_ptr<ID3D11Device> createDevice();

// Captures one display, mouse pointer included.
class Capture {
public:
    Capture(const winrt::com_ptr<ID3D11Device>& device, HMONITOR monitor);
    ~Capture();
    Capture(const Capture&) = delete;
    Capture& operator=(const Capture&) = delete;

    enum class Result { Nothing, NewFrame, SizeChanged };
    Result wait(DWORD milliseconds);  // The new picture replaces texture().
    ID3D11Texture2D* texture() const { return texture_.get(); }
    Size size() const { return size_; }

private:
    winrt::com_ptr<ID3D11DeviceContext> context_;
    winrt::com_ptr<ID3D11Texture2D> texture_;
    winrt::handle arrived_;
    Size size_;
    winrt::Windows::Graphics::Capture::Direct3D11CaptureFramePool pool_{nullptr};
    winrt::Windows::Graphics::Capture::GraphicsCaptureSession session_{nullptr};
};
