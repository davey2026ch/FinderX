#!/bin/bash
# 运行 FinderX 自检（50 项）。用 script 包装是为了在无终端环境下也能拿到 stdout。
set -uo pipefail
cd "$(dirname "$0")/.."
APP="build/FinderX.app/Contents/MacOS/FinderX"
[ -x "$APP" ] || { echo "请先运行 ./scripts/build.sh"; exit 1; }
OUT=$(mktemp)
# 用隔离的数据目录跑自检：绝不碰用户真实的收藏夹与配置（曾经误删过一次）
TESTSUPPORT=$(mktemp -d)/support
mkdir -p "$TESTSUPPORT"
FX_SUPPORT_DIR="$TESTSUPPORT" /usr/bin/script -q "$OUT" "$APP" --ui-tests >/dev/null 2>&1
rm -rf "$TESTSUPPORT"
RESULT=$(grep -E "通过 [0-9]+ 项" "$OUT" | tail -1)
grep -E "✅|❌" "$OUT" | sed 's/\r//'
echo "----------------------------------------"
echo "${RESULT:-未能获取结果}"
grep -q "失败 0 项" "$OUT"
