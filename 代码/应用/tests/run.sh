#!/bin/zsh
# 回归测试：备份规则、改名、合集、删除、移动、写操作的保护、ech、总览统计（--rules），网页里的要点规则（node），
# 瘦身和消息显示对照预期文件（tests/expected/）。改了 App/、Web/app.js 必跑。
# 用法：zsh 代码/应用/tests/run.sh；改了瘦身或显示规则，ECHO_UPDATE=1 重新生成预期文件，提交前看一遍它们的改动
# 只跑几组规则：ECHO_ONLY="ech list 写操作的保护" zsh 代码/应用/tests/run.sh（组名见 test.swift 的 groups，跳过网页和预期文件）
# 每一段都跑完再汇总：前面有失败，后面照跑，最后列出哪几段没过
D="${0:A:h:h}"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export ECHO_TEST_DIR="$T/support"   # 测试程序的缓存目录（EchoLibrary.supportDir），跑完一起删
export ECHO_APP_VERSION=$(sed -nE 's/^VERSION=([0-9.]+).*/\1/p' "$D/build.sh")   # 升级转换的到期提醒按它算
export ECHO_NOW=2026-11-21T00:00:00Z   # 「现在」固定，按保留期限换占位的结果每次一样
source "$D/tools/swift-env.sh" "$T" || exit 1
typeset -F SECONDS
typeset -a bad notes
step() { printf "%s %.1f 秒\n" "$1" $(( SECONDS - $2 )); }
s=$SECONDS
# 只编不带界面的文件（不引入 SwiftUI、AppKit 的），比整个应用快一倍多；界面截图另用 tests/shot.sh
core=(${(f)"$(grep -L -E '^import (SwiftUI|AppKit|WebKit|Cocoa)' "$D"/App/*.swift)"})
swiftc "${SWIFT_FLAGS[@]}" -D TEST -parse-as-library -target arm64-apple-macos14.0 $core "$D/tests/test.swift" -o "$T/test" || { echo "编译失败"; exit 1; }
step "编译" $s
s=$SECONDS
"$T/test" --rules "$D/tests/fixtures/各类记录.jsonl" ${=ECHO_ONLY} || bad+=("规则")
step "规则" $s
if [[ -z $ECHO_ONLY ]]; then
  # 要点栏取点的规则在网页脚本里，用 node 跑；没有 node 时跳过，最后写明
  s=$SECONDS
  if command -v node >/dev/null; then node "$D/tests/timeline_test.js" "$D/Web/app.js" || bad+=("要点栏"); else notes+=("没有 node，跳过了要点栏的测试"); fi
  step "要点栏" $s
  s=$SECONDS
  "$T/test" --expect "$D/tests/fixtures" "$D/tests/expected" ${ECHO_UPDATE:+--update} || bad+=("预期文件")
  step "预期文件" $s
fi
for n in $notes; do echo "注意：$n"; done
if (( ${#bad} )); then echo "没通过：${(j:、:)bad}"; exit 1; fi
echo "全部通过"
