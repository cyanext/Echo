# Windows 编译脚本：产出纯 Go 零 CGO echo.exe、Win32 + WebView2 无边框桌面壳 Echo.exe 与可选 Inno Setup 安装包
param(
    [ValidateSet("amd64", "arm64")]
    [string]$Arch = "amd64",
    [string]$Version = "",
    [switch]$Installer
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Dist = Join-Path $PSScriptRoot "dist"
$BinDir = Join-Path $Dist "bin"
New-Item -ItemType Directory -Force -Path $BinDir | Out-Null

if (-not $Version) {
    $Version = if ($env:ECHO_VERSION) { $env:ECHO_VERSION } else { "0.22.1" }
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

# 生成 ech 命令行包装脚本（cmd/PowerShell 用 ech.cmd，Git Bash 用无后缀 ech）
[System.IO.File]::WriteAllText(
    (Join-Path $BinDir "ech.cmd"),
    "@echo off`r`n`"%~dp0echo.exe`" %*`r`n",
    [System.Text.UTF8Encoding]::new($false)
)
[System.IO.File]::WriteAllText(
    (Join-Path $BinDir "ech"),
    "#!/bin/sh`nexec `"`$(dirname `"`$0`")/echo.exe`" `"`$@`"`n",
    [System.Text.UTF8Encoding]::new($false)
)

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

if ($Installer) {
    $Iscc = Get-Command iscc -ErrorAction SilentlyContinue
    $IsccPath = if ($Iscc) { $Iscc.Source } else {
        @("C:\Program Files (x86)\Inno Setup 6\ISCC.exe", "C:\Program Files\Inno Setup 6\ISCC.exe") |
            Where-Object { Test-Path $_ } | Select-Object -First 1
    }
    if (-not $IsccPath) { throw "未找到 Inno Setup 6（ISCC.exe），无法生成安装包" }
    $IssFile = Join-Path $PSScriptRoot "installer\Echo.iss"
    & $IsccPath "/DAppVersion=$Version" "/DArchTag=$Arch" "/DSourceDir=$Dist" "/DOutputDir=$Dist" $IssFile
    if ($LASTEXITCODE -ne 0) { throw "ISCC 打包失败 ($LASTEXITCODE)" }
    Write-Host "已生成安装包 $Dist\Echo-$Version-win-$Arch-setup.exe"
}
