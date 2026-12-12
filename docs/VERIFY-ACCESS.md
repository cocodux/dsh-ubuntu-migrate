# 访问链路验证报告（跳板 DNAT + 本机 TLS 网关）

| 项 | 内容 |
|---|---|
| 验证日期 | 2026-12-13 |
| 结论 | **方案可行**：链路通、认证生效、白名单生效、重启自恢复；发现 5 个必须写进脚本的坑 |
| 被测拓扑 | 客户端 → 跳板 `203.0.113.20:443` → DSH `203.0.113.30:443` → `127.0.0.1:8443`(TLS+basic) → `127.0.0.1:3080`(面板替身) |
| 未覆盖 | 真实 DSH 面板、QuickQ 链路、IPv6、ACME 证书 |
| 说明 | 文中 IP 均为 RFC 5737 文档地址（198.51.100.0/24、203.0.113.0/24），真实主机地址与口令已脱敏 |

## 1. 环境

| 角色 | 主机 | 系统 | 规格 | 初始状态 |
|---|---|---|---|---|
| 跳板 | 203.0.113.20 | Ubuntu 22.04.5 | 1 vCPU / 951 MB | 仅开 22，ufw active |
| DSH | 203.0.113.30 | Ubuntu 22.04.5 | 1 vCPU / 951 MB | 仅开 22，ufw active |
| 客户端（模拟） | 198.51.100.10 | Ubuntu 22.04 | — | 直连跳板，模拟"经 QuickQ 的浏览器" |

面板用 `python3 -m http.server --bind 127.0.0.1 3080` 替身（含 5 MB 二进制用于测速），仅绑回环，与 DSH 的真实绑定行为一致。

## 2. 最终生效配置

**跳板**（只做转发，不解析 HTTP）：

```bash
sysctl -w net.ipv4.ip_forward=1
iptables -t nat -A PREROUTING  -p tcp -d 203.0.113.20 --dport 443 -j DNAT --to-destination 203.0.113.30:443
iptables -t nat -A POSTROUTING -p tcp -d 203.0.113.30 --dport 443 -j MASQUERADE
iptables -A FORWARD -p tcp -d 203.0.113.30 --dport 443 -j ACCEPT
iptables -A FORWARD -p tcp -s 203.0.113.30 --sport 443 -j ACCEPT
ufw route allow proto tcp from any to 203.0.113.30 port 443     # ← ufw 默认 deny routed，必须
netfilter-persistent save
```

**DSH**（TLS + 口令 + 只对白名单源做 DNAT 到回环）：

```bash
sysctl -w net.ipv4.conf.all.route_localnet=1
sysctl -w net.ipv4.conf.enp1s0.route_localnet=1                  # ← 必须在真实网卡上
# nginx: listen 127.0.0.1:8443 ssl; auth_basic; proxy_pass http://127.0.0.1:3080;
iptables -t nat -A PREROUTING -s 203.0.113.20 -p tcp --dport 443 -j DNAT --to-destination 127.0.0.1:8443
iptables -A INPUT -p tcp --dport 80   -j DROP
iptables -A INPUT -p tcp --dport 443  -j DROP
iptables -A INPUT -p tcp --dport 3080 -j DROP
ufw allow from 203.0.113.20 to any port 8443 proto tcp
netfilter-persistent save
```

结果：`ss -ltn` 只有 `127.0.0.1:8443`、`127.0.0.1:3080`、`0.0.0.0:22` —— **公网口零监听**。

## 3. 测试结果

### 3.1 正向

| 用例 | 期望 | 实测 |
|---|---|---|
| 经跳板，无口令 | 401 | **401** |
| 经跳板，正确口令 | 200 + 内容 | **200** `DSH-STANDIN-OK` |
| 通过链路取 5 MB | 完整下载 | **完整**，1.3–1.6 MB/s |
| TLS 证书 | 自签，CN=dsh.local | **CN=dsh.local**，有效期至 2029-03-16 |

### 3.2 负向（全部符合预期）

| 用例 | 实测 |
|---|---|
| 绕过跳板直连 DSH:443 | 000（无监听） |
| 直连 DSH:3080 / :80 | 000 / 000 |
| 打跳板:80（未配置转发） | 000 |
| 从 DSH 本机用自己的公网 IP 访问 443（源非白名单） | 000（被拒） |
| 错误口令 | 401 |

### 3.3 持久化（重启验证）

| 主机 | 重启后自恢复项 | 结果 |
|---|---|---|
| DSH | nginx（8443 TLS）、DNAT→127.0.0.1:8443、`route_localnet=1`、ufw 8443 白名单 | **全部恢复**，链路 401/200 正常 |
| 跳板 | `ip_forward=1`、DNAT、MASQUERADE、`ufw-user-forward` 放行 | **全部恢复**，链路正常 |

### 3.4 性能

| 指标 | 基线（客户端→跳板直取） | 链路（客户端→跳板→DSH→TLS+auth） | 差值 |
|---|---|---|---|
| 5 MB 下载 | 1.95–2.45 s（2.0–2.6 MB/s） | 3.22–3.80 s（1.3–1.6 MB/s） | +1.3 s 量级 |
| TTFB（小请求） | 0.36 s | 0.95 s | **+0.59 s** |
| RTT 参考 | 客户端→跳板 233 ms；客户端→DSH 227 ms | — | — |

TTFB 的增量 = 多一跳 RTT（约 230 ms）+ TLS 握手（2 RTT）+ basic auth。面板是流式输出，交互可感知但可用；**图片/大附件建议走 CDN 或压缩**。

## 4. 踩到的坑（必须写进 `access.sh`）

| # | 坑 | 现象 | 正解 |
|---|---|---|---|
| 1 | **ufw 默认 `deny routed`** | 跳板 DNAT 规则齐全但仍超时 | `ufw route allow ...`，不要只加 iptables FORWARD |
| 2 | **ufw 默认 `deny incoming`** | DSH 上 DNAT 后连接被丢 | `ufw allow from <跳板IP> to any port 8443` |
| 3 | **`REDIRECT` 指向网卡地址** | `REDIRECT --to-ports 8443` 把目标改成 `203.0.113.30:8443`，而 nginx 只听 `127.0.0.1:8443` → 立刻 RST（0.09 s） | 用 `DNAT --to-destination 127.0.0.1:8443` |
| 4 | **`route_localnet` 只设 `all` 不够** | `all=1` 但 `enp1s0=0` 时仍 RST | 必须同时设具体网卡：（接口名从 `ip route` 取，Vultr 是 `enp1s0`） |
| 5 | **Host 头是跳板地址** | 后端收到 `Host: 203.0.113.20` | DSH 的 `DSH_PUBLIC_URL`/`DSH_TRUSTED_HOST` 必须写跳板地址；`Authorization` 会透传给后端，建议 nginx `proxy_set_header Authorization "";` |

补充：`X-Forwarded-Proto: https` 已正确透传；路径与查询串保持不变（实测 `/some/path?x=1` 原样到达）。

## 5. 对风险登记的影响

| ID | 原等级 | 验证后 | 依据 |
|---|---|---|---|
| R1 裸入口 | 高 | **低** | 无口令 401，页面内容不暴露；可再加 fail2ban 或限制速率 |
| R2 明文链路 | 高 | **低** | 跳板只转发 TLS 密文（抓包可见 SNI，但无内容） |
| R5 公网暴露 | 高 | **消除** | `ss -ltn` 公网零监听；即使 ufw 失效也无可连服务 |
| R4 白名单依赖 IP | 中 | 中 | 跳板换 IP 需同步 `ufw`/DNAT 规则，方向是拒绝而非放行 |

## 6. 复现步骤（从零到通）

1. 跳板：`ip_forward=1` → 4 条 iptables → `ufw route allow` → `netfilter-persistent save`
2. DSH：装 nginx + `apache2-utils` → 自签证书 → `htpasswd` → `listen 127.0.0.1:8443 ssl` + `auth_basic` + `proxy_pass 127.0.0.1:3080` → `route_localnet=1`（all + 网卡）→ DNAT 白名单 → `ufw allow from 跳板 to 8443` → `netfilter-persistent save`
3. 客户端：访问 `https://<跳板IP>/`，先过 basic auth，再由 DSH 的 token 登录

## 7. 未覆盖 / 后续

- **真实 DSH 未安装**：本次用替身验证链路；DSH 的 cookie 绑定 authority、`/api` browser-trust fence 需在实机再验一次（已知：`Host` 必须等于 `DSH_TRUSTED_HOST`）。
- **QuickQ 未参与**：本次由控制机直连跳板模拟客户端；QuickQ 只影响"跳板看到的源 IP"，不影响上面的配置。
- **IPv6 未测**：若启用 AAAA，需要给 nginx 加 `listen [::1]:8443` 并对 v6 做同样的 DNAT。
- **证书**：本次自签；生产建议域名 + ACME（跳板 80 需转发到 DSH 以支持 HTTP-01）。

## 8. 测试环境清理

```bash
# DSH
systemctl disable --now standin; rm -f /etc/systemd/system/standin.service /srv/echo.py
rm -f /etc/nginx/sites-enabled/dsh-gw /etc/nginx/sites-available/dsh-gw
iptables -t nat -F PREROUTING; iptables -F INPUT; netfilter-persistent save
# 跳板
rm -f /etc/nginx/sites-enabled/base /etc/nginx/sites-available/base
iptables -t nat -F PREROUTING; iptables -F FORWARD; netfilter-persistent save
```

> 两台 VPS 的 root 口令是通过聊天传递的，验证完请改密码或改为密钥登录后再继续使用。

---

## 9. 脚本化复验（`scripts/access.sh` v1.2.0）

上面 §1–§8 是手工验证；把结论固化进脚本后，又在同一对 VPS 上从**干净状态**复验了一遍：

| 步骤 | 命令 | 结果 |
|---|---|---|
| DSH 侧 apply | `access.sh apply --profile gateway-jump --whitelist 203.0.113.20 --public-host 203.0.113.20 --basic-user admin` | doctor 12 项全绿；自动生成证书、htpasswd、`route_localnet`、iptables 链、`.dsh-web-env`（authority=`https://203.0.113.20/`） |
| 跳板侧 apply | `access.sh jump-apply 203.0.113.30 203.0.113.20 443` | DNAT/MASQUERADE/FORWARD 三条规则就位并持久化 |
| 幂等 | 连续 apply 两次 | `DSH_EDGE_NAT` DNAT 规则仍 1 条、`DSH_EDGE_IN` 仍 6 行（无重复） |
| 认证 | 客户端 → 跳板 | 无口令 401；`admin:<BASIC_PASS>` 200 |
| 回滚 | `access.sh rollback` | 链与站点移除、8443 停止监听、客户端立即 000；再 apply 恢复 401/200 |
| 重启 | 两台各重启一次 | DSH 上 nginx/证书/DNAT/route_localnet/ufw 全恢复；跳板 ip_forward/DNAT/FORWARD 全恢复；链路 401/200 |
| 自检 | `access.sh doctor`（无参数读 access.conf） | 全绿；`show` 正确回显 profile/authority |

修复的脚本级缺陷（手工验证没暴露、脚本化才暴露）：

| 缺陷 | 现象 | 修法 |
|---|---|---|
| `DSH_EDGE_IN` 未放行回环 | doctor 自己的 `curl 127.0.0.1:8443` 被 DROP，误报 TLS/401 失败 | 链首加 `-i lo -j ACCEPT` |
| apply 用 CLI 参数时不落盘 | 之后 `doctor/show` 读不到配置，退回 `local` | 新增 `write_conf()`，apply 后写 `access.conf` |
| `show` 的 profile 标签错 | 显示 `local` 但实际 gateway | 修正 profile 优先级：显式 `--profile` > 配置 > 默认 |
| edge=off 时 authority 乱算 | 显示 `http://<公网IP>:8443/` | edge 关闭时沿用 `.dsh-web-env` 里的值 |
