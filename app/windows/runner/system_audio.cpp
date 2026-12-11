#include "system_audio.h"

#include <audioclient.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/standard_method_codec.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

#include <cstdio>

using Microsoft::WRL::ComPtr;

namespace {

std::string HrMessage(const char* step, HRESULT hr) {
  char buf[96];
  snprintf(buf, sizeof(buf), "%s failed (0x%08lx)", step, static_cast<unsigned long>(hr));
  return buf;
}

}  // namespace

SystemAudio::SystemAudio(flutter::BinaryMessenger* messenger, HWND window) : window_(window) {
  const auto& codec = flutter::StandardMethodCodec::GetInstance();
  control_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "meeting_summary/system_audio", &codec);
  control_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "start") {
      std::string error;
      if (Start(&error)) {
        result->Success();
      } else {
        result->Error("failed", error);
      }
    } else if (call.method_name() == "stop") {
      Stop();
      result->Success();
    } else {
      result->NotImplemented();
    }
  });

  pcm_ = std::make_unique<flutter::EventChannel<flutter::EncodableValue>>(
      messenger, "meeting_summary/system_audio/pcm", &codec);
  pcm_->SetStreamHandler(std::make_unique<flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
      [this](const flutter::EncodableValue*,
             std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&& events)
          -> std::unique_ptr<flutter::StreamHandlerError<flutter::EncodableValue>> {
        sink_ = std::move(events);
        return nullptr;
      },
      [this](const flutter::EncodableValue*)
          -> std::unique_ptr<flutter::StreamHandlerError<flutter::EncodableValue>> {
        sink_ = nullptr;
        return nullptr;
      }));
}

SystemAudio::~SystemAudio() { Stop(); }

bool SystemAudio::Start(std::string* error) {
  Stop();
  running_ = true;
  auto started = std::make_shared<std::promise<std::string>>();
  auto result = started->get_future();
  thread_ = std::thread(&SystemAudio::Run, this, started);
  *error = result.get();
  if (error->empty()) return true;
  Stop();
  return false;
}

void SystemAudio::Stop() {
  running_ = false;
  if (thread_.joinable()) thread_.join();
  std::lock_guard<std::mutex> lock(mutex_);
  pending_.clear();
}

void SystemAudio::Flush() {
  std::vector<uint8_t> data;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    data.swap(pending_);
    posted_ = false;
  }
  if (sink_ && !data.empty()) sink_->Success(flutter::EncodableValue(std::move(data)));
}

void SystemAudio::Run(std::shared_ptr<std::promise<std::string>> started) {
  CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  // Reopen when the default output device changes (for example, headphones plugged in).
  for (bool first = true; running_; first = false) {
    if (!Capture(first, started)) break;
    Sleep(200);
  }
  CoUninitialize();
}

// Captures until stopped or the device goes away. Returns false on a startup failure.
bool SystemAudio::Capture(bool first, std::shared_ptr<std::promise<std::string>> started) {
  auto fail = [&](const char* step, HRESULT hr) {
    if (first) started->set_value(HrMessage(step, hr));
    return !first;
  };

  ComPtr<IMMDeviceEnumerator> enumerator;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                                IID_PPV_ARGS(&enumerator));
  if (FAILED(hr)) return fail("MMDeviceEnumerator", hr);
  ComPtr<IMMDevice> device;
  hr = enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device);
  if (FAILED(hr)) return fail("GetDefaultAudioEndpoint", hr);
  ComPtr<IAudioClient> client;
  hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                        reinterpret_cast<void**>(client.GetAddressOf()));
  if (FAILED(hr)) return fail("IAudioClient", hr);

  // The audio engine converts its mix format to the format Dart expects.
  WAVEFORMATEX format{};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = 1;
  format.nSamplesPerSec = 16000;
  format.wBitsPerSample = 16;
  format.nBlockAlign = 2;
  format.nAvgBytesPerSec = 32000;
  hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED,
                          AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                              AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                          2000000, 0, &format, nullptr);
  if (FAILED(hr)) return fail("IAudioClient::Initialize", hr);
  ComPtr<IAudioCaptureClient> capture;
  hr = client->GetService(IID_PPV_ARGS(&capture));
  if (FAILED(hr)) return fail("IAudioCaptureClient", hr);
  hr = client->Start();
  if (FAILED(hr)) return fail("IAudioClient::Start", hr);
  if (first) started->set_value("");

  while (running_) {
    Sleep(10);
    UINT32 packet = 0;
    while (SUCCEEDED(hr = capture->GetNextPacketSize(&packet)) && packet > 0) {
      BYTE* data = nullptr;
      UINT32 frames = 0;
      DWORD flags = 0;
      hr = capture->GetBuffer(&data, &frames, &flags, nullptr, nullptr);
      if (FAILED(hr)) break;
      {
        std::lock_guard<std::mutex> lock(mutex_);
        if (flags & AUDCLNT_BUFFERFLAGS_SILENT) {
          pending_.insert(pending_.end(), frames * 2, 0);
        } else {
          pending_.insert(pending_.end(), data, data + frames * 2);
        }
      }
      capture->ReleaseBuffer(frames);
    }
    if (FAILED(hr)) break;  // device invalidated: reopen
    bool waiting;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      waiting = !pending_.empty();
    }
    if (waiting && !posted_.exchange(true)) PostMessage(window_, kMessage, 0, 0);
  }
  client->Stop();
  return true;
}
