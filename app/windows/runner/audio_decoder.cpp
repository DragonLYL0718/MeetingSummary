#include "audio_decoder.h"

#include <flutter/standard_method_codec.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <thread>
#include <vector>

using Microsoft::WRL::ComPtr;
using flutter::EncodableMap;
using flutter::EncodableValue;

namespace {

// The portable Windows build is installed by extracting its directory.
std::string InstallationId() {
  std::wstring path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!length || length >= path.size()) return {};
  const auto slash = path.rfind(L'\\', length);
  if (slash == std::wstring::npos || slash < 3) return {};
  path.resize(slash);
  HANDLE directory = CreateFileW(path.c_str(), FILE_READ_ATTRIBUTES,
                                 FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                 nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
  if (directory == INVALID_HANDLE_VALUE) return {};
  FILE_ID_INFO info{};
  const BOOL ok = GetFileInformationByHandleEx(directory, FileIdInfo, &info, sizeof(info));
  CloseHandle(directory);
  if (!ok || !info.VolumeSerialNumber) return {};
  std::string id = std::to_string(info.VolumeSerialNumber);
  bool hasFileId = false;
  for (const auto octet : info.FileId.Identifier) {
    if (octet) hasFileId = true;
    id += ":" + std::to_string(octet);
  }
  return hasFileId ? id : std::string{};
}

struct Outcome {
  std::unique_ptr<flutter::MethodResult<EncodableValue>> result;
  std::string error;
};

std::wstring Widen(const std::string& s) {
  if (s.empty()) return {};
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
  return w;
}

std::string HrMessage(const char* step, HRESULT hr) {
  char buf[96];
  snprintf(buf, sizeof(buf), "%s failed (0x%08lx)", step, static_cast<unsigned long>(hr));
  return buf;
}

// Downmixes interleaved float frames to mono and resamples them linearly to
// 16 kHz, buffer by buffer.
class Mono16k {
 public:
  Mono16k(UINT32 rate, UINT32 channels) : step_(rate / 16000.0), channels_(channels) {}

  void Push(const float* data, size_t frames, FILE* out) {
    if (frames == 0) return;
    mono_.resize(frames);
    for (size_t f = 0; f < frames; f++) {
      float sum = 0;
      for (UINT32 c = 0; c < channels_; c++) sum += data[f * channels_ + c];
      mono_[f] = sum / static_cast<float>(channels_);
    }
    pcm_.clear();
    while (pos_ < static_cast<double>(frames) - 1) {
      const auto i = static_cast<long long>(std::floor(pos_));
      const float t = static_cast<float>(pos_ - static_cast<double>(i));
      const float a = i < 0 ? prev_ : mono_[static_cast<size_t>(i)];
      float v = a + (mono_[static_cast<size_t>(i + 1)] - a) * t;
      v = v < -1.0f ? -1.0f : (v > 1.0f ? 1.0f : v);
      pcm_.push_back(static_cast<int16_t>(v * 32767));
      pos_ += step_;
    }
    pos_ -= static_cast<double>(frames);
    prev_ = mono_[frames - 1];
    fwrite(pcm_.data(), sizeof(int16_t), pcm_.size(), out);
  }

 private:
  double step_;
  UINT32 channels_;
  double pos_ = 0;    // next output position, in input frames from the start of this buffer
  float prev_ = 0;    // last frame of the previous buffer
  std::vector<float> mono_;
  std::vector<int16_t> pcm_;
};

constexpr DWORD kAudio = static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM);

std::string Decode(const std::wstring& src, const std::wstring& dst) {
  ComPtr<IMFSourceReader> reader;
  HRESULT hr = MFCreateSourceReaderFromURL(src.c_str(), nullptr, &reader);
  if (FAILED(hr)) return HrMessage("Opening the file", hr);
  reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE);
  if (FAILED(reader->SetStreamSelection(kAudio, TRUE))) return "No audio track in this file";

  ComPtr<IMFMediaType> want;
  MFCreateMediaType(&want);
  want->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
  want->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_Float);
  hr = reader->SetCurrentMediaType(kAudio, nullptr, want.Get());
  if (FAILED(hr)) return HrMessage("Finding a decoder", hr);
  ComPtr<IMFMediaType> got;
  hr = reader->GetCurrentMediaType(kAudio, &got);
  if (FAILED(hr)) return HrMessage("Reading the audio format", hr);
  const UINT32 rate = MFGetAttributeUINT32(got.Get(), MF_MT_AUDIO_SAMPLES_PER_SECOND, 0);
  const UINT32 channels = MFGetAttributeUINT32(got.Get(), MF_MT_AUDIO_NUM_CHANNELS, 0);
  if (rate == 0 || channels == 0) return "Unsupported audio format";

  FILE* out = nullptr;
  if (_wfopen_s(&out, dst.c_str(), L"wb") != 0 || !out) return "Could not write the converted audio";
  Mono16k mono(rate, channels);
  std::string error;
  while (true) {
    DWORD flags = 0;
    ComPtr<IMFSample> sample;
    hr = reader->ReadSample(kAudio, 0, nullptr, &flags, nullptr, &sample);
    if (FAILED(hr)) {
      error = HrMessage("Decoding", hr);
      break;
    }
    if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
    if (!sample) continue;
    ComPtr<IMFMediaBuffer> buffer;
    if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) continue;
    BYTE* data = nullptr;
    DWORD length = 0;
    if (SUCCEEDED(buffer->Lock(&data, nullptr, &length))) {
      mono.Push(reinterpret_cast<const float*>(data), length / (sizeof(float) * channels), out);
      buffer->Unlock();
    }
  }
  fclose(out);
  return error;
}

}  // namespace

AudioDecoder::AudioDecoder(flutter::BinaryMessenger* messenger, HWND window) : window_(window) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "meeting_summary/audio_decode", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "installationId") {
      const auto id = InstallationId();
      if (id.empty()) {
        result->Error("unavailable", "Cannot identify application directory");
      } else {
        result->Success(EncodableValue(id));
      }
      return;
    }
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    if (call.method_name() != "decode" || !args) {
      result->NotImplemented();
      return;
    }
    auto arg = [args](const char* key) {
      auto it = args->find(EncodableValue(key));
      const auto* s = it == args->end() ? nullptr : std::get_if<std::string>(&it->second);
      return s ? Widen(*s) : std::wstring();
    };
    auto* outcome = new Outcome{std::move(result), {}};
    std::thread([window = window_, outcome, src = arg("src"), dst = arg("dst")]() {
      const HRESULT co = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
      const HRESULT mf = MFStartup(MF_VERSION, MFSTARTUP_LITE);
      outcome->error = FAILED(mf) ? HrMessage("Starting Media Foundation", mf) : Decode(src, dst);
      if (SUCCEEDED(mf)) MFShutdown();
      if (SUCCEEDED(co)) CoUninitialize();
      PostMessage(window, kMessage, 0, reinterpret_cast<LPARAM>(outcome));
    }).detach();
  });
}

void AudioDecoder::Finish(LPARAM lparam) {
  std::unique_ptr<Outcome> outcome(reinterpret_cast<Outcome*>(lparam));
  if (outcome->error.empty()) {
    outcome->result->Success();
  } else {
    outcome->result->Error("failed", outcome->error);
  }
}
