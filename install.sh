#!/bin/zsh
# 安装回响：下载 GitHub 上最新的发版，装到「应用程序」（/Applications）并打开。
# macOS 27 的菜单栏整理工具只认装在 /Applications 里的应用，装在别处时菜单栏图标可能被一直藏住；
# 没有权限写 /Applications 时退回 ~/Applications。
# 用法：curl -fsSL https://raw.githubusercontent.com/cyanext/Echo/main/install.sh | zsh
# 用 curl 下载的安装包不带隔离标记，自签名的应用打开时不会被 macOS 拦下。
set -e
REPO=cyanext/Echo
[[ "$(uname -m)" == arm64 ]] || { echo "回响只支持 Apple 芯片的 Mac" >&2; exit 1; }
[[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ]] || { echo "回响需要 macOS 14 或更新的版本" >&2; exit 1; }
url=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" | grep -o '"browser_download_url": *"[^"]*\.zip"' | grep -vi 'win' | head -1 | sed -E 's/.*"(https[^"]+)"/\1/')
[[ -n "$url" ]] || { echo "没找到安装包，请到 https://github.com/$REPO/releases 下载" >&2; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
echo "下载 ${url##*/}"
curl -fL --progress-bar "$url" -o "$tmp/Echo.zip"
ditto -x -k "$tmp/Echo.zip" "$tmp/app"
[[ -d "$tmp/app/回响.app" ]] || { echo "安装包里没有回响.app" >&2; exit 1; }
# 核对签名：必须是回响的固定证书签的（和应用里自动更新核对的是同一个要求），对不上不装
codesign --verify --strict -R='identifier "com.cyanext.echo" and certificate leaf = H"b9501208416657f30b619c3b9376be6abd910576"' "$tmp/app/回响.app" \
  || { echo "安装包的签名不是回响的，没有安装" >&2; exit 1; }
osascript -e 'quit app id "com.cyanext.echo"' >/dev/null 2>&1 || true
for i in {1..60}; do pgrep -f "/回响.app/Contents/MacOS/Echo" >/dev/null || break; sleep 0.5; done
dir=/Applications
[[ -w $dir ]] || { dir=~/Applications; mkdir -p $dir; }
# 先拷到旁边再换：拷到一半失败（磁盘满）旧版还在
ditto "$tmp/app/回响.app" "$dir/.回响.app.new"
xattr -cr "$dir/.回响.app.new"
rm -rf "$dir/回响.app"
mv "$dir/.回响.app.new" "$dir/回响.app"
open "$dir/回响.app"
echo "已安装到 $dir/回响.app 并打开"
