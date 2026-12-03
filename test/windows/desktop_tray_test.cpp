#include "../../windows/runner/desktop_tray.h"

#include <iostream>
#include <vector>

// 创建隐藏的真实 HWND，替换通知区注册，验证消息行为而不操作用户的托盘或 Explorer。
int main() {
  WNDCLASSW cls = {};
  cls.lpfnWndProc = DefWindowProcW;
  cls.hInstance = GetModuleHandleW(nullptr);
  cls.lpszClassName = L"NetPouchDesktopTrayTest";
  RegisterClassW(&cls);
  const HWND hidden_parent = CreateWindowW(cls.lpszClassName, L"测试宿主", WS_OVERLAPPEDWINDOW,
      0, 0, 100, 100, nullptr, nullptr, cls.hInstance, nullptr);
  auto create = [&]() {
    return CreateWindowW(cls.lpszClassName, L"托盘测试", WS_CHILD,
                         0, 0, 100, 100, hidden_parent, nullptr, cls.hInstance, nullptr);
  };
  auto shown = [](HWND handle) { return (GetWindowLongPtrW(handle, GWL_STYLE) & WS_VISIBLE) != 0; };
  int failures = 0;
  auto check = [&](bool value, const char* name) {
    if (!value) { std::cerr << name << std::endl; ++failures; }
  };
  const HICON icon = LoadIconW(nullptr, IDI_APPLICATION);
  HWND window = create();
  check(window != nullptr, "创建测试窗口失败");
  int exits = 0;
  bool available = true;
  std::vector<DWORD> operations;
  {
    DesktopTray tray(window, icon, [&]() { ++exits; }, [&](DWORD op, PNOTIFYICONDATAW data) {
      operations.push_back(op);
      check(data->hWnd == window && data->uID == 1, "托盘身份不一致");
      if (op == NIM_SETVERSION) check(data->uVersion == NOTIFYICON_VERSION_4, "回调版本不正确");
      return available ? TRUE : FALSE;
    });
    check(tray.Initialize(), "初始化失败");
    check(tray.Initialize() && operations.size() == 2, "重复初始化创建了多余图标");
    check(tray.HandleMessage(WM_CLOSE, 0, 0).has_value() && IsWindow(window), "普通关闭销毁了窗口");
    check(!shown(window), "普通关闭未隐藏窗口");
    // 子窗口的宿主始终隐藏，仅检查显示状态标记，不展示交互窗口。
    tray.HandleMessage(DesktopTray::kCallback, 0, MAKELPARAM(NIN_KEYSELECT, 1));
    check(shown(window), "键盘激活未恢复窗口");
    ShowWindow(window, SW_HIDE);
    available = false;
    tray.HandleMessage(RegisterWindowMessageW(L"TaskbarCreated"), 0, 0);
    check(!tray.ready() && shown(window), "托盘重建失败未恢复可达窗口");
    check(!tray.HandleMessage(WM_CLOSE, 0, 0).has_value(), "托盘失败后仍拦截关闭");
    ShowWindow(window, SW_HIDE);
    available = true;
    check(tray.Initialize(), "托盘恢复失败");
    tray.RequestExit(); tray.RequestExit();
    check(exits == 1 && IsWindow(window), "重复请求退出或清理前提前销毁窗口");
    check(!tray.HandleMessage(DesktopTray::kFinishExit, 0, 0).has_value(), "未清理就允许退出");
    check(tray.CompleteExit(), "无法投递完成退出消息");
    tray.HandleMessage(DesktopTray::kFinishExit, 0, 0);
    check(!IsWindow(window), "清理后未销毁窗口");
    check(operations.back() == NIM_DELETE, "销毁前未移除图标");
  }
  window = create();
  {
    DesktopTray tray(window, icon, []() {}, [](DWORD, PNOTIFYICONDATAW) { return FALSE; });
    check(!tray.Initialize(), "注册失败却报告成功");
    check(!tray.HandleMessage(WM_CLOSE, 0, 0).has_value(), "注册失败后隐藏了窗口");
  }
  DestroyWindow(window);
  window = create();
  operations.clear();
  {
    DesktopTray tray(window, icon, []() {}, [&](DWORD op, PNOTIFYICONDATAW) {
      operations.push_back(op); return op == NIM_SETVERSION ? FALSE : TRUE;
    });
    check(!tray.Initialize() && operations.back() == NIM_DELETE, "版本设置失败未撤销注册");
  }
  DestroyWindow(window);
  DestroyWindow(hidden_parent);
  UnregisterClassW(cls.lpszClassName, cls.hInstance);
  std::cout << (failures == 0 ? "托盘消息检查通过" : "托盘消息检查失败") << std::endl;
  return failures == 0 ? 0 : 1;
}
