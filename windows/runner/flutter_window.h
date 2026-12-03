#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>

#include <memory>

#include "win32_window.h"
#include "desktop_tray.h"
#include "single_instance.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  // 通道和托盘必须先于引擎销毁，托盘退出请求由 Dart 完成业务清理后回复。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> desktop_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> notification_channel_;
  std::unique_ptr<DesktopTray> desktop_tray_;
  std::unique_ptr<SingleInstance> single_instance_;
  bool first_frame_ready_ = false;
  bool show_requested_ = false;
  void ShowRequestedWindow();
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
