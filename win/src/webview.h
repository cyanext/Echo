#pragma once

#include <windows.h>
#include <objbase.h>
#include <unknwn.h>
#include <wrl.h>
#include <WebView2.h>
#include <wil/com.h>

#include <functional>
#include <memory>
#include <string>

#include "theme.h"
#include "util.h"

namespace echo {

class WebViewHost : public std::enable_shared_from_this<WebViewHost> {
 public:
  struct Callbacks {
    std::function<void(ThemeChoice)> on_theme_changed;
    std::function<void()> on_win_drag;
    std::function<void()> on_win_dblclick;
    std::function<void()> on_win_minimize;
    std::function<void()> on_win_toggle_maximize;
    std::function<void()> on_win_close;
    std::function<void(const std::string&)> on_fatal_error;
  };

  WebViewHost(HWND hwnd,
              std::string start_url,
              std::string token,
              ThemeChoice theme,
              Callbacks callbacks);
  ~WebViewHost();

  WebViewHost(const WebViewHost&) = delete;
  WebViewHost& operator=(const WebViewHost&) = delete;

  void Start();
  void Close();
  void Resize(const RECT& bounds);
  void SetTheme(ThemeChoice choice);
  void NotifyMaximized(bool maximized);

 private:
  void OnEnvironmentCreated(HRESULT hr, ICoreWebView2Environment* env);
  void OnControllerCreated(HRESULT hr, ICoreWebView2Controller* controller);
  void ConfigureWebView();
  void ApplyColorScheme();
  std::string BuildShimScript() const;
  void HandleWebMessage(const std::string& json_str);
  void ReplyJs(int id, bool ok, const std::string& value_json);
  void ExecScript(const std::string& js_utf8);

  HWND hwnd_ = nullptr;
  std::string start_url_;
  std::string token_;
  Origin allowed_origin_;
  ThemeChoice theme_ = ThemeChoice::kSystem;
  Callbacks callbacks_;

  bool closed_ = false;
  int nav_retries_ = 0;

  wil::com_ptr<ICoreWebView2Environment> env_;
  wil::com_ptr<ICoreWebView2Controller> controller_;
  wil::com_ptr<ICoreWebView2> webview_;
};

}  // namespace echo
