#include "encoder.h"

#include <mferror.h>
#include <mfidl.h>
#include <wmcodecdsp.h>

#include <chrono>
#include <thread>

using winrt::check_hresult;
using winrt::com_ptr;

namespace {
com_ptr<IMFMediaType> videoType(const GUID& format, Size size, int fps) {
    com_ptr<IMFMediaType> type;
    check_hresult(MFCreateMediaType(type.put()));
    check_hresult(type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video));
    check_hresult(type->SetGUID(MF_MT_SUBTYPE, format));
    check_hresult(type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive));
    check_hresult(MFSetAttributeSize(type.get(), MF_MT_FRAME_SIZE, UINT32(size.width), UINT32(size.height)));
    check_hresult(MFSetAttributeRatio(type.get(), MF_MT_FRAME_RATE, UINT32(fps), 1));
    check_hresult(MFSetAttributeRatio(type.get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1));
    return type;
}

void useVideoColors(IMFMediaType* type) {
    check_hresult(type->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709));
    check_hresult(type->SetUINT32(MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT709));
    check_hresult(type->SetUINT32(MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_709));
    check_hresult(type->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235));
}

// Not every encoder knows every setting; those it does not know keep their defaults.
void set(ICodecAPI* controls, const GUID& setting, ULONG value) {
    VARIANT variant{};
    variant.vt = VT_UI4;
    variant.ulVal = value;
    controls->SetValue(&setting, &variant);
}
void set(ICodecAPI* controls, const GUID& setting, bool value) {
    VARIANT variant{};
    variant.vt = VT_BOOL;
    variant.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
    controls->SetValue(&setting, &variant);
}

com_ptr<IMFSample> emptySample(DWORD size) {
    com_ptr<IMFSample> sample;
    com_ptr<IMFMediaBuffer> buffer;
    check_hresult(MFCreateSample(sample.put()));
    check_hresult(MFCreateMemoryBuffer(size, buffer.put()));
    check_hresult(sample->AddBuffer(buffer.get()));
    return sample;
}

// Null when the transform wants more input first.
com_ptr<IMFSample> processOutput(IMFTransform* transform) {
    MFT_OUTPUT_STREAM_INFO info{};
    check_hresult(transform->GetOutputStreamInfo(0, &info));
    com_ptr<IMFSample> sample;
    MFT_OUTPUT_DATA_BUFFER output{};
    if (!(info.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES))) {
        sample = emptySample(info.cbSize);
        output.pSample = sample.get();
    }
    DWORD status = 0;
    const HRESULT result = transform->ProcessOutput(0, 1, &output, &status);
    if (output.pEvents) output.pEvents->Release();
    if (!sample) sample.attach(output.pSample);
    if (result == MF_E_TRANSFORM_NEED_MORE_INPUT) return nullptr;
    if (result == MF_E_TRANSFORM_STREAM_CHANGE) {
        com_ptr<IMFMediaType> type;
        check_hresult(transform->GetOutputAvailableType(0, 0, type.put()));
        check_hresult(transform->SetOutputType(0, type.get(), 0));
        return nullptr;
    }
    check_hresult(result);
    return sample;
}

bool startsWithParameterSet(const Bytes& frame, Codec codec) {
    for (size_t i = 0; i + 3 < frame.size() && i < 64; ++i) {
        if (frame[i] != 0 || frame[i + 1] != 0 || frame[i + 2] != 1) continue;
        const int type = codec == Codec::Hevc ? (frame[i + 3] >> 1) & 0x3F : frame[i + 3] & 0x1F;
        if (codec == Codec::Hevc ? type == 32 || type == 33 : type == 7) return true;
    }
    return false;
}
}  // namespace

Encoder::Encoder(const com_ptr<ID3D11Device>& device, const EncoderSettings& settings) : settings_(settings), device_(device) {
    UINT token = 0;
    check_hresult(MFCreateDXGIDeviceManager(&token, manager_.put()));
    check_hresult(manager_->ResetDevice(device.get(), token));
    createConverter();

    struct { Codec codec; bool hardware; } const choices[] = {
        {Codec::Hevc, true}, {Codec::H264, true}, {Codec::H264, false},
    };
    for (const auto& choice : choices) {
        if (choice.codec == Codec::Hevc && !settings.allowHevc) continue;
        const MFT_REGISTER_TYPE_INFO input{MFMediaType_Video, MFVideoFormat_NV12};
        const MFT_REGISTER_TYPE_INFO output{MFMediaType_Video, choice.codec == Codec::Hevc ? MFVideoFormat_HEVC : MFVideoFormat_H264};
        IMFActivate** list = nullptr;
        UINT32 count = 0;
        const UINT32 kind = choice.hardware ? MFT_ENUM_FLAG_HARDWARE : MFT_ENUM_FLAG_SYNCMFT;
        if (FAILED(MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER, kind | MFT_ENUM_FLAG_SORTANDFILTER, &input, &output, &list, &count))) continue;
        std::vector<com_ptr<IMFActivate>> candidates(count);
        for (UINT32 i = 0; i < count; ++i) candidates[i].attach(list[i]);
        CoTaskMemFree(list);
        // With two graphics cards, the encoder of the one we don't use refuses here.
        for (const auto& candidate : candidates) {
            try {
                createEncoder(candidate.get(), choice.codec, choice.hardware);
                return;
            } catch (const winrt::hresult_error&) {
                encoder_ = nullptr;
                events_ = nullptr;
                controls_ = nullptr;
                candidate->ShutdownObject();
            }
        }
    }
    throw winrt::hresult_error(MF_E_TOPO_CODEC_NOT_FOUND, L"No video encoder works on this computer.");
}

Encoder::~Encoder() {
    if (!encoder_) return;
    encoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
    if (const auto shutdown = encoder_.try_as<IMFShutdown>()) shutdown->Shutdown();
}

void Encoder::createConverter() {
    check_hresult(CoCreateInstance(CLSID_VideoProcessorMFT, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(converter_.put())));
    // Refused without GPU video support; the conversion then runs on the CPU.
    converter_->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, reinterpret_cast<ULONG_PTR>(manager_.get()));
    const auto input = videoType(MFVideoFormat_RGB32, settings_.input, settings_.fps);
    check_hresult(input->SetUINT32(MF_MT_DEFAULT_STRIDE, UINT32(settings_.input.width * 4)));
    check_hresult(converter_->SetInputType(0, input.get(), 0));
    const auto output = videoType(MFVideoFormat_NV12, settings_.output, settings_.fps);
    useVideoColors(output.get());
    check_hresult(converter_->SetOutputType(0, output.get(), 0));
    check_hresult(converter_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0));
}

void Encoder::createEncoder(IMFActivate* candidate, Codec codec, bool hardware) {
    check_hresult(candidate->ActivateObject(IID_PPV_ARGS(encoder_.put())));
    if (hardware) {
        com_ptr<IMFAttributes> attributes;
        check_hresult(encoder_->GetAttributes(attributes.put()));
        check_hresult(attributes->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE));
        check_hresult(encoder_->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, reinterpret_cast<ULONG_PTR>(manager_.get())));
        events_ = encoder_.as<IMFMediaEventGenerator>();
    }

    const ULONG bitrate = ULONG(settings_.megabits) * 1'000'000;
    controls_ = encoder_.as<ICodecAPI>();
    set(controls_.get(), CODECAPI_AVEncCommonRateControlMode, ULONG(eAVEncCommonRateControlMode_CBR));
    set(controls_.get(), CODECAPI_AVEncCommonMeanBitRate, bitrate);
    set(controls_.get(), CODECAPI_AVLowLatencyMode, true);
    set(controls_.get(), CODECAPI_AVEncMPVDefaultBPictureCount, 0UL);
    // Keyframes are sent when the tablet asks for one, so regular ones can be rare.
    set(controls_.get(), CODECAPI_AVEncMPVGOPSize, ULONG(settings_.fps * 10));

    const auto output = videoType(codec == Codec::Hevc ? MFVideoFormat_HEVC : MFVideoFormat_H264, settings_.output, settings_.fps);
    check_hresult(output->SetUINT32(MF_MT_AVG_BITRATE, bitrate));
    check_hresult(output->SetUINT32(MF_MT_MPEG2_PROFILE, codec == Codec::Hevc ? ULONG(eAVEncH265VProfile_Main_420_8)
                                                                              : ULONG(eAVEncH264VProfile_Main)));
    useVideoColors(output.get());
    check_hresult(encoder_->SetOutputType(0, output.get(), 0));
    const auto input = videoType(MFVideoFormat_NV12, settings_.output, settings_.fps);
    useVideoColors(input.get());
    check_hresult(encoder_->SetInputType(0, input.get(), 0));
    check_hresult(encoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0));
    check_hresult(encoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0));

    codec_ = codec;
    WCHAR* name = nullptr;
    UINT32 length = 0;
    if (SUCCEEDED(candidate->GetAllocatedString(MFT_FRIENDLY_NAME_Attribute, &name, &length))) {
        name_ = name;
        CoTaskMemFree(name);
    }
}

com_ptr<IMFSample> Encoder::convert(ID3D11Texture2D* picture) {
    com_ptr<IMFMediaBuffer> buffer;
    check_hresult(MFCreateDXGISurfaceBuffer(__uuidof(ID3D11Texture2D), picture, 0, FALSE, buffer.put()));
    DWORD length = 0;
    check_hresult(buffer.as<IMF2DBuffer>()->GetContiguousLength(&length));
    check_hresult(buffer->SetCurrentLength(length));
    com_ptr<IMFSample> sample;
    check_hresult(MFCreateSample(sample.put()));
    check_hresult(sample->AddBuffer(buffer.get()));
    const LONGLONG duration = 10'000'000 / settings_.fps;
    check_hresult(sample->SetSampleTime(frame_ * duration));
    check_hresult(sample->SetSampleDuration(duration));
    ++frame_;
    check_hresult(converter_->ProcessInput(0, sample.get(), 0));
    auto converted = processOutput(converter_.get());
    if (!converted) throw winrt::hresult_error(E_UNEXPECTED, L"The picture could not be converted.");
    while (processOutput(converter_.get())) {}  // Until it asks for input it may refuse the next picture.
    return converted;
}

void Encoder::encode(ID3D11Texture2D* picture, bool keyframe, const Output& output) {
    const auto sample = convert(picture);
    if (keyframe) set(controls_.get(), CODECAPI_AVEncVideoForceKeyFrame, 1UL);

    if (!events_) {
        check_hresult(encoder_->ProcessInput(0, sample.get(), 0));
        while (takeOutput(output)) {}
        return;
    }
    while (inputsWanted_ == 0) {
        pumpEvents(true);
        while (outputsReady_ > 0) takeOutput(output);
    }
    check_hresult(encoder_->ProcessInput(0, sample.get(), 0));
    --inputsWanted_;
    // The result normally follows within milliseconds. If not, the next call picks it up.
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(30);
    bool delivered = false;
    while (!delivered && std::chrono::steady_clock::now() < deadline) {
        pumpEvents(false);
        while (outputsReady_ > 0) delivered = takeOutput(output) || delivered;
        if (!delivered) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
}

void Encoder::pumpEvents(bool block) {
    while (true) {
        com_ptr<IMFMediaEvent> event;
        const HRESULT result = events_->GetEvent(block ? 0 : MF_EVENT_FLAG_NO_WAIT, event.put());
        if (result == MF_E_NO_EVENTS_AVAILABLE) return;
        check_hresult(result);
        MediaEventType type = MEUnknown;
        check_hresult(event->GetType(&type));
        if (type == METransformNeedInput) ++inputsWanted_;
        if (type == METransformHaveOutput) ++outputsReady_;
        if (type == MEError) {
            HRESULT status = E_FAIL;
            event->GetStatus(&status);
            check_hresult(FAILED(status) ? status : E_FAIL);
        }
        block = false;
    }
}

bool Encoder::takeOutput(const Output& output) {
    if (events_) --outputsReady_;
    const auto sample = processOutput(encoder_.get());
    if (!sample) return false;
    com_ptr<IMFMediaBuffer> buffer;
    check_hresult(sample->ConvertToContiguousBuffer(buffer.put()));
    BYTE* data = nullptr;
    DWORD length = 0;
    check_hresult(buffer->Lock(&data, nullptr, &length));
    Bytes frame(data, data + length);
    buffer->Unlock();

    const bool keyframe = MFGetAttributeUINT32(sample.get(), MFSampleExtension_CleanPoint, FALSE) != 0;
    if (keyframe && !startsWithParameterSet(frame, codec_)) {
        // This encoder keeps the headers a decoder needs apart from the picture.
        com_ptr<IMFMediaType> type;
        UINT8* header = nullptr;
        UINT32 size = 0;
        check_hresult(encoder_->GetOutputCurrentType(0, type.put()));
        if (SUCCEEDED(type->GetAllocatedBlob(MF_MT_MPEG_SEQUENCE_HEADER, &header, &size))) {
            frame.insert(frame.begin(), header, header + size);
            CoTaskMemFree(header);
        }
    }
    if (!frame.empty()) output(frame, keyframe);
    return true;
}
