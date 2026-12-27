#include <windows.h>
#include <tlhelp32.h>
#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shobjidl.h>

#include <optional>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "network_info.h"
#include "resource.h"
#include "utils.h"

namespace {

constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kTrayId = 1;
constexpr UINT kMenuOpen = 1;
constexpr UINT kMenuScan = 2;
constexpr UINT kMenuQuit = 3;

std::wstring Utf16FromUtf8(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring out(n, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), n);
  return out;
}

const flutter::EncodableValue* Arg(const flutter::EncodableValue* args, const char* key) {
  const auto* map = std::get_if<flutter::EncodableMap>(args);
  if (!map) return nullptr;
  auto it = map->find(flutter::EncodableValue(key));
  return it == map->end() ? nullptr : &it->second;
}

std::string ArgString(const flutter::EncodableValue* args, const char* key) {
  const auto* v = Arg(args, key);
  const auto* s = v ? std::get_if<std::string>(v) : nullptr;
  return s ? *s : std::string();
}

bool ArgBool(const flutter::EncodableValue* args, const char* key, bool fallback) {
  const auto* v = Arg(args, key);
  const auto* b = v ? std::get_if<bool>(v) : nullptr;
  return b ? *b : fallback;
}

// Windows' own folder / file picker. Returns nullopt if cancelled.
std::optional<std::string> PickPath(HWND owner, const std::wstring& title, bool folder,
                                    const std::wstring& filter_name, const std::wstring& filter_spec) {
  IFileOpenDialog* dialog = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&dialog)))) {
    return std::nullopt;
  }
  DWORD options = 0;
  dialog->GetOptions(&options);
  options |= FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST;
  if (folder) options |= FOS_PICKFOLDERS; else options |= FOS_FILEMUSTEXIST;
  dialog->SetOptions(options);
  if (!title.empty()) dialog->SetTitle(title.c_str());
  if (!folder && !filter_spec.empty()) {
    COMDLG_FILTERSPEC specs[] = {{filter_name.c_str(), filter_spec.c_str()},
                                 {L"All files", L"*.*"}};
    dialog->SetFileTypes(2, specs);
  }
  std::optional<std::string> out;
  if (SUCCEEDED(dialog->Show(owner))) {
    IShellItem* item = nullptr;
    if (SUCCEEDED(dialog->GetResult(&item))) {
      PWSTR path = nullptr;
      if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) {
        out = Utf8FromUtf16(path);
        ::CoTaskMemFree(path);
      }
      item->Release();
    }
  }
  dialog->Release();
  return out;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project, bool start_hidden)
    : project_(project), start_hidden_(start_hidden) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  // Give the window its own big and small icons, so the taskbar shows the
  // app icon and not an old one Windows cached for this exe.
  {
    HINSTANCE inst = ::GetModuleHandle(nullptr);
    auto icon = [inst](int cx, int cy) {
      return reinterpret_cast<LPARAM>(::LoadImageW(inst, MAKEINTRESOURCE(IDI_APP_ICON), IMAGE_ICON,
                                                   ::GetSystemMetrics(cx), ::GetSystemMetrics(cy),
                                                   LR_DEFAULTCOLOR));
    };
    ::SendMessage(GetHandle(), WM_SETICON, ICON_BIG, icon(SM_CXICON, SM_CYICON));
    ::SendMessage(GetHandle(), WM_SETICON, ICON_SMALL, icon(SM_CXSMICON, SM_CYSMICON));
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
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  shell_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "music_sync/shell",
      &flutter::StandardMethodCodec::GetInstance());
  shell_channel_->SetMethodCallHandler(
      [this](const MethodCall& call, std::unique_ptr<MethodResult> result) {
        HandleShellCall(call, std::move(result));
      });

  // Explorer sends this when it restarts; the tray icon has to be added again.
  taskbar_created_message_ = ::RegisterWindowMessageW(L"TaskbarCreated");

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!start_hidden_) this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  SetTray(false, L"");
  shell_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::Notify(const std::string& method, const std::string& arg) {
  if (shell_channel_) {
    shell_channel_->InvokeMethod(method, std::make_unique<flutter::EncodableValue>(arg));
  }
}

void FlutterWindow::SetTray(bool enabled, const std::wstring& tooltip) {
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = GetHandle();
  nid.uID = kTrayId;
  if (!enabled) {
    if (tray_added_) ::Shell_NotifyIconW(NIM_DELETE, &nid);
    tray_added_ = false;
    return;
  }
  if (!tooltip.empty()) tray_tooltip_ = tooltip;
  nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  nid.uCallbackMessage = kTrayMessage;
  nid.hIcon = static_cast<HICON>(::LoadImageW(::GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON),
                                               IMAGE_ICON, ::GetSystemMetrics(SM_CXSMICON),
                                               ::GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
  wcsncpy_s(nid.szTip, tray_tooltip_.c_str(), _TRUNCATE);
  tray_added_ = ::Shell_NotifyIconW(tray_added_ ? NIM_MODIFY : NIM_ADD, &nid) != FALSE || tray_added_;
}

void FlutterWindow::ShowMainWindow() {
  HWND hwnd = GetHandle();
  if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE); else ::ShowWindow(hwnd, SW_SHOW);
  ::SetForegroundWindow(hwnd);
  start_hidden_ = false;
}

void FlutterWindow::ShowTrayMenu() {
  HWND hwnd = GetHandle();
  HMENU menu = ::CreatePopupMenu();
  ::AppendMenuW(menu, MF_STRING, kMenuOpen, L"Open iTunes Bridge");
  ::AppendMenuW(menu, MF_STRING, kMenuScan, L"Scan folders now");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kMenuQuit, L"Quit");
  ::SetMenuDefaultItem(menu, kMenuOpen, FALSE);
  POINT pt;
  ::GetCursorPos(&pt);
  ::SetForegroundWindow(hwnd);  // so the menu closes when clicking elsewhere
  UINT cmd = ::TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, pt.x, pt.y, 0,
                              hwnd, nullptr);
  ::PostMessage(hwnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  switch (cmd) {
    case kMenuOpen:
      ShowMainWindow();
      break;
    case kMenuScan:
      Notify("trayMenu", "scan");
      break;
    case kMenuQuit:
      Notify("trayMenu", "quit");
      break;
  }
}

void FlutterWindow::HandleShellCall(const MethodCall& call, std::unique_ptr<MethodResult> result) {
  const std::string& m = call.method_name();
  const auto* args = call.arguments();
  if (m == "pickFolder" || m == "pickFile") {
    auto path = PickPath(GetHandle(), Utf16FromUtf8(ArgString(args, "title")), m == "pickFolder",
                         Utf16FromUtf8(ArgString(args, "filterName")),
                         Utf16FromUtf8(ArgString(args, "filterSpec")));
    if (path) result->Success(flutter::EncodableValue(*path)); else result->Success();
  } else if (m == "setTray") {
    SetTray(ArgBool(args, "enabled", false), Utf16FromUtf8(ArgString(args, "tooltip")));
    result->Success(flutter::EncodableValue(tray_added_));
  } else if (m == "setCloseToTray") {
    close_to_tray_ = ArgBool(args, "enabled", false);
    result->Success();
  } else if (m == "showWindow") {
    ShowMainWindow();
    result->Success();
  } else if (m == "hideWindow") {
    ::ShowWindow(GetHandle(), SW_HIDE);
    result->Success();
  } else if (m == "isRunning") {
    // Is a program with this exe name running (e.g. "iTunes.exe")?
    const std::wstring exe = Utf16FromUtf8(ArgString(args, "exe"));
    bool found = false;
    HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap != INVALID_HANDLE_VALUE) {
      PROCESSENTRY32W pe{};
      pe.dwSize = sizeof(pe);
      for (BOOL ok = ::Process32FirstW(snap, &pe); ok && !found; ok = ::Process32NextW(snap, &pe)) {
        found = ::_wcsicmp(pe.szExeFile, exe.c_str()) == 0;
      }
      ::CloseHandle(snap);
    }
    result->Success(flutter::EncodableValue(found));
  } else if (m == "pcAddresses") {
    flutter::EncodableList list;
    for (const auto& a : GetPcAddresses()) {
      list.push_back(flutter::EncodableValue(flutter::EncodableMap{
          {flutter::EncodableValue("address"), flutter::EncodableValue(a.address)},
          {flutter::EncodableValue("hasGateway"), flutter::EncodableValue(a.has_gateway)},
          {flutter::EncodableValue("category"), flutter::EncodableValue(a.category)}}));
    }
    result->Success(flutter::EncodableValue(list));
  } else if (m == "startedHidden") {
    result->Success(flutter::EncodableValue(start_hidden_));
  } else if (m == "quit") {
    force_close_ = true;
    ::PostMessage(GetHandle(), WM_CLOSE, 0, 0);
    result->Success();
  } else {
    result->NotImplemented();
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Our own handling first, so closing to the tray happens before Flutter sees WM_CLOSE.
  if (message == WM_CLOSE && close_to_tray_ && tray_added_ && !force_close_) {
    ::ShowWindow(hwnd, SW_HIDE);
    Notify("hiddenToTray");
    return 0;
  }
  if (message == kTrayMessage) {
    switch (LOWORD(lparam)) {
      case WM_LBUTTONUP:
      case WM_LBUTTONDBLCLK:
        ShowMainWindow();
        return 0;
      case WM_RBUTTONUP:
      case WM_CONTEXTMENU:
        ShowTrayMenu();
        return 0;
    }
    return 0;
  }
  if (taskbar_created_message_ != 0 && message == taskbar_created_message_ && tray_added_) {
    tray_added_ = false;
    SetTray(true, L"");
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
