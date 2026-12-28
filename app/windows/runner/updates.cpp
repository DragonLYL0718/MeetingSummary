#include "updates.h"

#include <windows.h>
#include <bcrypt.h>

#include <algorithm>
#include <array>
#include <memory>
#include <vector>

namespace updates {
namespace {

// Match path_provider_windows. No caller-supplied strings are passed to a
// command interpreter, to CreateProcess, or to the installer as switches.
std::wstring InstallerPath(std::string requested, std::wstring* directory) {
  wchar_t temp[MAX_PATH];
  const DWORD count = GetTempPathW(MAX_PATH, temp);
  if (!count || count >= MAX_PATH || temp[1] != L':' || temp[2] != L'\\') return {};
  *directory = std::wstring(temp) + L"meeting-summary-updates";
  const auto path = *directory + L"\\MeetingSummary-Setup-x64.exe";
  std::replace(requested.begin(), requested.end(), '/', '\\');
  if (requested.empty() || requested.size() >= MAX_PATH * 4) return {};
  std::wstring input(requested.size(), L'\0');
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, requested.data(),
                                         static_cast<int>(requested.size()), input.data(),
                                         static_cast<int>(input.size()));
  if (!length) return {};
  input.resize(length);
  return input == path ? path : std::wstring();
}

struct HandleCloser {
  void operator()(HANDLE handle) const { CloseHandle(handle); }
};
using File = std::unique_ptr<void, HandleCloser>;

File Lock(const std::wstring& path, bool directory) {
  const HANDLE raw = CreateFileW(
      path.c_str(), directory ? FILE_READ_ATTRIBUTES : GENERIC_READ,
      directory ? FILE_SHARE_READ | FILE_SHARE_WRITE : FILE_SHARE_READ,
      nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT |
          (directory ? FILE_FLAG_BACKUP_SEMANTICS : FILE_FLAG_SEQUENTIAL_SCAN), nullptr);
  if (raw == INVALID_HANDLE_VALUE) return {};
  File handle(raw);
  BY_HANDLE_FILE_INFORMATION info{};
  if (GetFileType(raw) != FILE_TYPE_DISK || !GetFileInformationByHandle(raw, &info) ||
      (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) ||
      ((info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) != directory) {
    return {};
  }
  return handle;
}

bool MatchesHash(HANDLE file, const std::string& expected) {
  LARGE_INTEGER size{};
  if (!GetFileSizeEx(file, &size) || size.QuadPart < 1 || size.QuadPart > 1024LL * 1024 * 1024) {
    return false;
  }
  BCRYPT_HASH_HANDLE hash = nullptr;
  if (!BCRYPT_SUCCESS(BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &hash,
                                       nullptr, 0, nullptr, 0, 0))) return false;
  std::array<BYTE, 65536> buffer;
  std::array<BYTE, 32> digest;
  bool success = false;
  DWORD count;
  while (ReadFile(file, buffer.data(), static_cast<DWORD>(buffer.size()), &count, nullptr)) {
    if (count == 0) {
      success = BCRYPT_SUCCESS(BCryptFinishHash(hash, digest.data(),
                                                static_cast<ULONG>(digest.size()), 0));
      break;
    }
    if (!BCRYPT_SUCCESS(BCryptHashData(hash, buffer.data(), count, 0))) break;
  }
  BCryptDestroyHash(hash);
  if (!success) return false;
  constexpr char hex[] = "0123456789abcdef";
  std::string actual;
  for (const BYTE value : digest) {
    actual += hex[value >> 4];
    actual += hex[value & 15];
  }
  return actual == expected;
}

bool MatchesVersion(const std::wstring& path, const std::string& version, int64_t build) {
  DWORD ignored = 0;
  const DWORD size = GetFileVersionInfoSizeW(path.c_str(), &ignored);
  if (!size) return false;
  std::vector<BYTE> data(size);
  void* value = nullptr;
  UINT length = 0;
  if (!GetFileVersionInfoW(path.c_str(), 0, size, data.data()) ||
      !VerQueryValueW(data.data(), L"\\", &value, &length) ||
      length < sizeof(VS_FIXEDFILEINFO)) return false;
  const auto* info = static_cast<const VS_FIXEDFILEINFO*>(value);
  const std::array<WORD, 3> release{HIWORD(info->dwFileVersionMS), LOWORD(info->dwFileVersionMS),
                                    HIWORD(info->dwFileVersionLS)};
  constexpr std::array<WORD, 3> current{FLUTTER_VERSION_MAJOR, FLUTTER_VERSION_MINOR,
                                       FLUTTER_VERSION_PATCH};
  return info->dwSignature == VS_FFI_SIGNATURE && release > current &&
         LOWORD(info->dwFileVersionLS) == build &&
         version == std::to_string(release[0]) + "." + std::to_string(release[1]) +
                        "." + std::to_string(release[2]);
}

}  // namespace

std::string StartInstaller(const std::string& path, const std::string& sha256,
                           const std::string& version, int64_t build) {
  if (build <= FLUTTER_VERSION_BUILD || build > 65535 || sha256.size() != 64) {
    return "Invalid update metadata";
  }
  std::wstring directory;
  const auto installer = InstallerPath(path, &directory);
  if (installer.empty()) return "Invalid setup path";
  // Pin both directory and file until CreateProcess has opened the image.
  const auto folder = Lock(directory, true);
  if (!folder) return "Cannot lock setup folder";
  const auto file = Lock(installer, false);
  if (!file || !MatchesHash(file.get(), sha256)) return "Setup verification failed";
  if (!MatchesVersion(installer, version, build)) return "Setup version mismatch";

  std::wstring command = L"\"" + installer + L"\" /SP- /SILENT /NORESTART /UPDATE=1";
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(installer.c_str(), command.data(), nullptr, nullptr, FALSE, 0,
                      nullptr, nullptr, &startup, &process)) {
    return "Could not start setup";
  }
  CloseHandle(process.hThread);
  CloseHandle(process.hProcess);
  return {};
}

}  // namespace updates
