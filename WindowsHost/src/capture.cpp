#include "capture.h"

#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Foundation.Metadata.h>

namespace wgc = winrt::Windows::Graphics::Capture;
namespace wdx = winrt::Windows::Graphics::DirectX;

winrt::com_ptr<ID3D11Device> createDevice() {
    winrt::com_ptr<ID3D11Device> device;
    HRESULT result = E_FAIL;
    // The last two are for computers whose driver has no video support, or that have no GPU at all.
    struct { D3D_DRIVER_TYPE type; UINT flags; } const attempts[] = {
        {D3D_DRIVER_TYPE_HARDWARE, D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT},
        {D3D_DRIVER_TYPE_HARDWARE, D3D11_CREATE_DEVICE_BGRA_SUPPORT},
        {D3D_DRIVER_TYPE_WARP, D3D11_CREATE_DEVICE_BGRA_SUPPORT},
    };
    for (const auto& attempt : attempts) {
        result = D3D11CreateDevice(nullptr, attempt.type, nullptr, attempt.flags, nullptr, 0, D3D11_SDK_VERSION,
                                   device.put(), nullptr, nullptr);
        if (SUCCEEDED(result)) break;
    }
    winrt::check_hresult(result);
    device.as<ID3D11Multithread>()->SetMultithreadProtected(TRUE);  // The encoder uses it from its own threads.
    return device;
}

Capture::Capture(const winrt::com_ptr<ID3D11Device>& device, HMONITOR monitor)
    : arrived_(CreateEventW(nullptr, FALSE, FALSE, nullptr)) {
    device->GetImmediateContext(context_.put());

    wgc::GraphicsCaptureItem item{nullptr};
    const auto interop = winrt::get_activation_factory<wgc::GraphicsCaptureItem, IGraphicsCaptureItemInterop>();
    winrt::check_hresult(interop->CreateForMonitor(monitor, winrt::guid_of<wgc::GraphicsCaptureItem>(), winrt::put_abi(item)));
    const auto size = item.Size();
    size_ = {size.Width, size.Height};

    D3D11_TEXTURE2D_DESC description{};
    description.Width = UINT(size_.width);
    description.Height = UINT(size_.height);
    description.MipLevels = description.ArraySize = description.SampleDesc.Count = 1;
    description.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    description.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    winrt::check_hresult(device->CreateTexture2D(&description, nullptr, texture_.put()));

    winrt::com_ptr<IInspectable> inspectable;
    winrt::check_hresult(CreateDirect3D11DeviceFromDXGIDevice(device.as<IDXGIDevice>().get(), inspectable.put()));
    pool_ = wgc::Direct3D11CaptureFramePool::CreateFreeThreaded(
        inspectable.as<wdx::Direct3D11::IDirect3DDevice>(), wdx::DirectXPixelFormat::B8G8R8A8UIntNormalized, 2, size);
    pool_.FrameArrived([event = arrived_.get()](auto&&, auto&&) { SetEvent(event); });
    session_ = pool_.CreateCaptureSession(item);
    // Windows 11 can leave out the yellow frame around a captured display.
    if (winrt::Windows::Foundation::Metadata::ApiInformation::IsPropertyPresent(
            L"Windows.Graphics.Capture.GraphicsCaptureSession", L"IsBorderRequired")) {
        try { session_.IsBorderRequired(false); } catch (const winrt::hresult_error&) {}
    }
    session_.StartCapture();
}

Capture::~Capture() {
    if (session_) session_.Close();
    if (pool_) pool_.Close();
}

Capture::Result Capture::wait(DWORD milliseconds) {
    WaitForSingleObject(arrived_.get(), milliseconds);
    wgc::Direct3D11CaptureFrame newest{nullptr};
    while (auto frame = pool_.TryGetNextFrame()) newest = frame;
    if (!newest) return Result::Nothing;
    const auto size = newest.ContentSize();
    if (Size{size.Width, size.Height} != size_) return Result::SizeChanged;
    winrt::com_ptr<ID3D11Texture2D> frame;
    const auto access = newest.Surface().as<Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess>();
    winrt::check_hresult(access->GetInterface(IID_PPV_ARGS(frame.put())));
    context_->CopyResource(texture_.get(), frame.get());
    return Result::NewFrame;
}
