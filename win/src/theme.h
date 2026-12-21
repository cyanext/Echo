#pragma once

#include <windows.h>

#include <string_view>

namespace echo {

enum class ThemeChoice {
  kSystem,
  kLight,
  kDark,
};

// 与 web/css/tokens.css 保持一致的首帧窗口底色（零白闪）
inline constexpr COLORREF kBgLightColor = RGB(0xFF, 0xFF, 0xFF);
inline constexpr COLORREF kBgDarkColor = RGB(0x18, 0x19, 0x1D);
inline constexpr COLORREF kFgLightColor = RGB(0x18, 0x18, 0x1B);
inline constexpr COLORREF kFgDarkColor = RGB(0xE8, 0xE9, 0xED);

bool ParseThemeChoice(std::string_view raw, ThemeChoice& out);
ThemeChoice LoadSavedTheme();
bool SaveThemeChoice(ThemeChoice choice);
bool IsSystemDarkMode();
bool IsEffectiveDark(ThemeChoice choice);
void ApplyWindowTheme(HWND hwnd, ThemeChoice choice);

}  // namespace echo
