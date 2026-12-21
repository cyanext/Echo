cmake_minimum_required(VERSION 3.20)
project(Echo LANGUAGES CXX)

if(NOT WIN32)
  message(FATAL_ERROR "win/CMakeLists.txt 仅支持 Windows 构建（MSVC + Win32 + WebView2）")
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# 使用静态 CRT（/MT），产出的 Echo.exe 无需额外安装 VC++ Redistributable
if(MSVC)
  set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
endif()

# 自动从 cmd/echo/main.go 读取版本号，也可通过 -DECHO_VERSION=x.y.z 覆盖
set(ECHO_VERSION "" CACHE STRING "回响应用版本号")
if(NOT ECHO_VERSION)
  set(_ver_file "${CMAKE_CURRENT_SOURCE_DIR}/../cmd/echo/main.go")
  if(EXISTS "${_ver_file}")
    file(STRINGS "${_ver_file}" _ver_lines REGEX "Version = \"[0-9]+\\.[0-9]+\\.[0-9]+")
    if(_ver_lines)
      list(GET _ver_lines 0 _ver_line)
      if(_ver_line MATCHES "\"([0-9]+\\.[0-9]+\\.[0-9]+[^\"]*)\"")
        set(ECHO_VERSION "${CMAKE_MATCH_1}")
      endif()
    endif()
  endif()
endif()
if(NOT ECHO_VERSION)
  set(ECHO_VERSION "0.22.0")
endif()

set(ECHO_VER_MAJOR 0)
set(ECHO_VER_MINOR 22)
set(ECHO_VER_PATCH 0)
if(ECHO_VERSION MATCHES "^([0-9]+)\\.([0-9]+)\\.([0-9]+)")
  set(ECHO_VER_MAJOR "${CMAKE_MATCH_1}")
  set(ECHO_VER_MINOR "${CMAKE_MATCH_2}")
  set(ECHO_VER_PATCH "${CMAKE_MATCH_3}")
endif()
message(STATUS "Echo Desktop version: ${ECHO_VERSION} (${ECHO_VER_MAJOR}.${ECHO_VER_MINOR}.${ECHO_VER_PATCH})")

# ---------- 获取官方 Microsoft.Web.WebView2 与 WIL NuGet 包 ----------
set(WEBVIEW2_VERSION "1.0.2903.40" CACHE STRING "Microsoft.Web.WebView2 NuGet version")
set(WIL_VERSION "1.0.240803.1" CACHE STRING "Microsoft.Windows.ImplementationLibrary NuGet version")

set(ECHO_PACKAGES_DIR "${CMAKE_CURRENT_BINARY_DIR}/packages" CACHE PATH "NuGet packages cache directory")
if(DEFINED ENV{ECHO_WIN_PACKAGES_DIR} AND NOT "$ENV{ECHO_WIN_PACKAGES_DIR}" STREQUAL "")
  set(ECHO_PACKAGES_DIR "$ENV{ECHO_WIN_PACKAGES_DIR}")
endif()

function(echo_fetch_nuget pkg_id pkg_ver out_dir_var)
  string(TOLOWER "${pkg_id}" _id_lower)
  set(_dest "${ECHO_PACKAGES_DIR}/${pkg_id}.${pkg_ver}")
  set(_marker "${_dest}/.extracted")
  if(NOT EXISTS "${_marker}")
    file(MAKE_DIRECTORY "${ECHO_PACKAGES_DIR}")
    set(_nupkg "${ECHO_PACKAGES_DIR}/${_id_lower}.${pkg_ver}.nupkg")
    set(_url "https://api.nuget.org/v3-flatcontainer/${_id_lower}/${pkg_ver}/${_id_lower}.${pkg_ver}.nupkg")
    if(NOT EXISTS "${_nupkg}")
      find_program(_nuget_exe nuget)
      if(_nuget_exe)
        message(STATUS "使用 nuget.exe 获取 ${pkg_id} ${pkg_ver}...")
        execute_process(
          COMMAND "${_nuget_exe}" install "${pkg_id}" -Version "${pkg_ver}" -OutputDirectory "${ECHO_PACKAGES_DIR}" -NonInteractive -NoHttpCache
          RESULT_VARIABLE _nuget_rc
        )
        if(_nuget_rc EQUAL 0 AND EXISTS "${_dest}")
          file(WRITE "${_marker}" "ok")
        endif()
      endif()
    endif()
    if(NOT EXISTS "${_marker}")
      if(NOT EXISTS "${_nupkg}")
        message(STATUS "下载 NuGet 包 ${_url} ...")
        file(DOWNLOAD "${_url}" "${_nupkg}"
          SHOW_PROGRESS
          TLS_VERIFY ON
          STATUS _dl_status
        )
        list(GET _dl_status 0 _dl_code)
        list(GET _dl_status 1 _dl_msg)
        if(NOT _dl_code EQUAL 0)
          file(REMOVE "${_nupkg}")
          message(FATAL_ERROR "下载 ${pkg_id} ${pkg_ver} 失败 (${_dl_code}): ${_dl_msg}")
        endif()
      endif()
      file(MAKE_DIRECTORY "${_dest}")
      file(ARCHIVE_EXTRACT INPUT "${_nupkg}" DESTINATION "${_dest}")
      file(WRITE "${_marker}" "ok")
    endif()
  endif()
  set(${out_dir_var} "${_dest}" PARENT_SCOPE)
endfunction()

echo_fetch_nuget("Microsoft.Web.WebView2" "${WEBVIEW2_VERSION}" WEBVIEW2_PKG_DIR)
echo_fetch_nuget("Microsoft.Windows.ImplementationLibrary" "${WIL_VERSION}" WIL_PKG_DIR)

# 按目标架构选择静态 WebView2LoaderStatic.lib
if(CMAKE_GENERATOR_PLATFORM MATCHES "^[Aa][Rr][Mm]64$" OR CMAKE_SYSTEM_PROCESSOR MATCHES "^(ARM64|arm64|aarch64)$")
  set(WEBVIEW2_ARCH "arm64")
elseif(CMAKE_SIZEOF_VOID_P EQUAL 8)
  set(WEBVIEW2_ARCH "x64")
else()
  set(WEBVIEW2_ARCH "x86")
endif()

set(WEBVIEW2_INCLUDE_DIR "${WEBVIEW2_PKG_DIR}/build/native/include")
set(WEBVIEW2_STATIC_LIB "${WEBVIEW2_PKG_DIR}/build/native/${WEBVIEW2_ARCH}/WebView2LoaderStatic.lib")
set(WIL_INCLUDE_DIR "${WIL_PKG_DIR}/include")

if(NOT EXISTS "${WEBVIEW2_INCLUDE_DIR}/WebView2.h")
  message(FATAL_ERROR "未找到 WebView2.h: ${WEBVIEW2_INCLUDE_DIR}")
endif()
if(NOT EXISTS "${WEBVIEW2_STATIC_LIB}")
  message(FATAL_ERROR "未找到 WebView2LoaderStatic.lib: ${WEBVIEW2_STATIC_LIB}")
endif()
if(NOT EXISTS "${WIL_INCLUDE_DIR}/wil/com.h")
  message(FATAL_ERROR "未找到 WIL 头文件: ${WIL_INCLUDE_DIR}")
endif()

add_executable(Echo WIN32
  src/main.cpp
  src/util.cpp
  src/theme.cpp
  src/server_proc.cpp
  src/tray.cpp
  src/webview.cpp
  src/window.cpp
  app.rc
)

target_include_directories(Echo PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/src"
  "${WEBVIEW2_INCLUDE_DIR}"
  "${WIL_INCLUDE_DIR}"
)

target_compile_definitions(Echo PRIVATE
  UNICODE
  _UNICODE
  WIN32_LEAN_AND_MEAN
  NOMINMAX
  _WIN32_WINNT=0x0A00
  WINVER=0x0A00
  ECHO_VER_MAJOR=${ECHO_VER_MAJOR}
  ECHO_VER_MINOR=${ECHO_VER_MINOR}
  ECHO_VER_PATCH=${ECHO_VER_PATCH}
  ECHO_VER_STR="${ECHO_VERSION}"
)

if(MSVC)
  target_compile_options(Echo PRIVATE
    /utf-8
    /W4
    /permissive-
    /Zc:__cplusplus
    /EHsc
    /wd4100 # 允许未使用的 Win32 回调形参
  )
  # 嵌入自定义 Per-Monitor V2 DPI 清单（关闭 VS 自动注入以免 mt.exe 报 dpiAware 冲突）
  target_sources(Echo PRIVATE app.manifest)
  set_property(TARGET Echo PROPERTY VS_DPI_AWARE "OFF")
endif()

target_link_libraries(Echo PRIVATE
  "${WEBVIEW2_STATIC_LIB}"
  dwmapi.lib
  ole32.lib
  oleaut32.lib
  uuid.lib
  shell32.lib
  shlwapi.lib
  user32.lib
  gdi32.lib
  advapi32.lib
  version.lib
  comctl32.lib
  winhttp.lib
)
