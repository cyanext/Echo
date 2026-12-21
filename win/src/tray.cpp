#include "tray.h"

#include <cstring>
#include <cwchar>

#include "../resource.h"
#include "util.h"

namespace echo {

TrayIcon::~TrayIcon() {
  Destroy();
}

bool TrayIcon::Create(HWND hwnd, HINSTANCE instance) {
  Destroy();
  hwnd_ = hwnd;
  icon_ = static_cast<HICON>(LoadImageW(
      instance, MAKEINTRESOURCEW(IDI_ECHO), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
  if (!icon_) {
    icon_ = LoadIconW(nullptr, IDI_APPLICATION);
  }

  std::memset(&nid_, 0, sizeof(nid_));
  nid_.cbSize = sizeof(nid_);
  nid_.hWnd = hwnd_;
  nid_.uID = 1;
  nid_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid_.uCallbackMessage = WM_ECHO_TRAY;
  nid_.hIcon = icon_;
  wcsncpy_s(nid_.szTip, L"回响（Echo）", _TRUNCATE);

  added_ = (Shell_NotifyIconW(NIM_ADD, &nid_) == TRUE);
  return added_;
}

void TrayIcon::Destroy() {
  if (added_) {
    Shell_NotifyIconW(NIM_DELETE, &nid_);
    added_ = false;
  }
  if (icon_) {
    DestroyIcon(icon_);
    icon_ = nullptr;
  }
  hwnd_ = nullptr;
}

bool TrayIcon::Recreate() {
  if (!hwnd_ || !IsWindow(hwnd_)) return false;
  added_ = (Shell_NotifyIconW(NIM_ADD, &nid_) == TRUE);
  return added_;
}

void TrayIcon::ShowContextMenu(HWND hwnd) const {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;

  AppendMenuW(menu, MF_STRING, IDM_TRAY_SHOW, L"打开回响");
  SetMenuDefaultItem(menu, IDM_TRAY_SHOW, FALSE);
  AppendMenuW(menu, MF_STRING, IDM_TRAY_BACKUP, L"立即备份");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, IDM_TRAY_EXIT, L"退出");

  POINT pt{};
  GetCursorPos(&pt);
  SetForegroundWindow(hwnd);
  TrackPopupMenuEx(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_LEFTALIGN, pt.x, pt.y, hwnd, nullptr);
  PostMessageW(hwnd, WM_NULL, 0, 0);
  DestroyMenu(menu);
}

}  // namespace echo
