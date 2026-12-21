#include "util.h"

#include <shellapi.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <shobjidl.h>
#include <wil/com.h>
#include <wil/resource.h>

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <vector>

namespace echo {

namespace {

int DefaultPortForScheme(std::string_view scheme) {
  if (scheme == "http") return 80;
  if (scheme == "https") return 443;
  return 0;
}

bool LocateJsonValueStart(std::string_view json, std::string_view key, size_t& out_pos) {
  const std::string pat = "\"" + std::string(key) + "\"";
  size_t search_from = 0;
  while (search_from < json.size()) {
    const size_t pos = json.find(pat, search_from);
    if (pos == std::string_view::npos) return false;
    size_t i = pos + pat.size();
    while (i < json.size() && std::isspace(static_cast<unsigned char>(json[i]))) ++i;
    if (i < json.size() && json[i] == ':') {
      ++i;
      while (i < json.size() && std::isspace(static_cast<unsigned char>(json[i]))) ++i;
      out_pos = i;
      return true;
    }
    search_from = pos + pat.size();
  }
  return false;
}

void AppendUtf8CodePoint(std::string& out, uint32_t cp) {
  if (cp <= 0x7F) {
    out.push_back(static_cast<char>(cp));
  } else if (cp <= 0x7FF) {
    out.push_back(static_cast<char>(0xC0 | ((cp >> 6) & 0x1F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else if (cp <= 0xFFFF) {
    out.push_back(static_cast<char>(0xE0 | ((cp >> 12) & 0x0F)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else if (cp <= 0x10FFFF) {
    out.push_back(static_cast<char>(0xF0 | ((cp >> 18) & 0x07)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  }
}

bool ParseHex4(std::string_view s, size_t pos, uint32_t& out) {
  if (pos + 4 > s.size()) return false;
  uint32_t val = 0;
  for (size_t i = 0; i < 4; ++i) {
    const unsigned char c = static_cast<unsigned char>(s[pos + i]);
    val <<= 4;
    if (c >= '0' && c <= '9') val |= static_cast<uint32_t>(c - '0');
    else if (c >= 'a' && c <= 'f') val |= static_cast<uint32_t>(c - 'a' + 10);
    else if (c >= 'A' && c <= 'F') val |= static_cast<uint32_t>(c - 'A' + 10);
    else return false;
  }
  out = val;
  return true;
}

}  // namespace

std::string Origin::Serialized() const {
  if (scheme.empty() || host.empty()) return {};
  if (port > 0 && port != DefaultPortForScheme(scheme)) {
    return scheme + "://" + host + ":" + std::to_string(port);
  }
  return scheme + "://" + host;
}

bool Origin::MatchesUrl(std::string_view url) const {
  auto other = ParseOrigin(url);
  if (!other) return false;
  return scheme == other->scheme && host == other->host && port == other->port;
}

std::string WideToUtf8(std::wstring_view ws) {
  if (ws.empty()) return {};
  const int n = WideCharToMultiByte(CP_UTF8, 0, ws.data(), static_cast<int>(ws.size()),
                                    nullptr, 0, nullptr, nullptr);
  if (n <= 0) return {};
  std::string out(static_cast<size_t>(n), '\0');
  WideCharToMultiByte(CP_UTF8, 0, ws.data(), static_cast<int>(ws.size()),
                      out.data(), n, nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(std::string_view s) {
  if (s.empty()) return {};
  const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  if (n <= 0) return {};
  std::wstring out(static_cast<size_t>(n), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), n);
  return out;
}

std::string Trim(std::string_view s) {
  size_t b = 0;
  size_t e = s.size();
  while (b < e && std::isspace(static_cast<unsigned char>(s[b]))) ++b;
  while (e > b && std::isspace(static_cast<unsigned char>(s[e - 1]))) --e;
  return std::string(s.substr(b, e - b));
}

std::string ToLowerAscii(std::string_view s) {
  std::string out(s);
  for (char& c : out) {
    if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
  }
  return out;
}

std::wstring ExePath() {
  std::wstring buf(MAX_PATH, L'\0');
  for (;;) {
    DWORD len = GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()));
    if (len == 0) return {};
    if (len < buf.size() - 1) {
      buf.resize(len);
      return buf;
    }
    buf.resize(buf.size() * 2);
  }
}

std::wstring ExeDirectory() {
  std::filesystem::path p(ExePath());
  return p.parent_path().wstring();
}

std::wstring DataDir() {
  wil::unique_cotaskmem_string local_app_data;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local_app_data)) &&
      local_app_data) {
    return (std::filesystem::path(local_app_data.get()) / L"Echo").wstring();
  }
  return (std::filesystem::path(ExeDirectory()) / L"data").wstring();
}

std::wstring WebViewDataDir() {
  return (std::filesystem::path(DataDir()) / L"WebView2").wstring();
}

bool EnsureDirectory(const std::wstring& dir) {
  if (dir.empty()) return false;
  std::error_code ec;
  std::filesystem::create_directories(dir, ec);
  return !ec;
}

std::optional<std::string> ReadFileUtf8(const std::wstring& path) {
  std::ifstream in(std::filesystem::path(path), std::ios::binary);
  if (!in.is_open()) return std::nullopt;
  std::ostringstream ss;
  ss << in.rdbuf();
  return ss.str();
}

bool WriteFileUtf8Atomic(const std::wstring& path, std::string_view content) {
  std::filesystem::path target(path);
  if (!EnsureDirectory(target.parent_path().wstring())) return false;
  std::filesystem::path tmp = target;
  tmp += L".tmp";
  {
    std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
    if (!out.is_open()) return false;
    out.write(content.data(), static_cast<std::streamsize>(content.size()));
    if (!out.good()) return false;
  }
  return MoveFileExW(tmp.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != FALSE;
}

std::optional<Origin> ParseOrigin(std::string_view url) {
  const size_t sep = url.find("://");
  if (sep == std::string_view::npos || sep == 0) return std::nullopt;
  std::string scheme = ToLowerAscii(url.substr(0, sep));
  if (scheme != "http" && scheme != "https") return std::nullopt;

  size_t host_start = sep + 3;
  size_t host_end = url.find_first_of("/?#", host_start);
  std::string_view authority = (host_end == std::string_view::npos)
                                   ? url.substr(host_start)
                                   : url.substr(host_start, host_end - host_start);
  if (authority.empty() || authority.find('@') != std::string_view::npos) return std::nullopt;

  std::string host;
  int port = DefaultPortForScheme(scheme);

  if (authority.front() == '[') {
    const size_t close = authority.find(']');
    if (close == std::string_view::npos) return std::nullopt;
    host = ToLowerAscii(authority.substr(0, close + 1));
    if (close + 1 < authority.size()) {
      if (authority[close + 1] != ':') return std::nullopt;
      try {
        port = std::stoi(std::string(authority.substr(close + 2)));
      } catch (...) {
        return std::nullopt;
      }
    }
  } else {
    const size_t colon = authority.rfind(':');
    if (colon != std::string_view::npos) {
      host = ToLowerAscii(authority.substr(0, colon));
      try {
        port = std::stoi(std::string(authority.substr(colon + 1)));
      } catch (...) {
        return std::nullopt;
      }
    } else {
      host = ToLowerAscii(authority);
    }
  }
  if (host.empty() || port <= 0 || port > 65535) return std::nullopt;
  return Origin{std::move(scheme), std::move(host), port};
}

bool IsAllowedInternalScheme(std::string_view url) {
  std::string lower = ToLowerAscii(url.substr(0, (std::min)(url.size(), size_t{10})));
  return lower.rfind("about:", 0) == 0 || lower.rfind("blob:", 0) == 0 || lower.rfind("data:", 0) == 0;
}

bool IsExternalUrl(std::string_view url) {
  std::string lower = ToLowerAscii(url.substr(0, (std::min)(url.size(), size_t{10})));
  return lower.rfind("http://", 0) == 0 || lower.rfind("https://", 0) == 0 || lower.rfind("mailto:", 0) == 0;
}

std::string JsonQuote(std::string_view s) {
  std::string out;
  out.reserve(s.size() + 2);
  out.push_back('"');
  for (unsigned char c : s) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\b': out += "\\b"; break;
      case '\f': out += "\\f"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default:
        if (c < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned>(c));
          out += buf;
        } else {
          out.push_back(static_cast<char>(c));
        }
        break;
    }
  }
  out.push_back('"');
  return out;
}

std::string JsonExtractString(std::string_view json, std::string_view key) {
  size_t i = 0;
  if (!LocateJsonValueStart(json, key, i) || i >= json.size() || json[i] != '"') return {};
  ++i;
  std::string out;
  while (i < json.size()) {
    const char c = json[i++];
    if (c == '"') return out;
    if (c == '\\' && i < json.size()) {
      const char esc = json[i++];
      switch (esc) {
        case '"': out.push_back('"'); break;
        case '\\': out.push_back('\\'); break;
        case '/': out.push_back('/'); break;
        case 'b': out.push_back('\b'); break;
        case 'f': out.push_back('\f'); break;
        case 'n': out.push_back('\n'); break;
        case 'r': out.push_back('\r'); break;
        case 't': out.push_back('\t'); break;
        case 'u': {
          uint32_t cp = 0;
          if (ParseHex4(json, i, cp)) {
            i += 4;
            // 处理 UTF-16 代理对（如 emoji）
            if (cp >= 0xD800 && cp <= 0xDBFF && i + 6 <= json.size() &&
                json[i] == '\\' && json[i + 1] == 'u') {
              uint32_t low = 0;
              if (ParseHex4(json, i + 2, low) && low >= 0xDC00 && low <= 0xDFFF) {
                i += 6;
                cp = 0x10000 + (((cp - 0xD800) << 10) | (low - 0xDC00));
              }
            }
            AppendUtf8CodePoint(out, cp);
          }
          break;
        }
        default: out.push_back(esc); break;
      }
    } else {
      out.push_back(c);
    }
  }
  return out;
}

std::optional<int> JsonExtractInt(std::string_view json, std::string_view key) {
  size_t i = 0;
  if (!LocateJsonValueStart(json, key, i) || i >= json.size()) return std::nullopt;
  size_t end = i;
  if (json[end] == '-') ++end;
  while (end < json.size() && std::isdigit(static_cast<unsigned char>(json[end]))) ++end;
  if (end == i || (end == i + 1 && json[i] == '-')) return std::nullopt;
  try {
    return std::stoi(std::string(json.substr(i, end - i)));
  } catch (...) {
    return std::nullopt;
  }
}

std::optional<bool> JsonExtractBool(std::string_view json, std::string_view key) {
  size_t i = 0;
  if (!LocateJsonValueStart(json, key, i)) return std::nullopt;
  if (json.substr(i, 4) == "true") return true;
  if (json.substr(i, 5) == "false") return false;
  return std::nullopt;
}

bool CopyTextToClipboard(HWND owner, std::string_view utf8) {
  std::wstring ws = Utf8ToWide(utf8);
  if (!OpenClipboard(owner)) return false;
  EmptyClipboard();
  const size_t bytes = (ws.size() + 1) * sizeof(wchar_t);
  HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, bytes);
  if (!mem) {
    CloseClipboard();
    return false;
  }
  void* dst = GlobalLock(mem);
  if (dst) {
    std::memcpy(dst, ws.c_str(), bytes);
    GlobalUnlock(mem);
    SetClipboardData(CF_UNICODETEXT, mem);
  } else {
    GlobalFree(mem);
  }
  CloseClipboard();
  return dst != nullptr;
}

std::optional<std::string> PickFolderDialog(HWND owner, std::string_view initial_dir_utf8) {
  wil::com_ptr<IFileOpenDialog> dlg;
  if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dlg))) ||
      !dlg) {
    return std::nullopt;
  }
  DWORD opts = 0;
  if (SUCCEEDED(dlg->GetOptions(&opts))) {
    dlg->SetOptions(opts | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
  }
  dlg->SetTitle(L"选择文件夹");

  if (!initial_dir_utf8.empty()) {
    std::wstring init_w = Utf8ToWide(initial_dir_utf8);
    std::error_code ec;
    if (std::filesystem::exists(init_w, ec)) {
      wil::com_ptr<IShellItem> folder;
      if (SUCCEEDED(SHCreateItemFromParsingName(init_w.c_str(), nullptr, IID_PPV_ARGS(&folder))) &&
          folder) {
        dlg->SetFolder(folder.get());
      }
    }
  }

  if (FAILED(dlg->Show(owner))) return std::nullopt;
  wil::com_ptr<IShellItem> item;
  if (FAILED(dlg->GetResult(&item)) || !item) return std::nullopt;
  wil::unique_cotaskmem_string path;
  if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) || !path) return std::nullopt;
  return WideToUtf8(path.get());
}

bool RevealInExplorer(std::string_view path_utf8) {
  if (path_utf8.empty()) return false;
  std::wstring w = Utf8ToWide(path_utf8);
  std::replace(w.begin(), w.end(), L'/', L'\\');
  PIDLIST_ABSOLUTE pidl = ILCreateFromPathW(w.c_str());
  if (pidl) {
    HRESULT hr = SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
    ILFree(pidl);
    if (SUCCEEDED(hr)) return true;
  }
  std::wstring param = L"/select,\"" + w + L"\"";
  return reinterpret_cast<INT_PTR>(
             ShellExecuteW(nullptr, L"open", L"explorer.exe", param.c_str(), nullptr, SW_SHOWNORMAL)) > 32;
}

bool SetLaunchAtLogin(bool enabled) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER,
                      L"Software\\Microsoft\\Windows\\CurrentVersion\\Run",
                      0, nullptr, REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr,
                      &key, nullptr) != ERROR_SUCCESS) {
    return false;
  }
  LSTATUS st = ERROR_SUCCESS;
  if (enabled) {
    std::wstring cmd = L"\"" + ExePath() + L"\"";
    st = RegSetValueExW(key, L"Echo", 0, REG_SZ,
                        reinterpret_cast<const BYTE*>(cmd.c_str()),
                        static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t)));
  } else {
    st = RegDeleteValueW(key, L"Echo");
    if (st == ERROR_FILE_NOT_FOUND) st = ERROR_SUCCESS;
  }
  RegCloseKey(key);
  return st == ERROR_SUCCESS;
}

void PostToUi(HWND hwnd, std::function<void()> fn) {
  if (!hwnd || !IsWindow(hwnd)) return;
  auto* task = new std::function<void()>(std::move(fn));
  if (!PostMessageW(hwnd, WM_ECHO_POST, 0, reinterpret_cast<LPARAM>(task))) {
    delete task;
  }
}

}  // namespace echo
