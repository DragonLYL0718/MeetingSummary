#include "updates.h"

#include <windows.h>

#include <filesystem>
#include <iostream>

// Only run by test-installer.ps1 in a clean Windows CI account.
int wmain(int argc, wchar_t** argv) {
  if (argc != 5) return 1;
  // Use GetTempPathW like path_provider_windows. PowerShell and .NET can
  // expand a short user profile name, changing the path Dart would provide.
  wchar_t temp[MAX_PATH];
  const DWORD count = GetTempPathW(MAX_PATH, temp);
  if (!count || count >= MAX_PATH) return 1;
  const auto staging = std::filesystem::path(temp) / L"meeting-summary-updates";
  const auto setup = staging / L"MeetingSummary-Setup-x64.exe";
  if (!CreateDirectoryW(staging.c_str(), nullptr) ||
      !CopyFileW(argv[1], setup.c_str(), TRUE)) {
    std::cerr << "Cannot stage installer in a fresh directory: " << GetLastError() << '\n';
    return 1;
  }
  const std::string path = setup.u8string();
  const std::string sha = std::filesystem::path(argv[2]).u8string();
  const std::string version = std::filesystem::path(argv[3]).u8string();
  const int build = std::stoi(argv[4]);
  const auto rejected = [](const std::string& result, const char* expected) {
    if (result == expected) return true;
    std::cerr << "Expected '" << expected << "', got '" << result << "'\n";
    return false;
  };
  if (updates::CurrentVersion() != "0.0.0" ||
      !rejected(updates::StartInstaller(path, sha, version, 0), "Invalid update metadata") ||
      !rejected(updates::StartInstaller(path + ".bak", sha, version, build), "Invalid setup path") ||
      !rejected(updates::StartInstaller(path, std::string(64, '0'), version, build),
                "Setup verification failed") ||
      !rejected(updates::StartInstaller(path, sha, "invalid", build), "Setup version mismatch")) {
    return 1;
  }
  if (!CreateMutexW(nullptr, FALSE, updates::kRunningMutex)) return 1;
  const auto error = updates::StartInstaller(path, sha, version, build);
  if (!error.empty()) {
    std::cerr << error << '\n';
    return 1;
  }
  // Simulate the old app completing shutdown with the mutex still held.
  Sleep(2000);
  return 0;
}
