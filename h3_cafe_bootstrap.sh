#!/usr/bin/env bash
# 薄壳：只负责取回作业主体，再 exec 它。
# 2026-11-29 教训：曾经 commit 了 v5 但忘了 push，远端还是 v3，
# bootstrap 里 grep 失败却不致命 -> 白跑 2 小时。这里改成硬闸门。
set -euo pipefail

REPO=https://github.com/JOJO-5/pawlive-cafe-assets.git
BOOT=/work/boot

rm -rf "$BOOT"
git clone --depth 1 "$REPO" "$BOOT"
cd "$BOOT"
echo "[boot] commit=$(git rev-parse --short HEAD)"

# 闸门 1：v5 动作表必须在
test -f daxiong_h3_cafe_actions_v5.json || {
  echo "FATAL: daxiong_h3_cafe_actions_v5.json 不在仓库里 —— 说明远端还是旧提交，先 push";
  exit 31
}
# 闸门 2：必须带分辨率（v5 的标志）
grep -q '"width"[[:space:]]*:[[:space:]]*768' daxiong_h3_cafe_actions_v5.json || {
  echo "FATAL: v5 动作表里没有 width=768";
  exit 32
}
# 闸门 3：必须有 idle-v1（这次要重生成待机）
grep -q '"idle-v1"' daxiong_h3_cafe_actions_v5.json || {
  echo "FATAL: v5 动作表里没有 idle-v1";
  exit 33
}
echo "[boot] v5 gates passed: width=768 + idle-v1 present"

exec bash "$BOOT/h3_cafe_job.sh"
