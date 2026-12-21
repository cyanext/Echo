#!/bin/zsh
# 编译新版「回响.app」（Go 零 CGO 核心 + 内嵌全端网页 + 极薄 Swift 外壳，macOS 14+ arm64）
# 用法：zsh mac/build.sh [install|release]
set -e
D="${0:A:h}"; ROOT="${D:h}"
VERSION="${ECHO_VERSION:-0.22.0}"
BUILD="${ECHO_BUILD:-60}"
SIGN_REQ='identifier "com.cyanext.echo" and certificate leaf = H"b9501208416657f30b619c3b9376be6abd910576"'
SIGN_KC="$HOME/Library/Keychains/echo-sign.keychain-db"
if [[ "$1" == release ]] && ! { [[ -f "$SIGN_KC" ]] && security find-generic-password -s echo-sign-keychain >/dev/null 2>&1; }; then
  echo "发版必须使用固定证书「Echo Local Signing」签名" >&2; exit 1
fi

T=$(mktemp -d); APP="$T/回响.app"
trap 'rm -rf "$T"' EXIT
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/skills"

# 1. 并行编译纯 Go 零 CGO 核心（Contents/Helpers/echo）与极薄 Swift 外壳（Contents/MacOS/Echo）
(
  cd "$ROOT"
  export CGO_ENABLED=0 GOOS=darwin GOARCH=arm64
  go build -trimpath -ldflags="-s -w -X main.Version=${VERSION}" -o "$APP/Contents/Helpers/echo" ./cmd/echo
) & GO_PID=$!

swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
  -module-cache-path "$T/mcache" \
  "$D"/App/*.swift -o "$APP/Contents/MacOS/Echo" & SWIFT_PID=$!

wait $GO_PID
wait $SWIFT_PID

# 2. 图标与 ech skill（完全解耦旧 Swift 目录，单一来源）
iconutil -c icns "$D/icon/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Resources/skills/ech"
cp "$ROOT/skill/ech/SKILL.md" "$APP/Contents/Resources/skills/ech/SKILL.md"
sed -i '' "s/{{VERSION}}/$VERSION/" "$APP/Contents/Resources/skills/ech/SKILL.md"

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
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>NSDesktopFolderUsageDescription</key><string>把会话备份到桌面上的回响文件夹</string>
  <key>NSDocumentsFolderUsageDescription</key><string>把会话备份到文稿里的文件夹</string>
</dict></plist>
P
plutil -lint -s "$APP/Contents/Info.plist"

SIGN=(-s -)
LOCAL_SIGNED=0
if [[ -f "$SIGN_KC" ]] && KPW=$(security find-generic-password -s echo-sign-keychain -w 2>/dev/null); then
  security unlock-keychain -p "$KPW" "$SIGN_KC"; unset KPW
  SIGN=(-s "Echo Local Signing" --keychain "$SIGN_KC")
  LOCAL_SIGNED=1
fi
codesign --force "${SIGN[@]}" -i com.cyanext.echo.cli "$APP/Contents/Helpers/echo"
codesign --force "${SIGN[@]}" "$APP"
if [[ "$LOCAL_SIGNED" == "1" ]]; then
  codesign --verify --deep --strict -R="$SIGN_REQ" "$APP"
else
  codesign --verify --deep --strict "$APP"
fi

rm -rf "$D/dist"; mkdir -p "$D/dist"
ditto "$APP" "$D/dist/回响.app"
echo "已生成 $D/dist/回响.app（$VERSION，build $BUILD）"

if [[ "$1" == release ]]; then
  [[ "$LOCAL_SIGNED" == "1" ]] || { echo "发版包必须通过固定证书签名校验" >&2; exit 1; }
  ditto -c -k --keepParent "$D/dist/回响.app" "$D/dist/Echo-$VERSION.zip"
  echo "已打包 $D/dist/Echo-$VERSION.zip"
  DMG="$T/dmg"; mkdir -p "$DMG"; ditto "$D/dist/回响.app" "$DMG/回响.app"; ln -s /Applications "$DMG/应用程序"
  hdiutil create -quiet -volname "回响" -srcfolder "$DMG" -format UDZO -ov "$D/dist/Echo-$VERSION.dmg"
  codesign -f "${SIGN[@]}" "$D/dist/Echo-$VERSION.dmg"
  echo "已打包 $D/dist/Echo-$VERSION.dmg"
fi

if [[ "$1" == install ]]; then
  osascript -e 'quit app id "com.cyanext.echo"' 2>/dev/null || true
  for i in {1..40}; do pgrep -f "/Applications/回响.app/Contents/MacOS/Echo" >/dev/null || break; sleep 0.25; done
  ditto "$D/dist/回响.app" /Applications/.回响.app.new && rm -rf /Applications/回响.app && mv /Applications/.回响.app.new /Applications/回响.app
  env -u TZ open /Applications/回响.app
  echo "已安装并打开 /Applications/回响.app"
fi
