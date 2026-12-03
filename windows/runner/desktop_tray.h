#ifndef RUNNER_DESKTOP_TRAY_H_
#define RUNNER_DESKTOP_TRAY_H_

#include <windows.h>
#include <shellapi.h>
#include <functional>
#include <optional>

// 托盘只负责窗口和菜单，不拥有网络或文件资源；退出必须先通知 Dart 清理。
class DesktopTray {
 public:
  using Notify = std::function<BOOL(DWORD, PNOTIFYICONDATAW)>;
  DesktopTray(HWND window, HICON icon, std::function<void()> request_exit,
              Notify notify = Shell_NotifyIconW);
  ~DesktopTray();
  bool Initialize();
  void Show();
  bool CompleteExit();
  void CancelExit();
  void RequestExit();
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);
  bool ready() const { return ready_; }

  static constexpr UINT kCallback = WM_APP + 51;
  static constexpr UINT kFinishExit = WM_APP + 52;
  static constexpr UINT kShow = 41001;
  static constexpr UINT kExit = 41002;

 private:
  void Remove();
  void Menu();
  HWND window_;
  HICON icon_;
  std::function<void()> request_exit_;
  Notify notify_;
  UINT taskbar_created_;
  bool requested_ = false;
  bool ready_ = false;
  bool exit_pending_ = false;
  bool exit_ready_ = false;
};

#endif
