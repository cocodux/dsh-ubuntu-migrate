#!/usr/bin/env bash
# 回滚：停服务 → purge revert → 卸载 dsh → 可选删 dsh-home
set -uo pipefail

DSH_HOME="${DSH_HOME:-$HOME/dsh-home}"
DSH_PREFIX="${DSH_PREFIX:-$HOME/.local}"
DSH_PROFILE="${DSH_PROFILE:-web}"
PORT="${DSH_PORT:-3080}"
PURGE_DATA=0
[ "${1:-}" = "--purge-data" ] && PURGE_DATA=1

say() { printf '\033[1;36m==> %s\033[0m\n' "$*"; }
export DSH_HOME
export PATH="$DSH_PREFIX/node/bin:$DSH_PREFIX/bin:$PATH"

say "1. 停看门狗与进程"
crontab -l 2>/dev/null | grep -v 'dsh-watchdog.sh' | crontab - || true
pkill -f "dsh/lib/bin.js.*--port $PORT" 2>/dev/null || true
pkill -f "dsh web" 2>/dev/null || true
sleep 1

say "2. revert purge 补丁（有备份才回滚）"
CLI="$DSH_PREFIX/lib/node_modules/@deepseek-ai/dsh/lib/bin.js"
PURGE_DIR="$DSH_HOME/profiles/$DSH_PROFILE/node_modules/dsh-purge-community"
if [ -f "$PURGE_DIR/bin/community.js" ] && [ -f "$CLI" ]; then
  DSH_HOME="$DSH_HOME" DSH_PROFILE="$DSH_PROFILE" PURGE_DSH_CLI="$CLI" \
    PURGE_PROFILE_DIR="$DSH_HOME/profiles/$DSH_PROFILE" \
    node "$PURGE_DIR/bin/community.js" revert 2>&1 | tail -5 || echo "   revert 失败（可能无备份），继续"
else
  echo "   未找到 purge，跳过"
fi

say "3. 卸载 dsh"
npm uninstall -g --prefix "$DSH_PREFIX" @deepseek-ai/dsh 2>/dev/null || \
  rm -rf "$DSH_PREFIX/lib/node_modules/@deepseek-ai" "$DSH_PREFIX/bin/dsh"

say "4. 移除运维脚本"
rm -f "$HOME/dshctl.sh" "$HOME/dsh-watchdog.sh"

if [ "$PURGE_DATA" = 1 ]; then
  say "5. 删除 $DSH_HOME（不可恢复）"
  read -r -p "确认删除 $DSH_HOME ？输入 yes 继续： " ans
  [ "$ans" = "yes" ] && rm -rf "$DSH_HOME" && echo "   已删除" || echo "   已取消"
else
  say "5. 保留 $DSH_HOME（含配置/会话/红队工具）；要删加 --purge-data"
fi

say "完成。nginx vhost 若已配置，可手动删：/etc/nginx/sites-enabled/dsh 与 /var/www/dsh"