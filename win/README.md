# 回响 Windows 桌面应用

Windows 桌面外壳采用 **Win32 + WebView2 无边框一体化标题栏**架构（C++20，静态链接 `WebView2LoaderStatic.lib` 与 `/MT` 运行时），与 `mac/` 保持对称：

- `Echo.exe`：无边框桌面主窗口（保留 Win11 原生圆角、阴影、四边缩放与 Aero Snap）、系统托盘（关闭窗口默认隐藏至托盘继续后台备份）、深浅色主题同步、单实例唤醒，以及原生目录选择 / 资源管理器定位 / 剪贴板 / 开机自启桥接。
- `bin\echo.exe`：纯 Go 零 CGO 单二进制核心服务与 `ech` 命令行，由外壳通过 `CREATE_NO_WINDOW` + Win32 Job Object 托管生命周期（独立置于 `bin\` 子目录以避开 Windows 大小写不敏感文件名冲突）。

## 目录结构

- `CMakeLists.txt`：CMake 3.20+ 构建脚本，自动获取 `Microsoft.Web.WebView2` 与 `WIL` NuGet 包（支持 `ECHO_WIN_PACKAGES_DIR` 离线缓存）
- `build.ps1`：一键编译 `echo.exe` + `Echo.exe` 到 `win\dist\`（支持 `-Arch amd64|arm64`）
- `app.manifest` / `app.rc` / `resource.h` / `echo.ico`：Per-Monitor V2 DPI 清单、版本信息与多分辨率图标
- `src/`：`main.cpp`、`window.h/.cpp`、`webview.h/.cpp`、`tray.h/.cpp`、`server_proc.h/.cpp`、`theme.h/.cpp`、`util.h/.cpp`

## 构建方式

要求 Windows 10/11 + Go 1.24+ + Visual Studio 2022（MSVC C++20）+ CMake 3.20+：

```powershell
# 一键编译 Echo.exe + bin\echo.exe 到 win\dist\
.\win\build.ps1

# 或仅编译 Go 后端与命令行（支持在 macOS / Linux 交叉编译）
$env:CGO_ENABLED="0"; $env:GOOS="windows"; $env:GOARCH="amd64"
go build -trimpath -o win\dist\bin\echo.exe .\cmd\echo
```
