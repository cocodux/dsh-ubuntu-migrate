#!/usr/bin/env bash
# 把配置里残留的 Windows 绝对路径（C:\Users\<任意用户>\.dsh）改成当前 Linux 的 DSH_HOME
#
#   bash scripts/fix-paths.sh [DSH_HOME]
#   DSH_OLD_HOME='C:\Users\<用户名>\.dsh' bash scripts/fix-paths.sh   # 手工指定旧前缀
#
# 用户名不写死：按 C:\Users\<name>\.dsh / C:/Users/<name>/.dsh 模式自动识别，
# 反斜杠转义形式（JSON 里的 \\）也一起处理。
set -euo pipefail

HOME_DIR="${1:-${DSH_HOME:-$HOME/dsh-home}}"
[ -d "$HOME_DIR" ] || { echo "目录不存在：$HOME_DIR" >&2; exit 1; }

export HOME_DIR
python3 - "$HOME_DIR" <<'PY'
import os
import pathlib
import re
import sys

home = sys.argv[1].rstrip('/')
explicit = os.environ.get('DSH_OLD_HOME', '').strip()

# 三类写法：JSON 转义（\\）、普通反斜杠、正斜杠
patterns = [
    re.compile(r'C:\\\\Users\\\\[^"\\\s]+\\\\\.dsh'),
    re.compile(r'C:\\Users\\[^"\\\s]+\\\.dsh'),
    re.compile(r'C:/Users/[^/\s"]+/\.dsh'),
]

skip_parts = ('node_modules', 'dsh-runtimes', 'backups', '.pnpm', 'sessions', 'storages')
touched = []
seen_prefixes = set()


def convert(text: str) -> tuple[str, set[str]]:
    found: set[str] = set()

    def replace(match: re.Match[str]) -> str:
        raw = match.group(0)
        found.add(raw)
        if raw.startswith('C:\\\\'):
            return home.replace('\\', '\\\\')
        return home

    if explicit:
        old_json = explicit.replace('\\', '\\\\')
        for a, b in ((old_json, home.replace('\\', '\\\\')), (explicit, home)):
            if a in text:
                text = text.replace(a, b)
                found.add(a)
    for pat in patterns:
        text = pat.sub(replace, text)
    return text, found


for p in pathlib.Path(home).rglob('*'):
    if not p.is_file():
        continue
    if any(part in p.parts for part in skip_parts):
        continue
    if p.suffix.lower() not in ('.json', '.jsonl', '.yml', '.yaml', '.md', '.sh', '.toml', '.txt'):
        continue
    try:
        text = p.read_text(encoding='utf-8')
    except Exception:
        continue
    new, found = convert(text)
    seen_prefixes |= found
    if new != text:
        p.write_text(new, encoding='utf-8')
        touched.append(str(p.relative_to(home)))

print(f'已修正 {len(touched)} 个文件')
for t in touched:
    print('  -', t)
if seen_prefixes:
    print('识别到的旧路径前缀：')
    for prefix in sorted(seen_prefixes):
        print('  ·', prefix)
else:
    print('没有发现 Windows 残留路径')
PY
