#ifndef RUNNER_UPDATES_H_
#define RUNNER_UPDATES_H_

#include <cstdint>
#include <string>

namespace updates {

inline constexpr wchar_t kRunningMutex[] = L"MeetingSummary.App.Running";

// These macros are also the source of the runner's VERSIONINFO resource.
inline std::string CurrentVersion() {
  return std::to_string(FLUTTER_VERSION_MAJOR) + "." +
         std::to_string(FLUTTER_VERSION_MINOR) + "." +
         std::to_string(FLUTTER_VERSION_PATCH);
}

// Dart authenticates the manifest and asks the user before calling this.
// Returns an empty string only after starting the verified setup program.
std::string StartInstaller(const std::string& path, const std::string& sha256,
                           const std::string& version, int64_t build);

}  // namespace updates

#endif  // RUNNER_UPDATES_H_
