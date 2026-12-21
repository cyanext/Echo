#include "theme.h"

#include <dwmapi.h>

#include <filesystem>

#include "util.h"

namespace echo {

namespace {

constexpr DWORD kDwmwaUseImmersiveDarkModeBefore20H1 = 19;
constexpr DWORD kDwmwaUseImmersiveDarkMode = 20;
constexpr DWORD kDwmwaWindowCornerPreference = 33;
constexpr DWORD kDwmwaCaptionColor = 35;
constexpr DWORD kDwmwaTextColor = 36;
constexpr DWORD kDwmwcpRound = 2;

std::wstring ShellConfigPath() {
  return (std::filesystem::path(DataDir()) / L"shell.json").wstring();
}

const char* ThemeName(ThemeChoice c) {
  switch (c) {
    case ThemeChoice::kLight: return "light";
    case ThemeChoice::kDark: return "dark";
    case ThemeChoice::kSystem:
    default: return "system";
  }
}

}  // namespace

bool ParseThemeChoice(std::string_view raw, ThemeChoice& out) {
  std::string s = ToLowerAscii(Trim(raw));
  if (s == "system") {
    out = ThemeChoice::kSystem;
    return true;
  }
  if (s == "light") {
    out = ThemeChoice::kLight;
    return true;
  }
  if (s == "dark") {
    out = ThemeChoice::kDark;
    return true;
  }
  return false;
}

ThemeChoice LoadSavedTheme() {
  auto content = ReadFileUtf8(ShellConfigPath());
  if (!content) return ThemeChoice::kSystem;
  ThemeChoice choice = ThemeChoice::kSystem;
  if (ParseThemeChoice(JsonExtractString(*content, "theme"), choice)) {
    return choice;
  }
  return ThemeChoice::kSystem;
}

bool SaveThemeChoice(ThemeChoice choice) {
  const std::string body = std::string("{\"theme\":") + JsonQuote(ThemeName(choice)) + "}\n";
  return WriteFileUtf8Atomic(ShellConfigPath(), body);
}

bool IsSystemDarkMode() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER,
                    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                    0, KEY_READ, &key) != ERROR_SUCCESS) {
    return false;
  }
  DWORD val = 1;
  DWORD size = sizeof(val);
  DWORD type = 0;
  bool dark = false;
  if (RegQueryValueExW(key, L"AppsUseLightTheme", nullptr, &type,
                       reinterpret_cast<LPBYTE>(&val), &size) == ERROR_SUCCESS &&
      type == REG_DWORD) {
    dark = (val == 0);
  }
  RegCloseKey(key);
  return dark;
}

bool IsEffectiveDark(ThemeChoice choice) {
  if (choice == ThemeChoice::kDark) return true;
  if (choice == ThemeChoice::kLight) return false;
  return IsSystemDarkMode();
}

void ApplyWindowTheme(HWND hwnd, ThemeChoice choice) {
  if (!hwnd || !IsWindow(hwnd)) return;
  const BOOL dark = IsEffectiveDark(choice) ? TRUE : FALSE;

  if (FAILED(DwmSetWindowAttribute(hwnd, kDwmwaUseImmersiveDarkMode, &dark, sizeof(dark)))) {
    DwmSetWindowAttribute(hwnd, kDwmwaUseImmersiveDarkModeBefore20H1, &dark, sizeof(dark));
  }

  COLORREF caption = dark ? kBgDarkColor : kBgLightColor;
  COLORREF text = dark ? kFgDarkColor : kFgLightColor;
  DwmSetWindowAttribute(hwnd, kDwmwaCaptionColor, &caption, sizeof(caption));
  DwmSetWindowAttribute(hwnd, kDwmwaTextColor, &text, sizeof(text));

  DWORD corner = kDwmwcpRound;
  DwmSetWindowAttribute(hwnd, kDwmwaWindowCornerPreference, &corner, sizeof(corner));
}

}  // namespace echo
