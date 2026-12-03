#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <windows.h>
#include <functional>
#include <optional>
#include <string>

enum class InstanceClaim { primary, activated, busy, error };

// 按当前用户、会话和实际目录标识协调窗口；身份文件锁仍是数据写入的最后保护。
class SingleInstance {
 public:
  SingleInstance(HWND window, std::function<void()> activate);
  ~SingleInstance();
  InstanceClaim Claim(const std::wstring& directory, DWORD timeout_ms = 5000);
  void BeginClosing() { closing_ = true; }
  std::optional<LRESULT> HandleMessage(UINT message);
  static std::optional<std::wstring> DirectoryKey(const std::wstring& directory);

 private:
  HWND window_;
  std::function<void()> activate_;
  HANDLE mutex_ = nullptr;
  HANDLE folder_ = INVALID_HANDLE_VALUE;
  bool owns_ = false;
  bool closing_ = false;
  std::wstring key_;
  UINT message_;
};

#endif
