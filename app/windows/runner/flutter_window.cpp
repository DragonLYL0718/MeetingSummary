#include "flutter_window.h"

#include <optional>
#include <filesystem>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "updates.h"

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

void RegisterUpdates(flutter::BinaryMessenger* messenger) {
  flutter::MethodChannel<EncodableValue>(
      messenger, "meeting_summary/updates", &flutter::StandardMethodCodec::GetInstance())
      .SetMethodCallHandler([](const auto& call, auto result) {
        if (call.method_name() == "currentVersion") {
          result->Success(EncodableValue(EncodableMap{
              {EncodableValue("version"), EncodableValue(updates::CurrentVersion())},
              {EncodableValue("build"), EncodableValue(FLUTTER_VERSION_BUILD)},
          }));
          return;
        }
        if (call.method_name() != "install") {
          result->NotImplemented();
          return;
        }
        const auto* args = std::get_if<EncodableMap>(call.arguments());
        const auto field = [args](const char* key) -> const EncodableValue* {
          if (!args) return nullptr;
          auto it = args->find(EncodableValue(key));
          return it == args->end() ? nullptr : &it->second;
        };
        const auto* path = std::get_if<std::string>(field("path"));
        const auto* digest = std::get_if<std::string>(field("sha256"));
        const auto* version = std::get_if<std::string>(field("version"));
        const auto* number = field("build");
        const auto build = number ? number->TryGetLongValue() : std::nullopt;
        if (!path || !digest || !version || !build) {
          result->Error("invalid_update", "Invalid installer arguments");
          return;
        }
        const auto error = updates::StartInstaller(*path, *digest, *version, *build);
        if (error.empty()) {
          result->Success(EncodableValue("started"));
        } else {
          result->Error("install_failed", error);
        }
      });
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterUpdates(flutter_controller_->engine()->messenger());
  flutter::MethodChannel<flutter::EncodableValue>(
      flutter_controller_->engine()->messenger(), "meeting_summary/model_storage",
      &flutter::StandardMethodCodec::GetInstance())
      .SetMethodCallHandler([](const auto& call, auto result) {
        const auto* path = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
        if (call.method_name() != "freeBytes" || !path) {
          result->NotImplemented();
          return;
        }
        std::error_code error;
        const auto space = std::filesystem::space(std::filesystem::u8path(*path), error);
        if (error) result->Success();
        else result->Success(flutter::EncodableValue(static_cast<int64_t>(space.available)));
      });
  system_audio_ = std::make_unique<SystemAudio>(flutter_controller_->engine()->messenger(), GetHandle());
  audio_decoder_ = std::make_unique<AudioDecoder>(flutter_controller_->engine()->messenger(), GetHandle());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  system_audio_ = nullptr;
  audio_decoder_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case SystemAudio::kMessage:
      if (system_audio_) system_audio_->Flush();
      return 0;
    case AudioDecoder::kMessage:
      if (audio_decoder_) AudioDecoder::Finish(lparam);
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
