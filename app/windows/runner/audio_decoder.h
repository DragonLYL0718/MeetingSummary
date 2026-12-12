#ifndef RUNNER_AUDIO_DECODER_H_
#define RUNNER_AUDIO_DECODER_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <string>

// Decodes an audio or video file into raw PCM16 mono 16 kHz with Media
// Foundation, on a worker thread, for importing recordings.
class AudioDecoder {
 public:
  // Posted to |window| when a decode has finished; lparam owns the outcome.
  static constexpr UINT kMessage = WM_APP + 0x52;

  AudioDecoder(flutter::BinaryMessenger* messenger, HWND window);

  // Replies to Dart. Call on the platform thread on |kMessage|.
  static void Finish(LPARAM lparam);

 private:
  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_AUDIO_DECODER_H_
