# 迁移过程中的坑与排障

按「症状 → 原因 → 处理」写，都是在真实 Ubuntu 22.04 + DSH 0.2.2-rc.3 + purge 1.7.26 上踩出来的。

## 1. 点 purge「应用」后 502 Bad Gateway

**症状**：面板点「应用」→ 页面 502，`systemctl status` 显示 `inactive (dead)`，
进程退出码 `code=exited, status=0/SUCCESS`，日志里没有新进程。

**原因**：purge 的重启用「helper 等端口空闲 → SIGTERM 老进程 → 自己 spawn 新进程」。
systemd 托管时，主进程一退出就被判定「正常结束」不重启，同时清理整个 cgroup，
把 helper 和它 spawn 的新进程一起杀掉 → 永久 inactive。

**处理**：不要用 systemd。用 `nohup setsid` + cron 看门狗：

```bash
~/dshctl.sh start
crontab -l | grep dsh-watchdog || echo "* * * * * ~/dsh-watchdog.sh >/dev/null 2>&1" | crontab -
```

本仓库的 `install.sh` 默认就是这样装的。nginx 侧再配 `error_page 502 503 504 → restarting.html`
让空档期显示「正在重启」，实测 10–12 秒恢复。

## 2. `setsid: failed to execute .../bin/dsh.sh: Permission denied`

**原因**：从 Windows 打的 tar 解出来没有 unix 权限位（`dsh.sh` 是 644）。

**处理**：

```bash
chmod +x bin/*.sh scripts/*.sh install.sh
```

`install.sh` 开头已自动补 chmod；`watchdog.sh` / `dshctl.sh` 也有 `bash` 兜底。
本仓库 Release 的 `.tar.gz` 是在 Linux 上打的，权限位完整。

## 3. `service.log: Permission denied`

**原因**：之前用 systemd 的 `StandardOutput=append:` 创建了 root 拥有的日志文件。

**处理**：

```bash
sudo chown -R "$USER":"$USER" ~/dsh-home/logs
```

## 4. `dsh plugin` 报 `pnpm was not found`

**原因**：npm 装的 CLI 不带 pnpm，`dsh plugin` 是转发给 PATH 上的 pnpm。

**处理**：`npm i -g --prefix ~/.local pnpm@11`，确认 `~/.local/bin` 在 PATH。

## 5. `dump-config` 报 `entry "xxx" not found`

**症状**：`dsh --profile web --dump-config` 的 stderr 出现
`[.../cordis.patch.yml] patch: entry "plugin-market" not found`。

**原因**：profile 补丁层用 `- id: xxx` 覆盖已有条目，但该 id 不在当前 bundle 组合里
（例如 `plugin-market` 需要 `@deepseek-ai/dsh-experimental-plugin-market-bundle`）。

**处理**：把对应 bundle 加进 profile 的 `dsh.profile.bundles`：

```bash
python3 - <<'PY'
import json
p='/home/ubuntu/dsh-home/profiles/web/package.json'
d=json.load(open(p))
b=d['dsh']['profile']['bundles']
m='@deepseek-ai/dsh-experimental-plugin-market-bundle'
if m not in b: b.insert(2,m); json.dump(d,open(p,'w'),indent=2,ensure_ascii=False)
print(b)
PY
~/dshctl.sh restart
```

## 6. qwen-studio 不在合成树里

**原因**：`dsh plugin add` 只写 `dependencies`，`bundles` 列表要单独有它
（一般插件声明了 `dsh.bundle` 会被自动加，缺失时手工补）。

**处理**：见上一条，把 `dsh-qwen-studio` 也放进 `bundles`，重启后
`dsh --profile web --dump-config | grep qwen-studio` 应能看到。

## 7. 公网打不开，但服务器上 `curl 127.0.0.1:3080` 正常

**原因（云主机常见）**：NAT 回流（hairpin）不支持，服务器自己 curl 自己的公网 IP 必失败；
真正要看外网可达性。

**处理**：

- 安全组放行端口（这里是 80）
- 确认绑的是回环：`--host 127.0.0.1`，由 nginx 反代；不要试图让 DSH 绑 `0.0.0.0`
  （`--host` 拒绝通配符地址）
- 反代必须设 `proxy_set_header Host $host` 与 `Upgrade`/`Connection`，否则
  DSH 的 authority 校验会 401、WebSocket 会 502

## 8. 反代后 WebSocket 握手 401 / 502

**原因**：cookie 是按 **authority** 签名的。用 `127.0.0.1` 取到的 cookie 拿去请求
`Host: <公网IP>` 必然 401 —— 这是正确行为。

**处理**：用公网 host 走一遍 `/?token=...` 拿新 cookie；确认 nginx 有
`proxy_http_version 1.1` + `Upgrade`/`Connection` 透传；DSH 启动参数带
`--public-url` 与 `--trusted-host`。

## 9. apt 装渗透工具时整条命令无声失败

**原因**：apt 遇到**不存在的包名**（如 22.04 没有 `wpscan`）会拒绝安装整条命令，
已存在的包也一个都不装，退出码可能被 `tail` 掩盖。

**处理**：把不存在的包删掉逐个重试：

```bash
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
  nmap masscan sqlmap gobuster hydra john hashcat nikto whatweb socat proxychains4
```

## 10. redteam `setup.sh --yes` 卡住不动

**症状**：日志停在某个下载之后不再推进，`--yes` 也停。

**处理**：`pkill -f 'redteam/setup.sh'` 后手工补二进制（fscan / gogo / gowitness /
nuclei / ffuf / chisel / ligolo-agent），再跑 `setup.sh --check` 看清单。
注意 fscan 的 release 资产名是 `fscan_<ver>_linux_x64`（不是 `amd64`），
选错会拿到 arm64 二进制。

## 11. purge 面板显示 drifted

**原因**：Linux 上部分补丁本就该 skip（pwsh 工具、`hide-console`、Windows ACL、
win asar handoff）。其余 drifted 多为宿主版本与锚点偏移。

**处理**：

```bash
node ~/dsh-home/profiles/web/node_modules/dsh-purge-community/bin/community.js reanchor list
# 按提示
node .../community.js reanchor apply <id> --yes
```

**不要**把 Windows 的 `*.dshpurge.bak` 拷过来覆盖 —— 那是另一份安装的字节快照。

## 12. 换机重装时想保留一切

保留 `~/dsh-home`（配置、预设、红队工具、会话）即可；`~/.local` 与
`~/dsh-ubuntu-migrate` 重新装。注意 `~/dsh-home/.dsh-web-env` 里的公网参数要按新机器改。