#include "single_instance.h"
#include <sddl.h>
#include <iomanip>
#include <sstream>
#include <utility>
#include <vector>

namespace {
struct Candidate { const wchar_t* key; HWND window = nullptr; };
BOOL CALLBACK FindCandidate(HWND window, LPARAM context) {
  auto* candidate = reinterpret_cast<Candidate*>(context);
  if (GetPropW(window, candidate->key) == reinterpret_cast<HANDLE>(1)) {
    candidate->window = window;
    return FALSE;
  }
  return TRUE;
}
}

SingleInstance::SingleInstance(HWND window, std::function<void()> activate)
    : window_(window), activate_(std::move(activate)),
      message_(RegisterWindowMessageW(L"NetPouch.ActivateInstance.v1")) {}

SingleInstance::~SingleInstance() {
  if (owns_) {
    RemovePropW(window_, key_.c_str());
    ReleaseMutex(mutex_);
  }
  if (mutex_) CloseHandle(mutex_);
  if (folder_ != INVALID_HANDLE_VALUE) CloseHandle(folder_);
}

namespace {
HANDLE OpenDirectory(const std::wstring& directory) {
  return CreateFileW(directory.c_str(), FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
}
std::optional<std::wstring> KeyForHandle(HANDLE folder) {
  FILE_ID_INFO info = {};
  const bool identified = GetFileInformationByHandleEx(folder, FileIdInfo, &info, sizeof(info)) != FALSE;
  // 卷 GUID 区分同机卷，文件 ID 识别大小写、路径别名及目录改名后的同一目录。
  std::vector<wchar_t> path(32768);
  const DWORD length = GetFinalPathNameByHandleW(folder, path.data(), static_cast<DWORD>(path.size()), VOLUME_NAME_GUID);
  if (!identified || length == 0 || length >= path.size()) return std::nullopt;
  bool nonzero = false;
  for (const BYTE value : info.FileId.Identifier) nonzero = nonzero || value != 0;
  if (!nonzero) return std::nullopt;
  std::wstring physical(path.data(), length);
  const auto end = physical.find(L'}');
  if (physical.rfind(L"\\\\?\\Volume{", 0) != 0 || end == std::wstring::npos || end <= 11) return std::nullopt;
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return std::nullopt;
  DWORD needed = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &needed);
  std::vector<BYTE> buffer(needed);
  const bool queried = GetTokenInformation(token, TokenUser, buffer.data(), needed, &needed) != FALSE;
  CloseHandle(token);
  if (!queried) return std::nullopt;
  LPWSTR sid = nullptr;
  if (!ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER*>(buffer.data())->User.Sid, &sid)) return std::nullopt;
  std::wostringstream key;
  key << L"Local\\NetPouch.Instance.v1." << sid << L'.' << physical.substr(11, end - 11) << L'.';
  LocalFree(sid);
  key << std::hex << std::setfill(L'0');
  for (const BYTE value : info.FileId.Identifier) key << std::setw(2) << static_cast<unsigned>(value);
  return key.str();
}
}

std::optional<std::wstring> SingleInstance::DirectoryKey(const std::wstring& directory) {
  const HANDLE folder = OpenDirectory(directory);
  if (folder == INVALID_HANDLE_VALUE) return std::nullopt;
  const auto key = KeyForHandle(folder);
  CloseHandle(folder);
  return key;
}

InstanceClaim SingleInstance::Claim(const std::wstring& directory, DWORD timeout_ms) {
  if (closing_) return InstanceClaim::busy;
  if (owns_) {
    const auto key = DirectoryKey(directory);
    return key && *key == key_ ? InstanceClaim::primary : InstanceClaim::error;
  }
  // 保留同一目录句柄，避免所有者存活期间文件 ID 被回收后误激活其他目录。
  if (folder_ != INVALID_HANDLE_VALUE) CloseHandle(folder_);
  folder_ = OpenDirectory(directory);
  if (folder_ == INVALID_HANDLE_VALUE) return InstanceClaim::error;
  const auto key = KeyForHandle(folder_);
  if (!key || message_ == 0) return InstanceClaim::error;
  if (mutex_) { CloseHandle(mutex_); mutex_ = nullptr; }
  key_ = *key;
  mutex_ = CreateMutexW(nullptr, FALSE, key_.c_str());
  if (!mutex_) return InstanceClaim::error;
  const ULONGLONG until = GetTickCount64() + timeout_ms;
  do {
    const DWORD wait = WaitForSingleObject(mutex_, 0);
    if (wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED) {
      owns_ = true;
      if (!SetPropW(window_, key_.c_str(), reinterpret_cast<HANDLE>(1))) {
        owns_ = false; ReleaseMutex(mutex_); return InstanceClaim::error;
      }
      return InstanceClaim::primary;
    }
    if (wait != WAIT_TIMEOUT) return InstanceClaim::error;
    Candidate candidate{key_.c_str()};
    EnumWindows(FindCandidate, reinterpret_cast<LPARAM>(&candidate));
    if (candidate.window) {
      DWORD process = 0;
      GetWindowThreadProcessId(candidate.window, &process);
      AllowSetForegroundWindow(process);
      DWORD_PTR accepted = 0;
      const auto remaining = until > GetTickCount64() ? until - GetTickCount64() : 1;
      if (SendMessageTimeoutW(candidate.window, message_, 0, 0,
          SMTO_ABORTIFHUNG | SMTO_BLOCK, static_cast<UINT>(remaining < 200 ? remaining : 200), &accepted) && accepted == 1) {
        return InstanceClaim::activated;
      }
    }
    // 对方可能刚获得所有权、尚未发布窗口，也可能正在退出；等待有界且不接管活动实例。
    if (GetTickCount64() >= until) break;
    Sleep(25);
  } while (GetTickCount64() < until);
  return InstanceClaim::busy;
}

std::optional<LRESULT> SingleInstance::HandleMessage(UINT message) {
  if (message != message_ || !owns_) return std::nullopt;
  if (closing_) return 2;
  activate_();
  return 1;
}
