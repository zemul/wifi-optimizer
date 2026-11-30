#!/usr/bin/env bash
# package_workbuddy.sh - 把 wifi-optimizer/ 打包成 dist/wifi-optimizer.zip
# zip 解开后的根目录就是 wifi-optimizer/（WorkBuddy 等平台导入 Skill 时需要这个结构）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SKILL_DIR="wifi-optimizer"
OUT_DIR="$ROOT/dist"
ZIP="$OUT_DIR/wifi-optimizer.zip"

command -v zip >/dev/null 2>&1 || { echo "需要 zip 命令" >&2; exit 1; }
[ -f "$ROOT/$SKILL_DIR/SKILL.md" ] || { echo "找不到 $SKILL_DIR/SKILL.md" >&2; exit 1; }

mkdir -p "$OUT_DIR"
rm -f "$ZIP"
cd "$ROOT"
zip -r -X -q "$ZIP" "$SKILL_DIR" -x '*.DS_Store' -x '*/__MACOSX/*' -x '*.swp'

echo "已生成: dist/wifi-optimizer.zip"
unzip -l "$ZIP"

# 结构检查：所有条目都必须在 wifi-optimizer/ 之下，且包含 SKILL.md
if unzip -Z1 "$ZIP" | grep -v "^$SKILL_DIR/" | grep -q .; then
  echo "错误: zip 中存在不在 $SKILL_DIR/ 下的条目" >&2; exit 1
fi
unzip -Z1 "$ZIP" | grep -qx "$SKILL_DIR/SKILL.md" || { echo "错误: zip 缺少 $SKILL_DIR/SKILL.md" >&2; exit 1; }
echo "结构检查通过：根目录为 $SKILL_DIR/"
