#pragma once

#include <windows.h>

#include <memory>
#include <string>

#include "server_proc.h"
#include "theme.h"
#include "tray.h"
#include "webview.h"

namespace echo {

class MainWindow {
 public:
  MainWindow(HINSTANCE instance, UINT activate_msg, UINT taskbar_created_msg);
  ~MainWindow();

  MainWindow(const MainWindow&) = delete;
  MainWindow& operator=(const MainWindow&) = delete;

  bool Create();
  void ShowAndActivate();

 private:
  static LRESULT CALLBACK WndProcStatic(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
  LRESULT HandleMessage(UINT msg, WPARAM wp, LPARAM lp);

  void StartBackend();
  void MountWebView(const std::string& url, const std::string& token);
  void ApplyThemeToWindow(ThemeChoice choice);
  void PaintStatusOverlay(HDC hdc, const RECT& rc);
  void HandleTrayCommand(UINT cmd);
  void ExitGracefully();

  HINSTANCE instance_ = nullptr;
  HWND hwnd_ = nullptr;
  UINT activate_msg_ = 0;
  UINT taskbar_created_msg_ = 0;

  ThemeChoice theme_ = ThemeChoice::kSystem;
  HBRUSH bg_brush_ = nullptr;
  HFONT title_font_ = nullptr;
  HFONT detail_font_ = nullptr;

  std::wstring status_title_ = L"正在启动回响…";
  std::wstring status_detail_;
  bool can_retry_ = false;
  RECT retry_rect_{};
  bool quitting_ = false;

  std::shared_ptr<ServerProcess> server_;
  TrayIcon tray_;
  std::shared_ptr<WebViewHost> webview_;
};

}  // namespace echo
