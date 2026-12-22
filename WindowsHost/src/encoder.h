#pragma once
#include <codecapi.h>
#include <d3d11.h>
#include <mfapi.h>
#include <mftransform.h>
#include <strmif.h>
#include <winrt/base.h>

#include <functional>
#include <string>

#include "protocol.h"

struct EncoderSettings {
    Size input, output;
    int fps = 60;
    int megabits = 20;
    bool allowHevc = true;
};

// Scales, converts and compresses pictures with Media Foundation: through the graphics card's
// encoder when it has one, otherwise with Windows' own H.264 encoder.
class Encoder {
public:
    using Output = std::function<void(const Bytes& frame, bool keyframe)>;  // Annex B

    Encoder(const winrt::com_ptr<ID3D11Device>& device, const EncoderSettings& settings);
    ~Encoder();
    Encoder(const Encoder&) = delete;
    Encoder& operator=(const Encoder&) = delete;

    void encode(ID3D11Texture2D* picture, bool keyframe, const Output& output);
    Codec codec() const { return codec_; }
    const std::wstring& name() const { return name_; }

private:
    void createConverter();
    void createEncoder(IMFActivate* candidate, Codec codec, bool hardware);
    winrt::com_ptr<IMFSample> convert(ID3D11Texture2D* picture);
    void pumpEvents(bool block);
    bool takeOutput(const Output& output);

    EncoderSettings settings_;
    winrt::com_ptr<ID3D11Device> device_;
    winrt::com_ptr<IMFDXGIDeviceManager> manager_;
    winrt::com_ptr<IMFTransform> converter_, encoder_;
    winrt::com_ptr<IMFMediaEventGenerator> events_;  // Only hardware encoders have one.
    winrt::com_ptr<ICodecAPI> controls_;
    Codec codec_ = Codec::H264;
    std::wstring name_;
    int inputsWanted_ = 0, outputsReady_ = 0;
    LONGLONG frame_ = 0;
};
