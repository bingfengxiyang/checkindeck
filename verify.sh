#!/usr/bin/env bash
# CheckinDeck 自托管面板 —— 部署后冒烟验证脚本
# 用法: ./verify.sh [BASE_URL] [PANEL_PASSWORD]
# 例:   ./verify.sh http://127.0.0.1:8787 你的面板密码
set -euo pipefail

BASE="${1:-http://127.0.0.1:8787}"
if [ -z "${2:-}" ]; then
  if [ -f .env ]; then
    PANEL_PASSWORD="$(grep -E '^PANEL_PASSWORD=' .env | head -1 | cut -d= -f2- | tr -d '\r')"
  fi
fi
PASS="${2:-${PANEL_PASSWORD:-}}"
[ -n "$PASS" ] || { echo "缺少面板密码：请传入第二个参数或在当前目录准备 .env"; exit 1; }

COOKIE="$(mktemp "${TMPDIR:-/tmp}/checkindeck-cookie.XXXXXX")"
trap 'rm -f "$COOKIE" 2>/dev/null || true' EXIT
ok=0; fail=0
check() { if [ "$1" = "0" ]; then echo "  [PASS] $2"; ok=$((ok+1)); else echo "  [FAIL] $2"; fail=$((fail+1)); fi; }

echo "1) 健康检查 $BASE/api/health"
curl -fsS --max-time 5 "$BASE/api/health" | grep -q '"ok":true' ; check $? "health 返回 ok"

echo "2) 未登录访问受保护接口应返回 401"
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BASE/api/config")"
[ "$code" = "401" ]; check $? "未登录 /api/config -> $code"

echo "3) 面板登录"
curl -fsS --max-time 8 -c "$COOKIE" -H 'Content-Type: application/json' \
  -d "{\"password\":\"$PASS\"}" "$BASE/api/login" | grep -q '"ok":true' ; check $? "密码登录成功"

echo "4) 读取配置与调度概览"
CFG="$(curl -fsS --max-time 8 -b "$COOKIE" "$BASE/api/config")"
OV="$(curl -fsS --max-time 8 -b "$COOKIE" "$BASE/api/overview")"
echo "$CFG" | grep -q '"codearts"' ; check $? "/api/config 返回 4 个平台配置"
echo "$OV" | grep -q '"scheduler_running":true' ; check $? "调度器正在运行"
echo "$OV" | grep -q '"next_run"' ; check $? "已生成定时任务 next_run"

echo "5) 首页静态页可访问"
curl -fsS --max-time 5 "$BASE/" | grep -q 'CheckinDeck' ; check $? "首页 HTML 正常"

echo
echo "结果: PASS=$ok FAIL=$fail"
[ "$fail" = "0" ]
