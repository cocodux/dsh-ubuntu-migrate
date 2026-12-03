#!/usr/bin/env bash
# 等价于 Windows 的「启动 DSH.bat」：设好 DSH_HOME、加载 .env，再起 web UI
set -euo pipefail

DSH_HOME="${DSH_HOME:-$HOME/dsh-home}"
DSH_PREFIX="${DSH_PREFIX:-$HOME/.local}"
export DSH_HOME
export PATH="$DSH_PREFIX/node/bin:$DSH_PREFIX/bin:$PATH"

if [ -f "$DSH_HOME/.env" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$DSH_HOME/.env"
  set +a
fi

DSH_BIN="$DSH_PREFIX/bin/dsh"
[ -x "$DSH_BIN" ] || { echo "找不到 $DSH_BIN，先跑 install.sh" >&2; exit 1; }

# 默认 3080；要改端口/不自动开浏览器，直接把参数透传进来，例如：--port 3099 --no-open
exec "$DSH_BIN" web "$@"