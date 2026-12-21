#pragma once

#include <windows.h>
#include <shellapi.h>

namespace echo {

class TrayIcon {
 public:
  ~TrayIcon();

  bool Create(HWND hwnd, HINSTANCE instance);
  void Destroy();
  bool Recreate();
  void ShowContextMenu(HWND hwnd) const;

 private:
  HWND hwnd_ = nullptr;
  HICON icon_ = nullptr;
  NOTIFYICONDATAW nid_{};
  bool added_ = false;
};

}  // namespace echo
