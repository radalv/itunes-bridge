#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shobjidl.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // The app's own taskbar identity, so Windows shows its icon and not one it
  // cached earlier for this exe.
  ::SetCurrentProcessExplicitAppUserModelID(L"Radalv.iTunesBridge");

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // "--minimized" (used for "Start with Windows") keeps the window hidden;
  // the app then lives in the tray.
  bool start_hidden = false;
  for (const auto& arg : command_line_arguments) {
    if (arg == "--minimized") start_hidden = true;
  }

  // Only one copy runs at a time (it may be hidden in the tray). Starting the
  // app again brings the running window forward instead.
  HANDLE single_instance = ::CreateMutexW(nullptr, TRUE, L"MusicSync.SingleInstance");
  if (::GetLastError() == ERROR_ALREADY_EXISTS) {
    if (!start_hidden) {
      HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"iTunes Bridge");
      if (existing) {
        ::ShowWindow(existing, ::IsIconic(existing) ? SW_RESTORE : SW_SHOW);
        ::SetForegroundWindow(existing);
      }
    }
    if (single_instance) ::CloseHandle(single_instance);
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, start_hidden);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1040, 760);
  if (!window.Create(L"iTunes Bridge", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
