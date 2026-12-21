#include "window.h"

#include <dwmapi.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cwchar>
#include <functional>
#include <thread>

#include "../resource.h"
#include "util.h"

namespace echo {

namespace {

constexpr int kDefaultWidth = 1180;
constexpr int kDefaultHeight = 760;
constexpr int kMinWidthDip = 420;
constexpr int kMinHeightDip = 520;
constexpr int kResizeBorderDip = 7;

void ExtendFrameIntoClient(HWND hwnd) {
  if (!hwnd || !IsWindow(hwnd)) return;
  // 向上扩展 1px 玻璃边框以保留 Win11 原生圆角、阴影与 Aero Snap
  const MARGINS margins{0, 0, 1, 0};
  DwmExtendFrameIntoClientArea(hwnd, &margins);
}

int ScaleByDpi(int dip, UINT dpi) {
  return MulDiv(dip, static_cast<int>(dpi), 96);
}

UINT WindowDpi(HWND hwnd) {
  UINT dpi = hwnd ? GetDpiForWindow(hwnd) : 96;
  return dpi > 0 ? dpi : 96;
}

HFONT CreateUiFont(int pt, int weight, UINT dpi) {
  LOGFONTW lf{};
  lf.lfHeight = -MulDiv(pt, static_cast<int>(dpi), 72);
  lf.lfWeight = weight;
  lf.lfCharSet = DEFAULT_CHARSET;
  lf.lfQuality = CLEARTYPE_QUALITY;
  wcsncpy_s(lf.lfFaceName, L"Microsoft YaHei UI", _TRUNCATE);
  return CreateFontIndirectW(&lf);
}

}  // namespace

MainWindow::MainWindow(HINSTANCE instance, UINT activate_msg, UINT taskbar_created_msg)
    : instance_(instance),
      activate_msg_(activate_msg),
      taskbar_created_msg_(taskbar_created_msg),
      theme_(LoadSavedTheme()),
      server_(std::make_shared<ServerProcess>()) {}

MainWindow::~MainWindow() {
  if (webview_) {
    webview_->Close();
    webview_.reset();
  }
  tray_.Destroy();
  if (server_) server_->Stop();
  if (bg_brush_) DeleteObject(bg_brush_);
  if (title_font_) DeleteObject(title_font_);
  if (detail_font_) DeleteObject(detail_font_);
}

bool MainWindow::Create() {
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = &MainWindow::WndProcStatic;
  wc.hInstance = instance_;
  wc.hIcon = static_cast<HICON>(LoadImageW(
      instance_, MAKEINTRESOURCEW(IDI_ECHO), IMAGE_ICON,
      GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_DEFAULTCOLOR));
  wc.hIconSm = static_cast<HICON>(LoadImageW(
      instance_, MAKEINTRESOURCEW(IDI_ECHO), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.lpszClassName = kMainWindowClass;
  if (!RegisterClassExW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
    return false;
  }

  bg_brush_ = CreateSolidBrush(IsEffectiveDark(theme_) ? kBgDarkColor : kBgLightColor);

  POINT cursor{};
  GetCursorPos(&cursor);
  HMONITOR mon = MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  GetMonitorInfoW(mon, &mi);

  const int screen_w = mi.rcWork.right - mi.rcWork.left;
  const int screen_h = mi.rcWork.bottom - mi.rcWork.top;
  const int win_w = (std::min)(kDefaultWidth, screen_w - 40);
  const int win_h = (std::min)(kDefaultHeight, screen_h - 40);
  const int pos_x = mi.rcWork.left + (screen_w - win_w) / 2;
  const int pos_y = mi.rcWork.top + (screen_h - win_h) / 2;

  hwnd_ = CreateWindowExW(
      WS_EX_APPWINDOW,
      kMainWindowClass,
      L"回响",
      WS_OVERLAPPEDWINDOW,
      pos_x, pos_y, win_w, win_h,
      nullptr, nullptr, instance_, this);
  if (!hwnd_) return false;

  const UINT dpi = WindowDpi(hwnd_);
  title_font_ = CreateUiFont(13, FW_SEMIBOLD, dpi);
  detail_font_ = CreateUiFont(10, FW_NORMAL, dpi);

  ApplyWindowTheme(hwnd_, theme_);
  ExtendFrameIntoClient(hwnd_);
  SetWindowPos(hwnd_, nullptr, 0, 0, 0, 0,
               SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
  tray_.Create(hwnd_, instance_);

  ShowWindow(hwnd_, SW_SHOW);
  UpdateWindow(hwnd_);
  StartBackend();
  return true;
}

void MainWindow::ShowAndActivate() {
  if (!hwnd_ || !IsWindow(hwnd_)) return;
  if (!IsWindowVisible(hwnd_)) {
    ShowWindow(hwnd_, SW_SHOW);
  }
  if (IsIconic(hwnd_)) {
    ShowWindow(hwnd_, SW_RESTORE);
  }
  SetForegroundWindow(hwnd_);
}

void MainWindow::ApplyThemeToWindow(ThemeChoice choice) {
  theme_ = choice;
  if (bg_brush_) DeleteObject(bg_brush_);
  bg_brush_ = CreateSolidBrush(IsEffectiveDark(theme_) ? kBgDarkColor : kBgLightColor);
  ApplyWindowTheme(hwnd_, theme_);
  if (webview_) webview_->SetTheme(choice);
  InvalidateRect(hwnd_, nullptr, TRUE);
}

void MainWindow::StartBackend() {
  status_title_ = L"正在启动回响…";
  status_detail_.clear();
  can_retry_ = false;
  InvalidateRect(hwnd_, nullptr, TRUE);

  HWND hwnd = hwnd_;
  auto srv = server_;
  std::thread([this, hwnd, srv]() {
    auto res = srv->Start(hwnd);
    PostToUi(hwnd, [this, res = std::move(res)]() {
      if (quitting_) return;
      if (res.ok) {
        MountWebView(res.base_url, res.token);
      } else {
        status_title_ = L"回响服务未能启动";
        status_detail_ = Utf8ToWide(res.error);
        can_retry_ = true;
        InvalidateRect(hwnd_, nullptr, TRUE);
      }
    });
  }).detach();
}

void MainWindow::MountWebView(const std::string& url, const std::string& token) {
  if (webview_) {
    webview_->Close();
    webview_.reset();
  }
  WebViewHost::Callbacks cb;
  cb.on_theme_changed = [this](ThemeChoice choice) {
    ApplyThemeToWindow(choice);
  };
  cb.on_win_drag = [this]() {
    if (!hwnd_ || !IsWindow(hwnd_)) return;
    ReleaseCapture();
    SendMessageW(hwnd_, WM_NCLBUTTONDOWN, HTCAPTION, 0);
  };
  cb.on_win_dblclick = [this]() {
    if (!hwnd_ || !IsWindow(hwnd_)) return;
    ShowWindow(hwnd_, IsZoomed(hwnd_) ? SW_RESTORE : SW_MAXIMIZE);
  };
  cb.on_win_minimize = [this]() {
    if (!hwnd_ || !IsWindow(hwnd_)) return;
    ShowWindow(hwnd_, SW_MINIMIZE);
  };
  cb.on_win_toggle_maximize = [this]() {
    if (!hwnd_ || !IsWindow(hwnd_)) return;
    ShowWindow(hwnd_, IsZoomed(hwnd_) ? SW_RESTORE : SW_MAXIMIZE);
  };
  cb.on_win_close = [this]() {
    if (!hwnd_ || !IsWindow(hwnd_)) return;
    PostMessageW(hwnd_, WM_CLOSE, 0, 0);
  };
  cb.on_fatal_error = [this](const std::string& err) {
    status_title_ = L"无法加载界面";
    status_detail_ = Utf8ToWide(err);
    can_retry_ = true;
    if (webview_) {
      webview_->Close();
      webview_.reset();
    }
    InvalidateRect(hwnd_, nullptr, TRUE);
  };

  webview_ = std::make_shared<WebViewHost>(hwnd_, url, token, theme_, std::move(cb));
  webview_->Start();
}

void MainWindow::PaintStatusOverlay(HDC hdc, const RECT& rc) {
  const bool dark = IsEffectiveDark(theme_);
  FillRect(hdc, &rc, bg_brush_);
  SetBkMode(hdc, TRANSPARENT);
  SetTextColor(hdc, dark ? kFgDarkColor : kFgLightColor);

  const int cx = (rc.left + rc.right) / 2;
  const int cy = (rc.top + rc.bottom) / 2;
  const UINT dpi = WindowDpi(hwnd_);

  HFONT old_font = static_cast<HFONT>(SelectObject(hdc, title_font_));
  RECT title_rc{rc.left + 32, cy - ScaleByDpi(44, dpi), rc.right - 32, cy - ScaleByDpi(10, dpi)};
  DrawTextW(hdc, status_title_.c_str(), -1, &title_rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE);

  if (!status_detail_.empty()) {
    SelectObject(hdc, detail_font_);
    SetTextColor(hdc, dark ? RGB(0xA1, 0xA1, 0xAA) : RGB(0x6E, 0x6E, 0x73));
    RECT det_rc{rc.left + 48, cy - ScaleByDpi(4, dpi), rc.right - 48, cy + ScaleByDpi(44, dpi)};
    DrawTextW(hdc, status_detail_.c_str(), -1, &det_rc, DT_CENTER | DT_WORDBREAK);
  }

  if (can_retry_) {
    const int bw = ScaleByDpi(108, dpi);
    const int bh = ScaleByDpi(34, dpi);
    retry_rect_ = {cx - bw / 2, cy + ScaleByDpi(54, dpi), cx + bw / 2, cy + ScaleByDpi(54, dpi) + bh};
    HBRUSH accent = CreateSolidBrush(RGB(0x00, 0x89, 0x8A));
    HPEN pen = CreatePen(PS_SOLID, 1, RGB(0x00, 0x89, 0x8A));
    HGDIOBJ old_b = SelectObject(hdc, accent);
    HGDIOBJ old_p = SelectObject(hdc, pen);
    RoundRect(hdc, retry_rect_.left, retry_rect_.top, retry_rect_.right, retry_rect_.bottom,
              ScaleByDpi(8, dpi), ScaleByDpi(8, dpi));
    SelectObject(hdc, old_b);
    SelectObject(hdc, old_p);
    DeleteObject(accent);
    DeleteObject(pen);

    SelectObject(hdc, detail_font_);
    SetTextColor(hdc, RGB(0xFF, 0xFF, 0xFF));
    DrawTextW(hdc, L"重试启动", -1, &retry_rect_, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
  } else {
    retry_rect_ = {};
  }

  SelectObject(hdc, old_font);
}

void MainWindow::HandleTrayCommand(UINT cmd) {
  switch (cmd) {
    case IDM_TRAY_SHOW:
      ShowAndActivate();
      break;
    case IDM_TRAY_BACKUP:
      if (server_) server_->TriggerBackupAsync();
      break;
    case IDM_TRAY_EXIT:
      ExitGracefully();
      break;
    default:
      break;
  }
}

void MainWindow::ExitGracefully() {
  if (quitting_) return;
  quitting_ = true;
  if (webview_) {
    webview_->Close();
    webview_.reset();
  }
  tray_.Destroy();
  if (server_) server_->Stop();
  DestroyWindow(hwnd_);
}

LRESULT CALLBACK MainWindow::WndProcStatic(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  MainWindow* self = nullptr;
  if (msg == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lp);
    self = static_cast<MainWindow*>(cs->lpCreateParams);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    self->hwnd_ = hwnd;
  } else {
    self = reinterpret_cast<MainWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  }
  if (self) return self->HandleMessage(msg, wp, lp);
  return DefWindowProcW(hwnd, msg, wp, lp);
}

LRESULT MainWindow::HandleMessage(UINT msg, WPARAM wp, LPARAM lp) {
  if (activate_msg_ != 0 && msg == activate_msg_) {
    ShowAndActivate();
    return 0;
  }
  if (taskbar_created_msg_ != 0 && msg == taskbar_created_msg_) {
    tray_.Recreate();
    return 0;
  }

  switch (msg) {
    case WM_ECHO_POST: {
      auto* fn = reinterpret_cast<std::function<void()>*>(lp);
      if (fn) {
        (*fn)();
        delete fn;
      }
      return 0;
    }

    case WM_ECHO_TRAY: {
      const UINT ev = LOWORD(lp);
      if (ev == WM_LBUTTONUP || ev == WM_LBUTTONDBLCLK) {
        ShowAndActivate();
      } else if (ev == WM_RBUTTONUP || ev == WM_CONTEXTMENU) {
        tray_.ShowContextMenu(hwnd_);
      }
      return 0;
    }

    case WM_ECHO_CHILD_EXITED:
      if (!quitting_) {
        status_title_ = L"回响后台服务已退出";
        status_detail_ = L"点击下方按钮重新启动后台服务。";
        can_retry_ = true;
        if (webview_) {
          webview_->Close();
          webview_.reset();
        }
        InvalidateRect(hwnd_, nullptr, TRUE);
      }
      return 0;

    case WM_COMMAND:
      HandleTrayCommand(LOWORD(wp));
      return 0;

    case WM_NCCALCSIZE: {
      if (wp == TRUE) {
        auto* ncp = reinterpret_cast<NCCALCSIZE_PARAMS*>(lp);
        const int orig_top = ncp->rgrc[0].top;
        const LRESULT def_res = DefWindowProcW(hwnd_, msg, wp, lp);
        if (def_res != 0) return def_res;

        if (IsZoomed(hwnd_)) {
          HMONITOR mon = MonitorFromWindow(hwnd_, MONITOR_DEFAULTTONEAREST);
          MONITORINFO mi{};
          mi.cbSize = sizeof(mi);
          if (GetMonitorInfoW(mon, &mi)) {
            ncp->rgrc[0] = mi.rcWork;
            // 自动隐藏任务栏时底边留 1px，确保鼠标贴底可唤出任务栏
            if (mi.rcWork.top == mi.rcMonitor.top &&
                mi.rcWork.bottom == mi.rcMonitor.bottom &&
                mi.rcWork.left == mi.rcMonitor.left &&
                mi.rcWork.right == mi.rcMonitor.right) {
              APPBARDATA abd{};
              abd.cbSize = sizeof(abd);
              if ((SHAppBarMessage(ABM_GETSTATE, &abd) & ABS_AUTOHIDE) != 0) {
                ncp->rgrc[0].bottom -= 1;
              }
            }
          } else {
            const UINT dpi = WindowDpi(hwnd_);
            const int pad = GetSystemMetricsForDpi(SM_CYFRAME, dpi) +
                            GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
            ncp->rgrc[0].top = orig_top + pad;
          }
        } else {
          // 普通态将顶栏非客户区清零，使页面内容顶满窗口顶部
          ncp->rgrc[0].top = orig_top;
        }
        return 0;
      }
      break;
    }

    case WM_NCHITTEST: {
      LRESULT hit = DefWindowProcW(hwnd_, msg, wp, lp);
      if (IsZoomed(hwnd_)) {
        if (hit == HTLEFT || hit == HTRIGHT || hit == HTTOP || hit == HTBOTTOM ||
            hit == HTTOPLEFT || hit == HTTOPRIGHT || hit == HTBOTTOMLEFT || hit == HTBOTTOMRIGHT) {
          return HTCLIENT;
        }
        return hit;
      }
      if (hit == HTCLIENT) {
        RECT wr{};
        GetWindowRect(hwnd_, &wr);
        const UINT dpi = WindowDpi(hwnd_);
        const int border = ScaleByDpi(kResizeBorderDip, dpi);
        const int frame_x = GetSystemMetricsForDpi(SM_CXFRAME, dpi) +
                            GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
        const int frame_y = GetSystemMetricsForDpi(SM_CYFRAME, dpi) +
                            GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
        const int edge_x = (std::max)(frame_x, border);
        const int edge_y = (std::max)(frame_y, border);
        const int x = GET_X_LPARAM(lp);
        const int y = GET_Y_LPARAM(lp);
        const bool on_left = x < wr.left + edge_x;
        const bool on_right = x >= wr.right - edge_x;
        const bool on_top = y < wr.top + border;
        const bool on_bottom = y >= wr.bottom - edge_y;
        if (on_top && on_left) return HTTOPLEFT;
        if (on_top && on_right) return HTTOPRIGHT;
        if (on_bottom && on_left) return HTBOTTOMLEFT;
        if (on_bottom && on_right) return HTBOTTOMRIGHT;
        if (on_top) return HTTOP;
        if (on_left) return HTLEFT;
        if (on_right) return HTRIGHT;
        if (on_bottom) return HTBOTTOM;
        if (!webview_ && y < wr.top + ScaleByDpi(48, dpi)) {
          return HTCAPTION;
        }
      }
      return hit;
    }

    case WM_DWMCOMPOSITIONCHANGED:
      ExtendFrameIntoClient(hwnd_);
      return 0;

    case WM_SIZE: {
      if (wp != SIZE_MINIMIZED) {
        RECT rc{};
        GetClientRect(hwnd_, &rc);
        if (webview_) {
          webview_->Resize(rc);
          if (wp == SIZE_MAXIMIZED || wp == SIZE_RESTORED) {
            webview_->NotifyMaximized(wp == SIZE_MAXIMIZED);
          }
        }
      }
      return 0;
    }

    case WM_GETMINMAXINFO: {
      auto* mmi = reinterpret_cast<MINMAXINFO*>(lp);
      const UINT dpi = WindowDpi(hwnd_);
      mmi->ptMinTrackSize.x = ScaleByDpi(kMinWidthDip, dpi);
      mmi->ptMinTrackSize.y = ScaleByDpi(kMinHeightDip, dpi);
      return 0;
    }

    case WM_DPICHANGED: {
      const UINT dpi = HIWORD(wp);
      if (title_font_) DeleteObject(title_font_);
      if (detail_font_) DeleteObject(detail_font_);
      title_font_ = CreateUiFont(13, FW_SEMIBOLD, dpi);
      detail_font_ = CreateUiFont(10, FW_NORMAL, dpi);
      if (const auto* suggested = reinterpret_cast<const RECT*>(lp)) {
        SetWindowPos(hwnd_, nullptr,
                     suggested->left, suggested->top,
                     suggested->right - suggested->left,
                     suggested->bottom - suggested->top,
                     SWP_NOZORDER | SWP_NOACTIVATE);
      }
      return 0;
    }

    case WM_SETTINGCHANGE: {
      if (theme_ == ThemeChoice::kSystem && lp != 0 &&
          std::wcscmp(reinterpret_cast<const wchar_t*>(lp), L"ImmersiveColorSet") == 0) {
        ApplyThemeToWindow(theme_);
      }
      return 0;
    }

    case WM_LBUTTONUP: {
      if (can_retry_ && !webview_) {
        POINT pt{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
        if (PtInRect(&retry_rect_, pt)) {
          StartBackend();
          return 0;
        }
      }
      break;
    }

    case WM_ERASEBKGND:
      return 1;

    case WM_PAINT: {
      PAINTSTRUCT ps{};
      HDC hdc = BeginPaint(hwnd_, &ps);
      RECT rc{};
      GetClientRect(hwnd_, &rc);
      if (!webview_) {
        PaintStatusOverlay(hdc, rc);
      } else {
        FillRect(hdc, &rc, bg_brush_);
      }
      EndPaint(hwnd_, &ps);
      return 0;
    }

    case WM_CLOSE:
      // 点关闭默认藏入系统托盘保持后台备份，从托盘菜单选「退出」才真正结束进程
      if (!quitting_) {
        ShowWindow(hwnd_, SW_HIDE);
        return 0;
      }
      break;

    case WM_DESTROY:
      tray_.Destroy();
      PostQuitMessage(0);
      return 0;

    default:
      break;
  }

  return DefWindowProcW(hwnd_, msg, wp, lp);
}

}  // namespace echo
