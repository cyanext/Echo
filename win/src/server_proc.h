#pragma once

#include <windows.h>
#include <winhttp.h>

#include <string>

namespace echo {

struct ServerStartResult {
  bool ok = false;
  std::string base_url;
  std::string token;
  std::string error;
};

class ServerProcess {
 public:
  ~ServerProcess();

  ServerProcess(const ServerProcess&) = delete;
  ServerProcess& operator=(const ServerProcess&) = delete;
  ServerProcess() = default;

  ServerStartResult Start(HWND notify_hwnd);
  void TriggerBackupAsync() const;
  void Stop();

 private:
  HANDLE process_ = nullptr;
  HANDLE job_ = nullptr;
  HANDLE stdin_write_ = nullptr;
  std::wstring helper_exe_;
  std::wstring host_;
  INTERNET_PORT port_ = 0;
  std::wstring token_;
};

}  // namespace echo
