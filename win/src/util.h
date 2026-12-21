#pragma once

#include <windows.h>

#include <functional>
#include <optional>
#include <string>
#include <string_view>

namespace echo {

inline constexpr wchar_t kSingleInstanceMutex[] = L"Local\\CyanextEchoSingleInstance";
inline constexpr wchar_t kActivateMessageName[] = L"CyanextEchoActivateWindow";
inline constexpr wchar_t kMainWindowClass[] = L"CyanextEchoMainWindow";

inline constexpr UINT WM_ECHO_POST = WM_APP + 10;
inline constexpr UINT WM_ECHO_TRAY = WM_APP + 11;
inline constexpr UINT WM_ECHO_CHILD_EXITED = WM_APP + 12;

struct Origin {
  std::string scheme;
  std::string host;
  int port = 0;

  std::string Serialized() const;
  bool MatchesUrl(std::string_view url) const;
};

std::string WideToUtf8(std::wstring_view ws);
std::wstring Utf8ToWide(std::string_view s);
std::string Trim(std::string_view s);
std::string ToLowerAscii(std::string_view s);

std::wstring ExePath();
std::wstring ExeDirectory();
std::wstring DataDir();
std::wstring WebViewDataDir();
bool EnsureDirectory(const std::wstring& dir);

std::optional<std::string> ReadFileUtf8(const std::wstring& path);
bool WriteFileUtf8Atomic(const std::wstring& path, std::string_view content);

std::optional<Origin> ParseOrigin(std::string_view url);
bool IsAllowedInternalScheme(std::string_view url);
bool IsExternalUrl(std::string_view url);

std::string JsonQuote(std::string_view s);
std::string JsonExtractString(std::string_view json, std::string_view key);
std::optional<int> JsonExtractInt(std::string_view json, std::string_view key);
std::optional<bool> JsonExtractBool(std::string_view json, std::string_view key);

bool CopyTextToClipboard(HWND owner, std::string_view utf8);
std::optional<std::string> PickFolderDialog(HWND owner, std::string_view initial_dir_utf8);
bool RevealInExplorer(std::string_view path_utf8);
bool SetLaunchAtLogin(bool enabled);

void PostToUi(HWND hwnd, std::function<void()> fn);

}  // namespace echo
