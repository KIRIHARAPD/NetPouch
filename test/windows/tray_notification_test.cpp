#include "../../windows/runner/desktop_tray.h"
#include <iostream>
#include <vector>

// 使用隐藏宿主和通知区替身，不展示实际系统通知或干扰用户前台窗口。
int main() {
  WNDCLASSW cls = {}; cls.lpfnWndProc = DefWindowProcW;
  cls.hInstance = GetModuleHandleW(nullptr); cls.lpszClassName = L"NetPouchNoticeTest";
  RegisterClassW(&cls);
  HWND parent = CreateWindowW(cls.lpszClassName, L"隐藏宿主", WS_OVERLAPPEDWINDOW, 0, 0, 100, 100,
      nullptr, nullptr, cls.hInstance, nullptr);
  HWND window = CreateWindowW(cls.lpszClassName, L"通知测试", WS_CHILD, 0, 0, 100, 100,
      parent, nullptr, cls.hInstance, nullptr);
  int failures = 0, unavailable = 0, modifications = 0;
  bool background = true;
  std::vector<std::pair<std::string, bool>> events;
  auto check = [&](bool ok, const char* name) { if (!ok) { failures++; std::cerr << name << std::endl; } };
  {
    DesktopTray tray(window, LoadIconW(nullptr, IDI_APPLICATION), []() {}, [&](DWORD op, PNOTIFYICONDATAW data) {
      if (op == NIM_MODIFY && data->szInfo[0] != 0) {
        modifications++;
        check((data->uFlags & NIF_REALTIME) != 0, "通知不能排入系统旧队列");
        check((data->dwInfoFlags & NIIF_RESPECT_QUIET_TIME) != 0, "必须尊重系统安静时段");
        check(data->szInfo[254] == 0, "截断位置不能遗留半个代理对");
      }
      return TRUE;
    });
    tray.SetNotificationCallbacks([&](const std::string& id, bool clicked) { events.emplace_back(id, clicked); },
        [&]() { unavailable++; }, [&]() { return background; });
    check(tray.Initialize(), "初始化失败");
    background = false;
    check(tray.NotifyTransfer("记录甲", L"完成", L"文件") == "skipped" && modifications == 0, "前台不应发送通知");
    background = true;
    const std::wstring long_body = std::wstring(254, L'文') + L"\U0001F600";
    check(tray.NotifyTransfer("记录甲", L"文件已保存", long_body) == "shown", "后台通知未提交");
    check(tray.NotifyTransfer("记录乙", L"完成", L"文件") == "busy", "旧回调结束前不能替换任务");
    tray.ClearNotification();
    check(tray.NotifyTransfer("记录乙", L"完成", L"文件") == "busy", "撤回后仍应等待旧回调");
    tray.HandleMessage(DesktopTray::kCallback, 0, MAKELPARAM(NIN_BALLOONUSERCLICK, 1));
    check(events.size() == 1 && events.back().first == "记录甲" && !events.back().second, "撤回后的迟到点击不得导航");
    check(tray.NotifyTransfer("记录乙", L"文件已保存", long_body) == "shown", "旧回调结束后不能提交新通知");
    tray.HandleMessage(DesktopTray::kCallback, 0, MAKELPARAM(NIN_BALLOONUSERCLICK, 1));
    check(events.size() == 2 && events.back().first == "记录乙" && events.back().second, "点击路由没有对应正确记录");
    check(tray.NotifyTransfer("记录丙", L"完成", long_body) == "shown", "第三条通知未提交");
    tray.HandleMessage(RegisterWindowMessageW(L"TaskbarCreated"), 0, 0);
    check(unavailable == 1, "重建时必须使无法确认归属的通知失效");
    tray.HandleMessage(DesktopTray::kCallback, 0, MAKELPARAM(NIN_BALLOONUSERCLICK, 1));
    check(events.size() == 2 && tray.NotifyTransfer("记录丁", L"完成", long_body) == "unavailable", "重建后的旧点击不能对应其他任务");
  }
  DestroyWindow(window); DestroyWindow(parent); UnregisterClassW(cls.lpszClassName, cls.hInstance);
  std::cout << (failures ? "托盘通知检查失败" : "托盘通知检查通过") << std::endl;
  return failures ? 1 : 0;
}
