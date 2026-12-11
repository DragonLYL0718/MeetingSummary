#ifndef RUNNER_SYSTEM_AUDIO_H_
#define RUNNER_SYSTEM_AUDIO_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/event_channel.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <future>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// Streams what Windows is playing to Dart as PCM16 mono 16 kHz, using WASAPI
// loopback on the default output device.
class SystemAudio {
 public:
  // Posted to |window| when captured audio is waiting to be sent to Dart.
  static constexpr UINT kMessage = WM_APP + 0x51;

  SystemAudio(flutter::BinaryMessenger* messenger, HWND window);
  ~SystemAudio();

  // Sends pending audio to Dart. Call on the platform thread on |kMessage|.
  void Flush();

 private:
  bool Start(std::string* error);
  void Stop();
  void Run(std::shared_ptr<std::promise<std::string>> started);
  bool Capture(bool first, std::shared_ptr<std::promise<std::string>> started);

  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> control_;
  std::unique_ptr<flutter::EventChannel<flutter::EncodableValue>> pcm_;
  std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> sink_;
  std::thread thread_;
  std::atomic<bool> running_{false};
  std::atomic<bool> posted_{false};
  std::mutex mutex_;
  std::vector<uint8_t> pending_;
};

#endif  // RUNNER_SYSTEM_AUDIO_H_
