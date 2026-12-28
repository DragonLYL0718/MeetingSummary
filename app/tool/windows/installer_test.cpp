#include "updates.h"

#include <windows.h>

#include <filesystem>
#include <iostream>

// Only run by test-installer.ps1 in a clean Windows CI account.
int wmain(int argc, wchar_t** argv) {
  if (argc != 5) return 1;
  const std::string path = std::filesystem::path(argv[1]).u8string();
  const std::string sha = std::filesystem::path(argv[2]).u8string();
  const std::string version = std::filesystem::path(argv[3]).u8string();
  const int build = std::stoi(argv[4]);
  if (updates::CurrentVersion() != "0.0.0" ||
      updates::StartInstaller(path, sha, version, 0).empty() ||
      updates::StartInstaller(path + ".bak", sha, version, build).empty() ||
      updates::StartInstaller(path, std::string(64, '0'), version, build).empty() ||
      updates::StartInstaller(path, sha, "invalid", build).empty()) {
    std::cerr << "An invalid update was accepted\n";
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
