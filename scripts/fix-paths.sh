#!/usr/bin/env bash
# 把配置里残留的 Windows 绝对路径改成当前 Linux 的 DSH_HOME
set -euo pipefail

HOME_DIR="${1:-${DSH_HOME:-$HOME/dsh-home}}"
[ -d "$HOME_DIR" ] || { echo "目录不存在：$HOME_DIR" >&2; exit 1; }

export HOME_DIR
python3 - "$HOME_DIR" <<'PY'
import os, pathlib, sys

home = sys.argv[1].rstrip('/')
old_plain = r'C:\Users\RyeWh\.dsh'
old_json  = r'C:\\Users\\RyeWh\\.dsh'
old_fwd   = 'C:/Users/RyeWh/.dsh'

subs = [
    (old_json, home.replace('\\', '\\\\')),
    (old_plain, home),
    (old_fwd, home),
]

skip_parts = ('node_modules', 'dsh-runtimes', 'backups', '.pnpm', 'sessions', 'storages')
touched = []

for p in pathlib.Path(home).rglob('*'):
    if not p.is_file():
        continue
    if any(part in p.parts for part in skip_parts):
        continue
    if p.suffix.lower() not in ('.json', '.jsonl', '.yml', '.yaml', '.md', '.sh'):
        continue
    try:
        text = p.read_text(encoding='utf-8')
    except Exception:
        continue
    new = text
    for a, b in subs:
        new = new.replace(a, b)
    if new != text:
        p.write_text(new, encoding='utf-8')
        touched.append(str(p.relative_to(home)))

print(f'已修正 {len(touched)} 个文件')
for t in touched:
    print('  -', t)
PY