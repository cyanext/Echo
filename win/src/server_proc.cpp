#include "server_proc.h"

#include <cstdlib>
#include <filesystem>
#include <thread>
#include <vector>

#include "util.h"

namespace echo {

namespace {

std::wstring LocateHelperExe() {
  // Windows 文件系统大小写不敏感，Go 后端固定放于 bin\echo.exe 以避免与同目录 Echo.exe 冲突
  std::filesystem::path dir(ExeDirectory());
  return (dir / L"bin" / L"echo.exe").wstring();
}

}  // namespace

ServerProcess::~ServerProcess() {
  Stop();
}

ServerStartResult ServerProcess::Start(HWND notify_hwnd) {
  Stop();
  ServerStartResult res;
  helper_exe_ = LocateHelperExe();

  std::wstring cmd = L"\"" + helper_exe_ + L"\" serve --addr 127.0.0.1:0 --watch-stdin";
  std::vector<wchar_t> cmd_buf(cmd.begin(), cmd.end());
  cmd_buf.push_back(L'\0');

  SECURITY_ATTRIBUTES sa{sizeof(sa), nullptr, TRUE};
  HANDLE out_read = nullptr, out_write = nullptr;
  HANDLE in_read = nullptr, in_write = nullptr;
  if (!CreatePipe(&out_read, &out_write, &sa, 0) || !CreatePipe(&in_read, &in_write, &sa, 0)) {
    if (out_read) CloseHandle(out_read);
    if (out_write) CloseHandle(out_write);
    if (in_read) CloseHandle(in_read);
    if (in_write) CloseHandle(in_write);
    res.error = "创建服务通信管道失败";
    return res;
  }
  SetHandleInformation(out_read, HANDLE_FLAG_INHERIT, 0);
  SetHandleInformation(in_write, HANDLE_FLAG_INHERIT, 0);

  HANDLE job = CreateJobObjectW(nullptr, nullptr);
  if (job) {
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli{};
    jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    SetInformationJobObject(job, JobObjectExtendedLimitInformation, &jeli, sizeof(jeli));
  }

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
  si.wShowWindow = SW_HIDE;
  si.hStdInput = in_read;
  si.hStdOutput = out_write;
  si.hStdError = out_write;

  PROCESS_INFORMATION pi{};
  const BOOL ok = CreateProcessW(nullptr, cmd_buf.data(), nullptr, nullptr, TRUE,
                                 CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi);
  CloseHandle(out_write);
  CloseHandle(in_read);
  if (!ok) {
    CloseHandle(out_read);
    CloseHandle(in_write);
    if (job) CloseHandle(job);
    res.error = "无法启动 echo.exe 后台服务，请确认安装包完整";
    return res;
  }
  if (job) AssignProcessToJobObject(job, pi.hProcess);
  job_ = job;
  stdin_write_ = in_write;
  process_ = pi.hProcess;
  CloseHandle(pi.hThread);

  // 10 秒超时逐行读取启动握手 JSON：{"addr":"127.0.0.1:<port>","token":"<hex>"}
  std::string addr, token, cur_line;
  const ULONGLONG deadline = GetTickCount64() + 10000;
  int lines_read = 0;
  while (GetTickCount64() < deadline && lines_read < 32 && addr.empty()) {
    DWORD avail = 0;
    if (!PeekNamedPipe(out_read, nullptr, 0, nullptr, &avail, nullptr)) break;
    if (avail == 0) {
      if (WaitForSingleObject(process_, 25) == WAIT_OBJECT_0) break;
      continue;
    }
    char buf[1024];
    DWORD got = 0;
    if (!ReadFile(out_read, buf, sizeof(buf), &got, nullptr) || got == 0) break;
    for (DWORD i = 0; i < got; ++i) {
      if (buf[i] == '\n') {
        ++lines_read;
        std::string a = JsonExtractString(cur_line, "addr");
        if (!a.empty()) {
          addr = a;
          token = JsonExtractString(cur_line, "token");
          break;
        }
        cur_line.clear();
      } else if (buf[i] != '\r') {
        cur_line.push_back(buf[i]);
      }
    }
  }

  if (addr.empty()) {
    CloseHandle(out_read);
    Stop();
    res.error = "回响服务启动超时，未收到监听地址";
    return res;
  }

  const size_t colon = addr.rfind(':');
  if (colon != std::string::npos) {
    host_ = Utf8ToWide(addr.substr(0, colon));
    port_ = static_cast<INTERNET_PORT>(std::atoi(addr.substr(colon + 1).c_str()));
  }
  token_ = Utf8ToWide(token);

  // 持续排空子进程输出管道，防止缓冲区写满阻塞
  std::thread([out_read]() {
    char scratch[4096];
    DWORD got = 0;
    while (ReadFile(out_read, scratch, sizeof(scratch), &got, nullptr) && got > 0) {
    }
    CloseHandle(out_read);
  }).detach();

  // 监听后台服务异常退出
  HANDLE watch_proc = nullptr;
  if (DuplicateHandle(GetCurrentProcess(), process_, GetCurrentProcess(), &watch_proc,
                      SYNCHRONIZE, FALSE, 0)) {
    std::thread([watch_proc, notify_hwnd]() {
      WaitForSingleObject(watch_proc, INFINITE);
      CloseHandle(watch_proc);
      if (notify_hwnd && IsWindow(notify_hwnd)) {
        PostMessageW(notify_hwnd, WM_ECHO_CHILD_EXITED, 0, 0);
      }
    }).detach();
  }

  res.ok = true;
  res.base_url = "http://" + addr + "/";
  res.token = token;
  return res;
}

namespace {

bool PostLocalApi(const std::wstring& host, INTERNET_PORT port, const std::wstring& token, const wchar_t* path) {
  if (host.empty() || port == 0 || token.empty()) return false;
  bool ok = false;
  HINTERNET hSession = WinHttpOpen(L"EchoWinShell/1.0", WINHTTP_ACCESS_TYPE_NO_PROXY,
                                   WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  if (hSession) {
    HINTERNET hConnect = WinHttpConnect(hSession, host.c_str(), port, 0);
    if (hConnect) {
      HINTERNET hReq = WinHttpOpenRequest(hConnect, L"POST", path, nullptr,
                                          WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, 0);
      if (hReq) {
        std::wstring hdr = L"X-Echo-Token: " + token + L"\r\nContent-Type: application/json\r\n";
        if (WinHttpSendRequest(hReq, hdr.c_str(), static_cast<DWORD>(hdr.size()),
                               const_cast<char*>("{}"), 2, 2, 0) &&
            WinHttpReceiveResponse(hReq, nullptr)) {
          ok = true;
        }
        WinHttpCloseHandle(hReq);
      }
      WinHttpCloseHandle(hConnect);
    }
    WinHttpCloseHandle(hSession);
  }
  return ok;
}

}  // namespace

void ServerProcess::TriggerBackupAsync() const {
  const std::wstring host = host_;
  const INTERNET_PORT port = port_;
  const std::wstring token = token_;
  const std::wstring helper = helper_exe_;
  std::thread([host, port, token, helper]() {
    if (!PostLocalApi(host, port, token, L"/api/backup") && !helper.empty()) {
      std::wstring cmd = L"\"" + helper + L"\" backup";
      std::vector<wchar_t> buf(cmd.begin(), cmd.end());
      buf.push_back(L'\0');
      STARTUPINFOW si{};
      si.cb = sizeof(si);
      si.dwFlags = STARTF_USESHOWWINDOW;
      si.wShowWindow = SW_HIDE;
      PROCESS_INFORMATION pi{};
      if (CreateProcessW(nullptr, buf.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW,
                         nullptr, nullptr, &si, &pi)) {
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
      }
    }
  }).detach();
}

void ServerProcess::Stop() {
  if (stdin_write_) {
    CloseHandle(stdin_write_);
    stdin_write_ = nullptr;
  }
  if (process_) {
    if (WaitForSingleObject(process_, 2500) != WAIT_OBJECT_0) {
      TerminateProcess(process_, 0);
      WaitForSingleObject(process_, 1500);
    }
    CloseHandle(process_);
    process_ = nullptr;
  }
  if (job_) {
    CloseHandle(job_);
    job_ = nullptr;
  }
  host_.clear();
  port_ = 0;
  token_.clear();
}

}  // namespace echo
