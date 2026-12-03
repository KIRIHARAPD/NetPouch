#include "desktop_tray.h"

#include <utility>

DesktopTray::DesktopTray(HWND window, HICON icon,
                         std::function<void()> request_exit, Notify notify)
    : window_(window), icon_(icon), request_exit_(std::move(request_exit)),
      notify_(std::move(notify)),
      taskbar_created_(RegisterWindowMessageW(L"TaskbarCreated")) {}

DesktopTray::~DesktopTray() { Remove(); }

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
    if (event == NIN_SELECT || event == NIN_KEYSELECT || event == WM_LBUTTONDBLCLK) Show();
    if (event == WM_CONTEXTMENU) Menu();
    return 0;
  }
  return std::nullopt;
}
