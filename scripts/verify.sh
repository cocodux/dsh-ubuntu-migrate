#!/usr/bin/env bash
# 验收清单：版本、profile、插件、purge 补丁状态、注入、端口
set -uo pipefail

DSH_HOME="${DSH_HOME:-$HOME/dsh-home}"
DSH_PREFIX="${DSH_PREFIX:-$HOME/.local}"
export PATH="$DSH_PREFIX/node/bin:$DSH_PREFIX/bin:$PATH"
DSH_PROFILE="${DSH_PROFILE:-web}"
DSH_BIN="$DSH_PREFIX/bin/dsh"
DSH_CLI="$DSH_PREFIX/lib/node_modules/@deepseek-ai/dsh/lib/bin.js"
PROFILE_DIR="$DSH_HOME/profiles/$DSH_PROFILE"
PURGE_DIR="$PROFILE_DIR/node_modules/dsh-purge-community"
ok=0; bad=0
pass() { printf '  [ok] %s\n' "$*"; ok=$((ok+1)); }
fail() { printf '  [!!] %s\n' "$*"; bad=$((bad+1)); }

echo "== 运行时 =="
node -v >/dev/null 2>&1 && pass "node $(node -v)" || fail "node 不可用"
pnpm -v >/dev/null 2>&1 && pass "pnpm $(pnpm -v)" || fail "pnpm 不可用（dsh plugin 需要）"
[ -x "$DSH_BIN" ] && pass "dsh $("$DSH_BIN" --version 2>/dev/null || echo '?')" || fail "dsh 未安装：$DSH_BIN"
[ -f "$DSH_CLI" ] && pass "CLI 入口存在：$DSH_CLI" || fail "CLI 入口缺失"

echo "== 配置 =="
[ -f "$DSH_HOME/prompt-inject.md" ] && pass "prompt-inject.md（$(wc -c <"$DSH_HOME/prompt-inject.md") 字节）" || fail "prompt-inject.md 缺失"
[ -f "$PROFILE_DIR/cordis.patch.yml" ] && pass "profile 补丁层存在" || fail "profile 补丁层缺失"
[ -d "$DSH_HOME/.agent-presets" ] && pass "助手预设：$(ls "$DSH_HOME/.agent-presets" | tr '\n' ' ')" || fail "助手预设缺失"
[ -d "$DSH_HOME/redteam/skills" ] && pass "红队技能 $(ls "$DSH_HOME/redteam/skills" | wc -l) 个" || fail "红队技能缺失"
[ -f "$DSH_HOME/.env" ] && pass ".env 存在（权限 $(stat -c %a "$DSH_HOME/.env")）" || fail ".env 缺失"
if grep -q '^DEEPKEY_API_KEY=.\+' "$DSH_HOME/.env" 2>/dev/null; then
  pass "DEEPKEY_API_KEY 已填"
else
  printf '  [--] DEEPKEY_API_KEY 还是空的（可在界面里填，不算故障）\n'
fi

echo "== 插件 =="
for p in dsh-purge-community dsh-qwen-studio yaml; do
  [ -d "$PROFILE_DIR/node_modules/$p" ] && pass "$p 已安装" || fail "$p 未安装"
done

echo "== purge 补丁 =="
if [ -f "$PURGE_DIR/bin/community.js" ]; then
  DSH_HOME="$DSH_HOME" DSH_PROFILE="$DSH_PROFILE" PURGE_DSH_CLI="$DSH_CLI" PURGE_PROFILE_DIR="$PROFILE_DIR" \
    node "$PURGE_DIR/bin/community.js" status 2>&1 | tail -n 25 | sed 's/^/  /'
else
  fail "purge CLI 缺失，无法查询补丁状态"
fi

echo "== 配置合成 =="
if "$DSH_BIN" --profile "$DSH_PROFILE" --dump-config >/tmp/dsh-verify-dump.txt 2>/tmp/dsh-verify-dump.err; then
  pass "dump-config 通过（$(wc -l </tmp/dsh-verify-dump.txt) 行）"
  grep -q 'dsh-purge\|dsh-purge-community' /tmp/dsh-verify-dump.txt && pass "purge 已在合成树内" || printf '  [--] 合成树里没看到 purge 条目（按 web bundle 组合确认）\n'
  grep -q 'dsh-qwen-studio' /tmp/dsh-verify-dump.txt && pass "qwen-studio 已在合成树内" || printf '  [--] 合成树里没看到 qwen-studio\n'
else
  fail "dump-config 失败，详情：/tmp/dsh-verify-dump.err"
  tail -n 15 /tmp/dsh-verify-dump.err | sed 's/^/      /'
fi

echo "== 端口 =="
if command -v ss >/dev/null 2>&1; then
  ss -ltnp 2>/dev/null | grep -E ':(3080|3099)\b' | sed 's/^/  /' || printf '  [--] 3080/3099 未监听（服务没起）\n'
fi

echo
echo "结果：$ok 通过，$bad 失败"
[ "$bad" -eq 0 ] || exit 1