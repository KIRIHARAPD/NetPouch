#include "desktop_tray.h"

#include <utility>
#include <algorithm>

namespace {
template <size_t N>
void CopyNotice(wchar_t (&target)[N], const std::wstring& text) {
  size_t size = std::min(text.size(), N - 1);
  if (size > 0 && text[size - 1] >= 0xD800 && text[size - 1] <= 0xDBFF) --size;
  std::copy_n(text.data(), size, target);
  target[size] = L'\0';
}
}

DesktopTray::DesktopTray(HWND window, HICON icon,
                         std::function<void()> request_exit, Notify notify)
    : window_(window), icon_(icon), request_exit_(std::move(request_exit)),
      notify_(std::move(notify)),
      taskbar_created_(RegisterWindowMessageW(L"TaskbarCreated")) {}

DesktopTray::~DesktopTray() { Remove(); }

void DesktopTray::SetNotificationCallbacks(std::function<void(const std::string&, bool)> finished,
    std::function<void()> unavailable, std::function<bool()> background) {
  notice_finished_ = std::move(finished);
  notice_unavailable_ = std::move(unavailable);
  background_ = std::move(background);
}

std::string DesktopTray::NotifyTransfer(const std::string& id,
    const std::wstring& title, const std::wstring& body) {
  if (!ready_ || notice_broken_ || exit_pending_) return "unavailable";
  DWORD foreground_process = 0;
  GetWindowThreadProcessId(GetForegroundWindow(), &foreground_process);
  // 系统文件选择器等自有窗口也属于应用前台，不能只比较主窗口句柄。
  const bool background = background_ ? background_() : foreground_process != GetCurrentProcessId();
  if (!background) return "skipped";
  // Shell 的气泡回调没有独立通知 ID；上条未结束前绝不替换成另一个任务。
  if (!notice_id_.empty()) return "busy";
  if (id.empty() || id.size() > 64) return "failed";
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data); data.hWnd = window_; data.uID = 1;
  data.uFlags = NIF_INFO | NIF_REALTIME;
  data.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
  CopyNotice(data.szInfoTitle, title); CopyNotice(data.szInfo, body);
  notice_id_ = id; notice_cancelled_ = false;
  if (notify_(NIM_MODIFY, &data)) return "shown";
  notice_id_.clear(); return "failed";
}

void DesktopTray::ClearNotification() {
  if (notice_id_.empty()) return;
  // 撤回后保留旧 ID 作为墓碑直到终止回调，防止迟到点击对应到新的任务。
  notice_cancelled_ = true;
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data); data.hWnd = window_; data.uID = 1; data.uFlags = NIF_INFO;
  notify_(NIM_MODIFY, &data);
}

bool DesktopTray::Initialize() {
  requested_ = true;
  if (ready_) return true;
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = 1;
  data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kCallback;
  data.hIcon = icon_;
  wcscpy_s(data.szTip, L"NetPouch");
  if (!icon_ || !notify_(NIM_ADD, &data)) return false;
  data.uVersion = NOTIFYICON_VERSION_4;
  if (!notify_(NIM_SETVERSION, &data)) {
    notify_(NIM_DELETE, &data);
    return false;
  }
  ready_ = true;
  return true;
}

void DesktopTray::Remove() {
  if (!ready_) return;
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = 1;
  notify_(NIM_DELETE, &data);
  ready_ = false;
}

void DesktopTray::Show() {
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window_);
}

void DesktopTray::RequestExit() {
  if (exit_pending_) return;
  exit_pending_ = true;
  request_exit_();
}

void DesktopTray::CancelExit() {
  exit_pending_ = false;
  Show();
}

bool DesktopTray::CompleteExit() {
  // 消息在通道回复之后处理，避免销毁引擎时仍持有平台调用的返回对象。
  exit_ready_ = true;
  if (PostMessageW(window_, kFinishExit, 0, 0)) return true;
  exit_ready_ = false;
  return false;
}

void DesktopTray::Menu() {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, kShow, L"显示 NetPouch");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING | (exit_pending_ ? MF_GRAYED : 0), kExit,
              exit_pending_ ? L"正在退出" : L"退出程序");
  POINT cursor = {};
  GetCursorPos(&cursor);
  SetForegroundWindow(window_);
  const UINT command = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                      cursor.x, cursor.y, 0, window_, nullptr);
  DestroyMenu(menu);
  PostMessageW(window_, WM_NULL, 0, 0);
  if (command == kShow) Show();
  if (command == kExit) RequestExit();
}

std::optional<LRESULT> DesktopTray::HandleMessage(UINT message, WPARAM wparam,
                                                LPARAM lparam) {
  if (taskbar_created_ != 0 && message == taskbar_created_ && requested_) {
    if (!notice_id_.empty()) {
      // 重建期间回调归属不可再确认，本会话停止通知，避免旧点击误认新任务。
      notice_broken_ = true; notice_id_.clear();
      if (notice_unavailable_) notice_unavailable_();
    }
    // Explorer 重启会丢失图标；重新注册失败时显示窗口，始终保留可达入口。
    ready_ = false;
    if (!Initialize()) Show();
    return 0;
  }
  if (message == WM_CLOSE && ready_) {
    ShowWindow(window_, SW_HIDE);
    return 0;
  }
  if (message == kFinishExit && exit_ready_) {
    Remove();
    DestroyWindow(window_);
    return 0;
  }
  if (message == kCallback && ready_) {
    const UINT event = LOWORD(lparam);
    if (event == NIN_BALLOONUSERCLICK || event == NIN_BALLOONHIDE || event == NIN_BALLOONTIMEOUT) {
      if (!notice_id_.empty()) {
        const std::string id = std::exchange(notice_id_, "");
        const bool clicked = event == NIN_BALLOONUSERCLICK && !notice_cancelled_ && !exit_pending_;
        if (clicked) Show();
        if (notice_finished_) notice_finished_(id, clicked);
      }
      return 0;
    }
    if (event == NIN_SELECT || event == NIN_KEYSELECT || event == WM_LBUTTONDBLCLK) Show();
    if (event == WM_CONTEXTMENU) Menu();
    return 0;
  }
  return std::nullopt;
}
