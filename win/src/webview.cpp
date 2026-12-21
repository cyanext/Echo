#include "webview.h"

#include <shellapi.h>
#include <wil/resource.h>

#include <atomic>
#include <sstream>
#include <thread>
#include <type_traits>
#include <utility>

namespace echo {

namespace {

template <typename Interface, typename Arg1, typename Arg2, typename Fn>
class TypedCallback final : public Interface {
 public:
  explicit TypedCallback(Fn fn) : fn_(std::move(fn)) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
    if (!ppv) return E_POINTER;
    if (riid == IID_IUnknown || riid == __uuidof(Interface)) {
      *ppv = static_cast<Interface*>(this);
      AddRef();
      return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }

  ULONG STDMETHODCALLTYPE Release() override {
    ULONG n = --refs_;
    if (n == 0) delete this;
    return n;
  }

  HRESULT STDMETHODCALLTYPE Invoke(Arg1 a1, Arg2 a2) override {
    return fn_(a1, a2);
  }

 private:
  std::atomic<ULONG> refs_{1};
  Fn fn_;
};

template <typename Interface, typename Arg1, typename Arg2, typename Fn>
wil::com_ptr<Interface> MakeHandler(Fn&& fn) {
  wil::com_ptr<Interface> ptr;
  ptr.attach(new TypedCallback<Interface, Arg1, Arg2, std::decay_t<Fn>>(std::forward<Fn>(fn)));
  return ptr;
}

void OpenExternalUrl(std::string_view url_utf8) {
  if (!IsExternalUrl(url_utf8)) return;
  std::wstring w = Utf8ToWide(url_utf8);
  ShellExecuteW(nullptr, L"open", w.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

}  // namespace

WebViewHost::WebViewHost(HWND hwnd,
                         std::string start_url,
                         std::string token,
                         ThemeChoice theme,
                         Callbacks callbacks)
    : hwnd_(hwnd),
      start_url_(std::move(start_url)),
      token_(std::move(token)),
      theme_(theme),
      callbacks_(std::move(callbacks)) {
  if (auto origin = ParseOrigin(start_url_)) {
    allowed_origin_ = *origin;
  }
}

WebViewHost::~WebViewHost() {
  Close();
}

void WebViewHost::Start() {
  std::wstring user_data = WebViewDataDir();
  EnsureDirectory(user_data);

  std::weak_ptr<WebViewHost> weak = shared_from_this();
  auto handler = MakeHandler<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler,
                             HRESULT, ICoreWebView2Environment*>(
      [weak](HRESULT hr, ICoreWebView2Environment* env) -> HRESULT {
        if (auto self = weak.lock()) {
          self->OnEnvironmentCreated(hr, env);
        }
        return S_OK;
      });

  HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, user_data.c_str(), nullptr, handler.get());
  if (FAILED(hr) && callbacks_.on_fatal_error) {
    callbacks_.on_fatal_error("无法初始化 WebView2 运行环境，请确认已安装 Microsoft Edge WebView2 Runtime");
  }
}

void WebViewHost::Close() {
  if (closed_) return;
  closed_ = true;
  if (controller_) {
    controller_->Close();
    controller_.reset();
  }
  webview_.reset();
  env_.reset();
}

void WebViewHost::Resize(const RECT& bounds) {
  if (controller_) {
    controller_->put_Bounds(bounds);
  }
}

void WebViewHost::SetTheme(ThemeChoice choice) {
  theme_ = choice;
  ApplyColorScheme();
}

void WebViewHost::NotifyMaximized(bool maximized) {
  if (!webview_ || closed_) return;
  ExecScript(maximized
                 ? "document.documentElement.classList.add('win-max');window.__echoWinMax && window.__echoWinMax(true);"
                 : "document.documentElement.classList.remove('win-max');window.__echoWinMax && window.__echoWinMax(false);");
}

void WebViewHost::OnEnvironmentCreated(HRESULT hr, ICoreWebView2Environment* env) {
  if (closed_) return;
  if (FAILED(hr) || !env) {
    if (callbacks_.on_fatal_error) {
      callbacks_.on_fatal_error("创建 WebView2 环境失败，请重新安装 Microsoft Edge WebView2 Runtime");
    }
    return;
  }
  env_ = env;

  std::weak_ptr<WebViewHost> weak = shared_from_this();
  auto handler = MakeHandler<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
                             HRESULT, ICoreWebView2Controller*>(
      [weak](HRESULT ctrl_hr, ICoreWebView2Controller* ctrl) -> HRESULT {
        if (auto self = weak.lock()) {
          self->OnControllerCreated(ctrl_hr, ctrl);
        }
        return S_OK;
      });
  env_->CreateCoreWebView2Controller(hwnd_, handler.get());
}

void WebViewHost::OnControllerCreated(HRESULT hr, ICoreWebView2Controller* controller) {
  if (closed_) {
    if (controller) controller->Close();
    return;
  }
  if (FAILED(hr) || !controller) {
    if (callbacks_.on_fatal_error) {
      callbacks_.on_fatal_error("创建 WebView2 视图控制器失败");
    }
    return;
  }
  controller_ = controller;
  controller_->get_CoreWebView2(&webview_);
  if (!webview_) {
    if (callbacks_.on_fatal_error) {
      callbacks_.on_fatal_error("无法获取 WebView2 核心实例");
    }
    return;
  }

  RECT rc{};
  GetClientRect(hwnd_, &rc);
  controller_->put_Bounds(rc);
  controller_->put_IsVisible(TRUE);

  ApplyColorScheme();
  ConfigureWebView();

  std::wstring url_w = Utf8ToWide(start_url_);
  webview_->Navigate(url_w.c_str());
}

void WebViewHost::ApplyColorScheme() {
  const bool dark = IsEffectiveDark(theme_);
  if (auto ctrl2 = controller_.try_query<ICoreWebView2Controller2>()) {
    COREWEBVIEW2_COLOR bg{};
    bg.A = 255;
    bg.R = dark ? 0x18 : 0xFF;
    bg.G = dark ? 0x19 : 0xFF;
    bg.B = dark ? 0x1D : 0xFF;
    ctrl2->put_DefaultBackgroundColor(bg);
  }
  if (auto wv13 = webview_.try_query<ICoreWebView2_13>()) {
    wil::com_ptr<ICoreWebView2Profile> profile;
    if (SUCCEEDED(wv13->get_Profile(&profile)) && profile) {
      COREWEBVIEW2_PREFERRED_COLOR_SCHEME scheme = COREWEBVIEW2_PREFERRED_COLOR_SCHEME_AUTO;
      if (theme_ == ThemeChoice::kLight) {
        scheme = COREWEBVIEW2_PREFERRED_COLOR_SCHEME_LIGHT;
      } else if (theme_ == ThemeChoice::kDark) {
        scheme = COREWEBVIEW2_PREFERRED_COLOR_SCHEME_DARK;
      }
      profile->put_PreferredColorScheme(scheme);
    }
  }
}

void WebViewHost::ConfigureWebView() {
  if (!webview_) return;

  wil::com_ptr<ICoreWebView2Settings> settings;
  if (SUCCEEDED(webview_->get_Settings(&settings)) && settings) {
    settings->put_IsScriptEnabled(TRUE);
    settings->put_IsWebMessageEnabled(TRUE);
    settings->put_AreDefaultScriptDialogsEnabled(TRUE);
    settings->put_IsStatusBarEnabled(FALSE);
    settings->put_IsZoomControlEnabled(FALSE);
#ifndef _DEBUG
    settings->put_AreDevToolsEnabled(FALSE);
#endif
    if (auto s3 = settings.try_query<ICoreWebView2Settings3>()) {
      s3->put_AreBrowserAcceleratorKeysEnabled(TRUE);
    }
    if (auto s5 = settings.try_query<ICoreWebView2Settings5>()) {
      s5->put_IsPinchZoomEnabled(FALSE);
    }
    if (auto s6 = settings.try_query<ICoreWebView2Settings6>()) {
      s6->put_IsSwipeNavigationEnabled(FALSE);
    }
  }

  std::wstring shim = Utf8ToWide(BuildShimScript());
  webview_->AddScriptToExecuteOnDocumentCreated(shim.c_str(), nullptr);

  EventRegistrationToken tok{};
  std::weak_ptr<WebViewHost> weak = shared_from_this();

  // 仅在顶层主文档监听 WebMessage 并严格校验 Origin
  auto msg_handler = MakeHandler<ICoreWebView2WebMessageReceivedEventHandler,
                                 ICoreWebView2*, ICoreWebView2WebMessageReceivedEventArgs*>(
      [weak](ICoreWebView2*, ICoreWebView2WebMessageReceivedEventArgs* args) -> HRESULT {
        auto self = weak.lock();
        if (!self || !args || self->closed_) return S_OK;
        wil::unique_cotaskmem_string src;
        if (FAILED(args->get_Source(&src)) || !src) return S_OK;
        if (!self->allowed_origin_.MatchesUrl(WideToUtf8(src.get()))) return S_OK;
        wil::unique_cotaskmem_string json_w;
        if (SUCCEEDED(args->get_WebMessageAsJson(&json_w)) && json_w) {
          self->HandleWebMessage(WideToUtf8(json_w.get()));
        }
        return S_OK;
      });
  webview_->add_WebMessageReceived(msg_handler.get(), &tok);

  // 导航白名单：仅放行同源与 about:/blob:/data:，外链交由默认浏览器打开
  auto nav_start_handler = MakeHandler<ICoreWebView2NavigationStartingEventHandler,
                                       ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs*>(
      [weak](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
        auto self = weak.lock();
        if (!self || !args) return S_OK;
        wil::unique_cotaskmem_string uri;
        if (FAILED(args->get_Uri(&uri)) || !uri) return S_OK;
        std::string u = WideToUtf8(uri.get());
        if (self->allowed_origin_.MatchesUrl(u) || IsAllowedInternalScheme(u)) {
          return S_OK;
        }
        args->put_Cancel(TRUE);
        if (IsExternalUrl(u)) OpenExternalUrl(u);
        return S_OK;
      });
  webview_->add_NavigationStarting(nav_start_handler.get(), &tok);

  auto new_win_handler = MakeHandler<ICoreWebView2NewWindowRequestedEventHandler,
                                     ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs*>(
      [](ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs* args) -> HRESULT {
        if (!args) return S_OK;
        args->put_Handled(TRUE);
        wil::unique_cotaskmem_string uri;
        if (SUCCEEDED(args->get_Uri(&uri)) && uri) {
          OpenExternalUrl(WideToUtf8(uri.get()));
        }
        return S_OK;
      });
  webview_->add_NewWindowRequested(new_win_handler.get(), &tok);

  auto perm_handler = MakeHandler<ICoreWebView2PermissionRequestedEventHandler,
                                  ICoreWebView2*, ICoreWebView2PermissionRequestedEventArgs*>(
      [](ICoreWebView2*, ICoreWebView2PermissionRequestedEventArgs* args) -> HRESULT {
        if (args) args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
        return S_OK;
      });
  webview_->add_PermissionRequested(perm_handler.get(), &tok);

  auto nav_done_handler = MakeHandler<ICoreWebView2NavigationCompletedEventHandler,
                                      ICoreWebView2*, ICoreWebView2NavigationCompletedEventArgs*>(
      [weak](ICoreWebView2*, ICoreWebView2NavigationCompletedEventArgs* args) -> HRESULT {
        auto self = weak.lock();
        if (!self || !args || self->closed_) return S_OK;
        BOOL ok = FALSE;
        args->get_IsSuccess(&ok);
        if (ok) {
          self->nav_retries_ = 0;
          if (self->hwnd_ && IsWindow(self->hwnd_)) {
            self->NotifyMaximized(IsZoomed(self->hwnd_) != FALSE);
          }
          return S_OK;
        }
        if (self->nav_retries_ >= 10) return S_OK;
        ++self->nav_retries_;
        HWND hwnd = self->hwnd_;
        std::thread([weak, hwnd]() {
          Sleep(1500);
          PostToUi(hwnd, [weak]() {
            if (auto s = weak.lock(); s && !s->closed_ && s->webview_) {
              std::wstring u = Utf8ToWide(s->start_url_);
              s->webview_->Navigate(u.c_str());
            }
          });
        }).detach();
        return S_OK;
      });
  webview_->add_NavigationCompleted(nav_done_handler.get(), &tok);

  auto proc_fail_handler = MakeHandler<ICoreWebView2ProcessFailedEventHandler,
                                       ICoreWebView2*, ICoreWebView2ProcessFailedEventArgs*>(
      [weak](ICoreWebView2*, ICoreWebView2ProcessFailedEventArgs*) -> HRESULT {
        if (auto self = weak.lock(); self && !self->closed_ && self->webview_) {
          self->webview_->Reload();
        }
        return S_OK;
      });
  webview_->add_ProcessFailed(proc_fail_handler.get(), &tok);
}

std::string WebViewHost::BuildShimScript() const {
  const std::string allowed_js = JsonQuote(allowed_origin_.Serialized());
  const std::string token_js = JsonQuote(token_);

  std::ostringstream js;
  js << "(() => {\n"
     << "  const ALLOWED = " << allowed_js << ";\n"
     << "  if (window.top !== window) return;\n"
     << "  if (ALLOWED && location.origin !== ALLOWED) return;\n"
     << "  if (!window.chrome || !window.chrome.webview) return;\n"
     << "  const pending = new Map(); let seq = 0;\n"
     << "  const post = m => window.chrome.webview.postMessage(m);\n"
     << "  const ask = (act, more) => new Promise((resolve, reject) => {\n"
     << "    const id = ++seq;\n"
     << "    pending.set(id, { resolve, reject });\n"
     << "    post({ ...(more || {}), act, id });\n"
     << "  });\n"
     << "  Object.defineProperty(window, '__echoReply', {\n"
     << "    value: (id, ok, value) => {\n"
     << "      const p = pending.get(id);\n"
     << "      if (!p) return;\n"
     << "      pending.delete(id);\n"
     << "      ok ? p.resolve(value) : p.reject(new Error(String(value || '操作失败')));\n"
     << "    }\n"
     << "  });\n"
     << "  const shell = {\n"
     << "    kind: 'windows',\n"
     << "    pickFolder: dir => ask('pickFolder', typeof dir === 'string' && dir ? { dir } : undefined),\n"
     << "    revealInFinder: path => ask('revealInFinder', { path: String(path || '') }),\n"
     << "    openExternal: url => post({ act: 'openExternal', url: String(url || '') }),\n"
     << "    copy: text => ask('copy', { text: String(text || '') }),\n"
     << "    setTheme: theme => post({ act: 'setTheme', theme: String(theme || 'system') }),\n"
     << "    setLaunchAtLogin: enabled => ask('setLaunchAtLogin', { enabled: !!enabled }),\n"
     << "    windowDrag: () => post({ act: 'winDrag' }),\n"
     << "    winDrag: () => post({ act: 'winDrag' }),\n"
     << "    winDblClick: () => post({ act: 'winDblClick' }),\n"
     << "    winMinimize: () => post({ act: 'winMinimize' }),\n"
     << "    winToggleMaximize: () => post({ act: 'winToggleMaximize' }),\n"
     << "    winClose: () => post({ act: 'winClose' })\n"
     << "  };\n"
     << "  window.__echoKind = 'windows';\n"
     << "  window.__echoToken = " << token_js << ";\n"
     << "  Object.defineProperty(window, '__echoShell', { value: Object.freeze(shell) });\n"
     << "})();\n";
  return js.str();
}

void WebViewHost::HandleWebMessage(const std::string& json_str) {
  const std::string act = JsonExtractString(json_str, "act");
  if (act.empty()) return;
  const int req_id = JsonExtractInt(json_str, "id").value_or(0);

  if (act == "winDrag") {
    if (callbacks_.on_win_drag) callbacks_.on_win_drag();
    return;
  }
  if (act == "winDblClick") {
    if (callbacks_.on_win_dblclick) callbacks_.on_win_dblclick();
    return;
  }
  if (act == "winMinimize") {
    if (callbacks_.on_win_minimize) callbacks_.on_win_minimize();
    return;
  }
  if (act == "winToggleMaximize") {
    if (callbacks_.on_win_toggle_maximize) callbacks_.on_win_toggle_maximize();
    return;
  }
  if (act == "winClose") {
    if (callbacks_.on_win_close) callbacks_.on_win_close();
    return;
  }
  if (act == "setTheme") {
    ThemeChoice choice = ThemeChoice::kSystem;
    if (ParseThemeChoice(JsonExtractString(json_str, "theme"), choice)) {
      SaveThemeChoice(choice);
      SetTheme(choice);
      if (callbacks_.on_theme_changed) callbacks_.on_theme_changed(choice);
    }
    return;
  }
  if (act == "openExternal") {
    OpenExternalUrl(JsonExtractString(json_str, "url"));
    return;
  }
  if (act == "pickFolder") {
    const std::string dir = JsonExtractString(json_str, "dir");
    auto picked = PickFolderDialog(hwnd_, dir);
    if (req_id > 0) {
      ReplyJs(req_id, true, picked ? JsonQuote(*picked) : "null");
    }
    return;
  }
  if (act == "revealInFinder") {
    const bool ok = RevealInExplorer(JsonExtractString(json_str, "path"));
    if (req_id > 0) ReplyJs(req_id, true, ok ? "true" : "false");
    return;
  }
  if (act == "copy") {
    const bool ok = CopyTextToClipboard(hwnd_, JsonExtractString(json_str, "text"));
    if (req_id > 0) ReplyJs(req_id, true, ok ? "true" : "false");
    return;
  }
  if (act == "setLaunchAtLogin") {
    const bool enabled = JsonExtractBool(json_str, "enabled").value_or(false);
    const bool ok = SetLaunchAtLogin(enabled);
    if (req_id > 0) ReplyJs(req_id, true, ok ? "true" : "false");
    return;
  }
}

void WebViewHost::ReplyJs(int id, bool ok, const std::string& value_json) {
  std::ostringstream ss;
  ss << "window.__echoReply && window.__echoReply(" << id << "," << (ok ? "true" : "false")
     << "," << value_json << ");";
  ExecScript(ss.str());
}

void WebViewHost::ExecScript(const std::string& js_utf8) {
  if (!webview_ || closed_) return;
  std::wstring w = Utf8ToWide(js_utf8);
  webview_->ExecuteScript(w.c_str(), nullptr);
}

}  // namespace echo
