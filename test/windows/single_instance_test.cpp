#include "../../windows/runner/single_instance.h"
#include <iostream>
#include <utility>

namespace {
SingleInstance* coordinator = nullptr;
LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
  if (coordinator) {
    const auto result = coordinator->HandleMessage(message);
    if (result) return *result;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

// 事件仅连接本次测试创建的子进程；隐藏窗口只报告激活，不操作用户桌面。
struct Events {
  HANDLE ready, activated, stop, start, closing, closed_ready;
  explicit Events(const std::wstring& name) {
    ready = CreateEventW(nullptr, TRUE, FALSE, (name + L".ready").c_str());
    activated = CreateEventW(nullptr, TRUE, FALSE, (name + L".activated").c_str());
    stop = CreateEventW(nullptr, TRUE, FALSE, (name + L".stop").c_str());
    start = CreateEventW(nullptr, TRUE, FALSE, (name + L".start").c_str());
    closing = CreateEventW(nullptr, TRUE, FALSE, (name + L".closing").c_str());
    closed_ready = CreateEventW(nullptr, TRUE, FALSE, (name + L".closed_ready").c_str());
  }
  ~Events() { for (HANDLE handle : {ready, activated, stop, start, closing, closed_ready}) CloseHandle(handle); }
};
struct Child {
  HANDLE process;
  explicit Child(HANDLE handle) : process(handle) {}
  Child(const Child&) = delete;
  Child(Child&& other) noexcept : process(std::exchange(other.process, nullptr)) {}
  ~Child() {
    if (!process) return;
    // 只回收本测试 CreateProcess 返回的句柄，不查找或结束外部应用进程。
    if (WaitForSingleObject(process, 0) == WAIT_TIMEOUT) {
      TerminateProcess(process, 9); WaitForSingleObject(process, 3000);
    }
    CloseHandle(process);
  }
  bool Finished() const {
    DWORD code = 1;
    return process && WaitForSingleObject(process, 8000) == WAIT_OBJECT_0 && GetExitCodeProcess(process, &code) && code == 0;
  }
};
Child Spawn(const std::wstring& mode, const std::wstring& directory, const std::wstring& events, int expected = 0) {
  wchar_t executable[32768]; GetModuleFileNameW(nullptr, executable, 32768);
  // 参数均为测试生成的目录、事件名称和数字，不接受外部文本或末尾反斜线。
  std::wstring command = L"\"" + std::wstring(executable) + L"\" " + mode + L" \"" + directory + L"\" \"" + events + L"\" " + std::to_wstring(expected);
  STARTUPINFOW startup = {}; startup.cb = sizeof(startup);
  PROCESS_INFORMATION info = {};
  if (!CreateProcessW(executable, command.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW,
                      nullptr, nullptr, &startup, &info)) return Child(nullptr);
  CloseHandle(info.hThread);
  return Child(info.hProcess);
}

int Helper(int argc, wchar_t** argv) {
  if (argc != 5) return 10;
  const std::wstring mode = argv[1];
  Events events(argv[3]);
  WNDCLASSW cls = {}; cls.lpfnWndProc = WindowProc; cls.hInstance = GetModuleHandleW(nullptr);
  cls.lpszClassName = L"NetPouchSingleInstanceTest"; RegisterClassW(&cls);
  HWND window = CreateWindowW(cls.lpszClassName, L"隐藏的单实例测试", WS_OVERLAPPEDWINDOW,
      0, 0, 100, 100, nullptr, nullptr, cls.hInstance, nullptr);
  if (!window) return 11;
  int exit_code = 0;
  {
    SingleInstance instance(window, [&]() { SetEvent(events.activated); });
    coordinator = &instance;
    if (mode != L"client" && WaitForSingleObject(events.start, 5000) != WAIT_OBJECT_0) return 12;
    const auto role = instance.Claim(argv[2], mode == L"client" ? 300 : 3000);
    if (mode == L"client") exit_code = static_cast<int>(role) == _wtoi(argv[4]) ? 0 : 13;
    else if (role == InstanceClaim::activated && mode == L"race") { /* 并发竞争的第二实例正常退出。 */ }
    else if (role != InstanceClaim::primary) exit_code = 14;
    else {
      SetEvent(events.ready);
      while (WaitForSingleObject(events.stop, 0) == WAIT_TIMEOUT) {
        if (WaitForSingleObject(events.closing, 0) == WAIT_OBJECT_0) {
          instance.BeginClosing(); SetEvent(events.closed_ready);
        }
        if (mode == L"hung") { WaitForSingleObject(events.stop, 20); continue; }
        MsgWaitForMultipleObjects(1, &events.stop, FALSE, 20, QS_ALLINPUT);
        MSG message;
        while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&message);
      }
    }
    coordinator = nullptr;
  }
  DestroyWindow(window); UnregisterClassW(cls.lpszClassName, cls.hInstance);
  return exit_code;
}
}

int wmain(int argc, wchar_t** argv) {
  if (argc > 1) return Helper(argc, argv);
  wchar_t temporary[MAX_PATH]; GetTempPathW(MAX_PATH, temporary);
  const std::wstring suffix = std::to_wstring(GetCurrentProcessId()) + L"." + std::to_wstring(GetTickCount64());
  const std::wstring root = std::wstring(temporary) + L"NetPouch 单实例 " + suffix;
  if (!CreateDirectoryW(root.c_str(), nullptr)) return 20;
  const std::wstring other = root + L" 其他";
  if (!CreateDirectoryW(other.c_str(), nullptr)) { RemoveDirectoryW(root.c_str()); return 21; }
  int failures = 0;
  auto check = [&](bool value, const char* name) { if (!value) { std::cerr << name << std::endl; ++failures; } };
  const auto event_name = [&](const wchar_t* test) { return L"Local\\NetPouch.Tests." + suffix + L'.' + test; };
  {
    const auto name = event_name(L"激活"); Events events(name); SetEvent(events.start);
    auto owner = Spawn(L"owner", root, name);
    check(WaitForSingleObject(events.ready, 5000) == WAIT_OBJECT_0, "主实例未就绪");
    check(Spawn(L"client", root, name, 1).Finished(), "重复启动未激活已有实例");
    check(WaitForSingleObject(events.activated, 0) == WAIT_OBJECT_0, "激活消息未到达");
    check(Spawn(L"client", root + L"\\.", name, 1).Finished(), "同目录别名未合并");
    ResetEvent(events.activated);
    check(Spawn(L"client", other, name, 0).Finished(), "不同目录未隔离");
    check(WaitForSingleObject(events.activated, 0) == WAIT_TIMEOUT, "激活了其他目录实例");
    SetEvent(events.closing);
    check(WaitForSingleObject(events.closed_ready, 3000) == WAIT_OBJECT_0, "退出状态未生效");
    check(Spawn(L"client", root, name, 2).Finished(), "正在退出的实例被错误激活或接管");
    SetEvent(events.stop); check(owner.Finished(), "主实例正常退出失败");
    check(Spawn(L"client", root, name, 0).Finished(), "正常退出后未释放所有权");
  }
  {
    const auto name = event_name(L"崩溃"); Events events(name); SetEvent(events.start);
    auto owner = Spawn(L"owner", root, name);
    check(WaitForSingleObject(events.ready, 5000) == WAIT_OBJECT_0, "崩溃测试未启动");
    const auto key = SingleInstance::DirectoryKey(root);
    HANDLE retained = key ? OpenMutexW(SYNCHRONIZE, FALSE, key->c_str()) : nullptr;
    check(retained != nullptr, "无法保留互斥对象验证遗弃恢复");
    if (owner.process) { TerminateProcess(owner.process, 9); WaitForSingleObject(owner.process, 3000); }
    check(Spawn(L"client", root, name, 0).Finished(), "异常结束后不能重新启动");
    if (retained) CloseHandle(retained);
  }
  {
    const auto name = event_name(L"并发"); Events events(name);
    auto first = Spawn(L"race", root, name); auto second = Spawn(L"race", root, name);
    SetEvent(events.start);
    check(WaitForSingleObject(events.ready, 5000) == WAIT_OBJECT_0, "并发启动没有主实例");
    check(WaitForSingleObject(events.activated, 5000) == WAIT_OBJECT_0, "并发第二实例未转交窗口");
    SetEvent(events.stop); check(first.Finished() && second.Finished(), "并发启动未正常收束");
  }
  {
    const auto name = event_name(L"无响应"); Events events(name); SetEvent(events.start);
    auto owner = Spawn(L"hung", root, name);
    check(WaitForSingleObject(events.ready, 5000) == WAIT_OBJECT_0, "无响应测试未启动");
    const ULONGLONG start = GetTickCount64();
    check(Spawn(L"client", root, name, 2).Finished(), "无响应实例被错误接管");
    check(GetTickCount64() - start < 3000, "等待无响应实例超时失去上限");
    SetEvent(events.stop); check(owner.Finished(), "无响应测试回收失败");
  }
  RemoveDirectoryW(other.c_str()); RemoveDirectoryW(root.c_str());
  std::cout << (failures ? "单实例跨进程检查失败" : "单实例跨进程检查通过") << std::endl;
  return failures ? 1 : 0;
}
