#include "flutter_window.h"

#include <optional>
#include <flutter/standard_method_codec.h>
#include "resource.h"

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  desktop_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "netpouch/desktop",
      &flutter::StandardMethodCodec::GetInstance());
  desktop_tray_ = std::make_unique<DesktopTray>(GetHandle(),
      LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON)), [this]() {
        desktop_channel_->InvokeMethod("requestExit", nullptr);
      });
  single_instance_ = std::make_unique<SingleInstance>(GetHandle(), [this]() {
    ShowRequestedWindow();
  });
  notification_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "netpouch/notifications",
      &flutter::StandardMethodCodec::GetInstance());
  desktop_tray_->SetNotificationCallbacks([this](const std::string& id, bool clicked) {
    notification_channel_->InvokeMethod("finished", std::make_unique<flutter::EncodableValue>(
        flutter::EncodableMap{{flutter::EncodableValue("id"), flutter::EncodableValue(id)},
                             {flutter::EncodableValue("clicked"), flutter::EncodableValue(clicked)}}));
  }, [this]() { notification_channel_->InvokeMethod("unavailable", nullptr); });
  notification_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "initialize") {
      result->Success(flutter::EncodableValue(desktop_tray_->ready()));
    } else if (call.method_name() == "clear") {
      desktop_tray_->ClearNotification(); result->Success();
    } else if (call.method_name() == "show") {
      const auto* map = call.arguments() ? std::get_if<flutter::EncodableMap>(call.arguments()) : nullptr;
      auto text = [&](const char* key) -> std::optional<std::string> {
        if (!map) return std::nullopt;
        const auto found = map->find(flutter::EncodableValue(key));
        if (found == map->end()) return std::nullopt;
        const auto* value = std::get_if<std::string>(&found->second);
        if (!value || value->size() > 4096 || value->find('\0') != std::string::npos) return std::nullopt;
        return *value;
      };
      const auto id = text("id"), title = text("title"), body = text("body");
      if (!id || !title || !body) { result->Error("notice_invalid", "通知参数无效"); return; }
      auto wide = [](const std::string& value) {
        const int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()), nullptr, 0);
        std::wstring converted(size, L'\0');
        if (size > 0) MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()), converted.data(), size);
        return converted;
      };
      result->Success(flutter::EncodableValue(desktop_tray_->NotifyTransfer(*id, wide(*title), wide(*body))));
    } else result->NotImplemented();
  });
  desktop_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "claimInstance") {
      const auto* path = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (!path || path->empty() || path->size() > 131072 || path->find('\0') != std::string::npos) {
        result->Error("instance_path", "应用数据目录无效"); return;
      }
      const int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path->data(), static_cast<int>(path->size()), nullptr, 0);
      if (size <= 0) { result->Error("instance_path", "应用数据目录无效"); return; }
      std::wstring directory(size, L'\0');
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path->data(), static_cast<int>(path->size()), directory.data(), size);
      const auto claim = single_instance_->Claim(directory);
      if (claim == InstanceClaim::primary || claim == InstanceClaim::activated) {
        result->Success(flutter::EncodableValue(claim == InstanceClaim::primary));
      } else {
        result->Error(claim == InstanceClaim::busy ? "instance_busy" : "instance_failed",
            "已有实例尚未就绪、正在退出或未响应，请稍后重试");
      }
    } else if (call.method_name() == "showWindow") {
      ShowRequestedWindow(); result->Success();
    } else if (call.method_name() == "beginExit") {
      single_instance_->BeginClosing(); result->Success();
    } else if (call.method_name() == "initialize") {
      result->Success(flutter::EncodableValue(desktop_tray_->Initialize()));
    } else if (call.method_name() == "completeExit") {
      if (desktop_tray_->CompleteExit()) result->Success();
      else result->Error("exit_failed", "无法退出程序");
    } else if (call.method_name() == "cancelExit") {
      desktop_tray_->CancelExit();
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    first_frame_ready_ = true;
    if (show_requested_) ShowRequestedWindow();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  desktop_tray_ = nullptr;
  notification_channel_ = nullptr;
  desktop_channel_ = nullptr;
  single_instance_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::ShowRequestedWindow() {
  show_requested_ = true;
  if (!first_frame_ready_) return;
  if (desktop_tray_) desktop_tray_->Show();
  else Show();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (single_instance_) {
    const auto result = single_instance_->HandleMessage(message);
    if (result) return *result;
  }
  // 先处理关闭隐藏，不能把普通关闭交给 Flutter 当成退出请求。
  if (desktop_tray_) {
    const bool was_ready = desktop_tray_->ready();
    const auto result = desktop_tray_->HandleMessage(message, wparam, lparam);
    if (desktop_tray_ && desktop_channel_ && was_ready != desktop_tray_->ready()) {
      desktop_channel_->InvokeMethod("availabilityChanged",
          std::make_unique<flutter::EncodableValue>(desktop_tray_->ready()));
    }
    if (result) return *result;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
