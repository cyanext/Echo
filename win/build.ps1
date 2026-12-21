# Windows 编译脚本：产出纯 Go 零 CGO echo.exe 与 Win32 + WebView2 无边框桌面壳 Echo.exe
param(
    [ValidateSet("amd64", "arm64")]
    [string]$Arch = "amd64",
    [string]$Version = ""
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Dist = Join-Path $PSScriptRoot "dist"
$BinDir = Join-Path $Dist "bin"
New-Item -ItemType Directory -Force -Path $BinDir | Out-Null

if (-not $Version) {
    $Version = if ($env:ECHO_VERSION) { $env:ECHO_VERSION } else { "0.22.0" }
}

Push-Location $Root
try {
    $env:CGO_ENABLED = "0"
    $env:GOOS = "windows"
    $env:GOARCH = $Arch
    go build -trimpath -ldflags="-s -w -X main.Version=$Version" -o (Join-Path $BinDir "echo.exe") ./cmd/echo
    if ($LASTEXITCODE -ne 0) { throw "go build failed ($LASTEXITCODE)" }
    Write-Host "已生成 $BinDir\echo.exe ($Version, $Arch)"
} finally {
    Pop-Location
}

if (Get-Command cmake -ErrorAction SilentlyContinue) {
    $BuildDir = Join-Path $PSScriptRoot "build"
    $CmakeArch = if ($Arch -eq "arm64") { "ARM64" } else { "x64" }
    cmake -S $PSScriptRoot -B $BuildDir -A $CmakeArch "-DECHO_VERSION=$Version"
    if ($LASTEXITCODE -ne 0) { throw "cmake configure failed ($LASTEXITCODE)" }
    cmake --build $BuildDir --config Release
    if ($LASTEXITCODE -ne 0) { throw "cmake build failed ($LASTEXITCODE)" }
    Copy-Item (Join-Path $BuildDir "Release\Echo.exe") (Join-Path $Dist "Echo.exe") -Force
    Write-Host "已生成 $Dist\Echo.exe ($Version, $CmakeArch)"
} else {
    Write-Host "未检测到 cmake，已仅产出 bin\echo.exe（可直接运行 bin\echo.exe serve 在浏览器打开）"
}
