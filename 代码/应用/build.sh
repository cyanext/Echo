#!/bin/zsh
# 编译 回响.app（Apple 芯片，macOS 14+），输出 dist/回响.app。
# 用法：zsh 代码/应用/build.sh；装到 /Applications 并重新打开：zsh 代码/应用/build.sh install；
# 打发版用的安装包 dist/Echo-<版本>.zip（自动更新和 install.sh 下载它）、dist/Echo-<版本>.dmg（给浏览器下载的人拖进应用程序）：zsh 代码/应用/build.sh release
set -e
VERSION=0.21.0; BUILD=54                           # 版本号只改这里
[[ -n "$ECHO_TEST_VERSION" ]] && VERSION=$ECHO_TEST_VERSION   # 测试自动更新时临时打一个别的版本号
D="${0:A:h}"; T=$(mktemp -d); APP="$T/回响.app"
trap 'rm -rf "$T"' EXIT
# 固定证书的指纹：签完按「标识符 + 这张证书」核对。别的电脑上重建一张同名证书，名字对得上、指纹对不上，装了旧版的电脑会拒绝更新
SIGN_REQ='identifier "com.cyanext.echo" and certificate leaf = H"b9501208416657f30b619c3b9376be6abd910576"'
SIGN_KC="$HOME/Library/Keychains/echo-sign.keychain-db"
# 发版、安装必须用固定证书签：没有证书时编译之前就停下（只编译看看能不能跑的，不装、不发，可以临时签名）。
# 安装临时签名的版本要显式给 ECHO_ADHOC=1：装上后系统授权要重新给，之后的更新也不核对签名
if [[ "$1" == (release|install) && -z "$ECHO_ADHOC" ]] && ! { [[ -f "$SIGN_KC" ]] && security find-generic-password -s echo-sign-keychain >/dev/null 2>&1; }; then
  echo "没有「Echo Local Signing」证书（恢复见密码管理器）；只想临时签名装到本机试试时加 ECHO_ADHOC=1（发版不行）" >&2; exit 1
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Web"
source "$D/tools/swift-env.sh" "$T"
swiftc -O "${SWIFT_FLAGS[@]}" -parse-as-library -target arm64-apple-macos14.0 "$D"/App/*.swift -o "$APP/Contents/MacOS/Echo"
cp "$D"/Web/*.(html|css|js|json|svg) "$APP/Contents/Resources/Web/"
if [[ -d "$D/Web/vendor" ]]; then
  cp -R "$D/Web/vendor" "$APP/Contents/Resources/Web/"
  # EchoScheme 当前按 URL 末段文件名从 Resources/Web/ 取文件，同步复制 vendor 脚本到根目录以兼容 echo://app/vendor/*.js
  cp "$D"/Web/vendor/*.js "$APP/Contents/Resources/Web/"
fi
# ech 的 skill 跟着应用发，版本号和应用一致（ech install-skill 装到 ~/.claude/skills/ech）
mkdir -p "$APP/Contents/Resources/skills"
cp -R "$D/skill/ech" "$APP/Contents/Resources/skills/"
sed -i '' "s/{{VERSION}}/$VERSION/" "$APP/Contents/Resources/skills/ech/SKILL.md"
# 图标：AppIcon.iconset 由 icon/make_icon.py 生成并提交，改图标时跑它
iconutil -c icns "$D/icon/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.cyanext.echo</string>
  <key>CFBundleName</key><string>回响</string>
  <key>CFBundleDisplayName</key><string>回响</string>
  <key>CFBundleExecutable</key><string>Echo</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSDesktopFolderUsageDescription</key><string>把会话备份到桌面上的回响文件夹</string>
  <key>NSDocumentsFolderUsageDescription</key><string>把会话备份到文稿里的文件夹</string>
</dict></plist>
P
plutil -lint -s "$APP/Contents/Info.plist"
# 签名：固定自签名证书「Echo Local Signing」，指定要求是「标识符 + 证书指纹」，每版不变，macOS 给的授权（访问桌面等）重装后还在。
# 证书在专用钥匙串，密码在登录钥匙串（服务 echo-sign-keychain）；没有证书时退回临时签名（每次重装都会重新问授权）。
# 证书备份在密码管理器，换电脑恢复的步骤写在那条的备注里
SIGN=(-s -)
if [[ -f "$SIGN_KC" ]] && KPW=$(security find-generic-password -s echo-sign-keychain -w 2>/dev/null); then
  security unlock-keychain -p "$KPW" "$SIGN_KC"; unset KPW
  SIGN=(-s "Echo Local Signing" --keychain "$SIGN_KC")
else
  echo "警告：没有签名证书，改用临时签名，每次重装都会重新问授权（恢复见密码管理器）" >&2
fi
codesign --force "${SIGN[@]}" "$APP"
codesign --verify --strict "$APP"
FIXED=""
codesign --verify --strict -R="$SIGN_REQ" "$APP" 2>/dev/null && FIXED=1
rm -rf "$D/dist"; mkdir -p "$D/dist"; ditto "$APP" "$D/dist/回响.app"
echo "已生成 $D/dist/回响.app（$VERSION，build $BUILD）"
if [[ "$1" == release ]]; then
  # 发版必须用固定证书签：自动更新只装签名要求和当前版本一致的包，换了签名，装了旧版的电脑就更新不了
  [[ -n "$FIXED" ]] || { echo "发版要用固定的「Echo Local Signing」证书签名，这次签出来的对不上（证书换过？）" >&2; exit 1; }
  # 发版说明：CHANGELOG 里这一版那一节，末尾带上这一版删掉了第几步以前的升级转换（自动更新按它找不能跳过的版本，见 EchoUpdate），gh release create 用它
  NOTES="$D/dist/Echo-$VERSION.md"
  awk -v h="## v$VERSION（" 'index($0, h) == 1 { on = 1; next } on && /^## / { exit } on' "$D/../../CHANGELOG.md" > "$NOTES" 2>/dev/null || true
  if [[ ! -s "$NOTES" ]]; then
    [[ -n "$ECHO_TEST_VERSION" ]] || { echo "CHANGELOG.md 里还没有「## v$VERSION（日期）」这一节，先写更新记录" >&2; exit 1; }
    echo "测试自动更新用的版本" > "$NOTES"
  fi
  FLOOR=$(sed -nE 's/.*static let removedUpTo = ([0-9]+).*/\1/p' "$D/App/EchoMigrate.swift")
  [[ -n "$FLOOR" ]] || { echo "EchoMigrate.swift 里找不到 removedUpTo" >&2; exit 1; }
  # 删过转换才写这一行（没写的当 0）：0.17.0 以前的版本更新时把发版说明原样显示，这一行会露在提示框里
  if (( FLOOR > 0 )); then printf '\n<!-- echo-migrate-floor: %s -->\n' "$FLOOR" >> "$NOTES"; fi
  echo "已写发版说明 $NOTES（删掉了第 $FLOOR 步以前的升级转换）"
  ditto -c -k --keepParent "$D/dist/回响.app" "$D/dist/Echo-$VERSION.zip"
  echo "已打包 $D/dist/Echo-$VERSION.zip"
  # DMG：打开后左边回响、右边「应用程序」的替身，拖过去就装好
  DMG="$T/dmg"; mkdir -p "$DMG"; ditto "$D/dist/回响.app" "$DMG/回响.app"; ln -s /Applications "$DMG/应用程序"
  hdiutil create -quiet -volname "回响" -srcfolder "$DMG" -format UDZO -ov "$D/dist/Echo-$VERSION.dmg"
  codesign -f "${SIGN[@]}" "$D/dist/Echo-$VERSION.dmg"
  echo "已打包 $D/dist/Echo-$VERSION.dmg"
fi
if [[ "$1" == install ]]; then
  [[ -n "$FIXED" || -n "$ECHO_ADHOC" ]] || { echo "这次签出来的不是固定证书，不装（临时签名的要加 ECHO_ADHOC=1）" >&2; exit 1; }
  osascript -e 'quit app id "com.cyanext.echo"' 2>/dev/null || true
  # 等它真的退出了再换（正在备份、挪会话时退出要几秒），最多等 30 秒
  for i in {1..60}; do pgrep -f "/Applications/回响.app/Contents/MacOS/Echo" >/dev/null || break; sleep 0.5; done
  if pgrep -f "/Applications/回响.app/Contents/MacOS/Echo" >/dev/null; then echo "回响没有退出，先手动退出再装" >&2; exit 1; fi
  # 装在 /Applications：macOS 27 的菜单栏整理工具只认这里的应用。先拷到旁边再换，拷到一半失败旧版还在
  ditto "$D/dist/回响.app" /Applications/.回响.app.new && rm -rf /Applications/回响.app && mv /Applications/.回响.app.new /Applications/回响.app
  env -u TZ open /Applications/回响.app   # 终端带美国时区，不去掉的话界面时间不对
  echo "已装到 /Applications/回响.app 并打开"
fi
