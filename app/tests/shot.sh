#!/bin/zsh
# 离屏截界面：和带界面的文件一起编测试程序（-D SHOT），再跑 test --shot。
# 用法：zsh app/tests/shot.sh <settings-general|settings-storage|onboarding-0…3|browser|menubar|tip> <输出.png> [dark] [等几秒]
# 环境变量见 CONTRIBUTING.md「测试程序的其他手动用法」（ECHO_WEB、ECHO_SHOT_ROOT、ECHO_SHOT_MENU……）
D="${0:A:h:h}"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export ECHO_TEST_DIR="${ECHO_TEST_DIR:-$T/support}"
source "$D/tools/swift-env.sh" "$T" || exit 1
swiftc "${SWIFT_FLAGS[@]}" -D TEST -D SHOT -parse-as-library -target arm64-apple-macos14.0 "$D"/App/*.swift "$D/tests/test.swift" "$D/tests/shot.swift" -o "$T/test" || { echo "编译失败"; exit 1; }
"$T/test" --shot "$@"
