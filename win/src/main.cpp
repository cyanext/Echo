#include <windows.h>
#include <objbase.h>
#include <unknwn.h>
#include <objidl.h>
#include <ole2.h>
#include <shellapi.h>
#include <wrl.h>
#include <WebView2.h>

#include <memory>

#include "util.h"
#include "window.h"

namespace {

constexpr wchar_t kWebView2DownloadUrl[] =
    L"https://go.microsoft.com/fwlink/p/?LinkId=2124703";

bool EnsureWebView2Runtime() {
  LPWSTR version_info = nullptr;
  HRESULT hr = GetAvailableCoreWebView2BrowserVersionString(nullptr, &version_info);
  if (SUCCEEDED(hr) && version_info && version_info[0] != L'\0') {
    CoTaskMemFree(version_info);
    return true;
  }
  if (version_info) CoTaskMemFree(version_info);

  const int choice = MessageBoxW(
      nullptr,
      L"未检测到 Microsoft Edge WebView2 运行时，回响桌面界面需要该组件才能正常显示。\n\n"
      L"点击「是」将立即打开微软官方下载页面，安装完成后重新打开回响即可。",
      L"需要安装 WebView2 运行时",
      MB_YESNO | MB_ICONINFORMATION | MB_SETFOREGROUND);
  if (choice == IDYES) {
    ShellExecuteW(nullptr, L"open", kWebView2DownloadUrl, nullptr, nullptr, SW_SHOWNORMAL);
  }
  return false;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int) {
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

  const UINT activate_msg = RegisterWindowMessageW(echo::kActivateMessageName);
  HANDLE mutex = CreateMutexW(nullptr, TRUE, echo::kSingleInstanceMutex);
  if (mutex && GetLastError() == ERROR_ALREADY_EXISTS) {
    if (HWND existing = FindWindowW(echo::kMainWindowClass, nullptr)) {
      PostMessageW(existing, activate_msg, 0, 0);
    } else {
      PostMessageW(HWND_BROADCAST, activate_msg, 0, 0);
    }
    CloseHandle(mutex);
    return 0;
  }

  // OleInitialize 同步初始化 COM STA，支撑 WebView2、IFileOpenDialog 与剪贴板
  if (FAILED(OleInitialize(nullptr))) {
    if (mutex) CloseHandle(mutex);
    return 1;
  }

  if (!EnsureWebView2Runtime()) {
    OleUninitialize();
    if (mutex) CloseHandle(mutex);
    return 0;
  }

  const UINT taskbar_created_msg = RegisterWindowMessageW(L"TaskbarCreated");
  int exit_code = 0;
  {
    auto main_win = std::make_unique<echo::MainWindow>(instance, activate_msg, taskbar_created_msg);
    if (!main_win->Create()) {
      exit_code = 1;
    } else {
      MSG msg{};
      while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
      }
      exit_code = static_cast<int>(msg.wParam);
    }
  }

  OleUninitialize();
  if (mutex) {
    ReleaseMutex(mutex);
    CloseHandle(mutex);
  }
  return exit_code;
}
