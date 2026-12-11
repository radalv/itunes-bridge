#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <shellapi.h>

#include <memory>
#include <string>

#include "win32_window.h"

// A window that hosts the Flutter view, plus the Windows shell features the app
// needs without plugins: a tray icon with a menu, close-to-tray, folder and file
// pickers, and starting hidden. Dart talks to it on the "music_sync/shell" channel.
class FlutterWindow : public Win32Window {
 public:
  // |start_hidden|: don't show the window on launch (used when started with Windows).
  FlutterWindow(const flutter::DartProject& project, bool start_hidden);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  using MethodCall = flutter::MethodCall<flutter::EncodableValue>;
  using MethodResult = flutter::MethodResult<flutter::EncodableValue>;

  void HandleShellCall(const MethodCall& call, std::unique_ptr<MethodResult> result);
  void Notify(const std::string& method, const std::string& arg = "");
  void SetTray(bool enabled, const std::wstring& tooltip);
  void ShowTrayMenu();
  void ShowMainWindow();

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> shell_channel_;

  bool start_hidden_ = false;
  bool close_to_tray_ = false;
  bool force_close_ = false;
  bool tray_added_ = false;
  std::wstring tray_tooltip_ = L"iTunes Bridge";
  UINT taskbar_created_message_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
