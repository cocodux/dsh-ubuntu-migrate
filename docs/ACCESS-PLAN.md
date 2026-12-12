# 访问方案决议与操作报告（QuickQ → 跳板 → DSH）

| 项 | 内容 |
|---|---|
| 文档版本 | v1.0 |
| 状态 | **待执行**（未改动任何线上配置） |
| 适用实例 | DSH `0.2.2-rc.3` / 本机 `198.51.100.10` / 端口 3080 / nginx 80 反代 |
| 客户端环境 | Win11 + QuickQ（TUN 全局）+ 浏览器 |
| 决议 | 采用 **方案 A：跳板 DNAT 转发 + DSH 白名单**，并登记 8 项残留风险 |

---

## 1. 决议

**目标**：面板不再对公网开放；家庭 IP 不出现在 DSH；客户端零额外软件（只用 QuickQ）。

**入选方案**：`Win11(QuickQ) → 跳板 VPS:80 → DSH:3080`，跳板只做 TCP 的 `DNAT + SNAT`，DSH 只放行跳板 IP。

### 候选对比

| 方案 | 客户端 | 跳板角色 | DSH 公网监听 | 配置量 | 结论 |
|---|---|---|---|---|---|
| **A（选中）** | QuickQ | TCP 转发 | 3080（仅跳板可连） | 跳板 5 条 + DSH 3 处 | 最省事，风险可接受（见 §2） |
| B | QuickQ | nginx + WG 到 DSH | 无 | 跳板约 12 条 | 更安全，作为 A 的升级路径 |
| ① | QuickQ + WireGuard | 无 | 无 | DSH 5 步 + 客户端装 WG | 客户端要多装软件，被否 |
| ③ | QuickQ + WG + 跳板 | UDP 转发 | 无 | 三端 | 多一跳，收益不抵延迟，被否 |

### 选 A 的理由

1. 客户端零改动（不装 WireGuard），QuickQ 已解决“家庭 IP 暴露”。
2. 跳板只做三层转发，不解析 HTTP，不持密钥，性能几乎无损耗。
3. DSH 侧只改 3 处（监听地址、authority、防火墙），可 5 分钟内回滚。

---

## 2. 残留风险登记（本决议的一部分）

等级：**高**＝可能直接导致凭据或面板失控；**中**＝需要持续注意；**低**＝可接受。

| ID | 风险 | 等级 | 影响 | 缓解措施（未实施，随本决议待办） | 接受理由 |
|---|---|---|---|---|---|
| R1 | 跳板 80 端口是裸公网入口，无认证层 | **高** | 扫描器可见登录页；token 是唯一屏障 | 加 nginx `auth_basic`；或改用方案 B | token 为长随机串，30 天 cookie 绑定 authority，无口令爆破面 |
| R2 | 跳板→DSH 为明文 HTTP | **高** | token、会话内容在该段公网可被嗅探 | 跳板 nginx `proxy_pass https://DSH`（自签/LE）；或改 B 的 WG 内网 | 两端均为自有 VPS，路径主要在骨干网 |
| R3 | QuickQ 是第三方，知道真实 IP / DNS，首次 token 经其链路 | 中 | 身份与凭据暴露给 VPN 运营方 | 首次登录关 QuickQ；或全程 HTTPS + 不改 token | 用户已在用该 VPN，属既有风险 |
| R4 | 白名单绑定跳板 IP，跳板换 IP 后规则失效 | 中 | 访问中断（不会误开放） | 变更时同步 `ufw`；文档记录固定 IP | 失败方向是“拒绝”而非“放行”，可接受 |
| R5 | DSH 改为绑公网 IP，若 ufw 规则未持久化/顺序错误 → 短暂裸露 | **高** | 面板短时对全网可见 | `ufw enable` 持久化 + 改后立刻 `ss -ltn`/`ufw status` 双验；保留 nginx 关闭前的回退窗口 | 有明确验证点，且窗口内 token 仍有效防护 |
| R6 | 单点故障：跳板宕机即无法访问（公网 3080 已 deny） | 中 | 无法登录面板 | Vultr Console 兜底；临时 `ufw allow 80` + `dshctl restart` | 有 Console 通道 |
| R7 | token 链接进浏览器历史 / 若启用 nginx 则进 `access_log` | 中 | 迁移设备或泄露历史即可重放 | 首次登录后清历史；nginx 若启用则 `access_log off` | 30 天 cookie 本就长期有效，风险与便利权衡 |
| R8 | authority 变更使旧 cookie 全部失效 | 低 | 需重新 token 登录一次 | 记录在 runbook P3 | 一次性成本 |

**风险结论**：R1/R2/R5 是“高”，但都能用 5–10 分钟内的增量动作降级（basic auth / TLS / 规则持久化）。若三项都不做，本方案只适合“单人、短期、可接受路径嗅探”的使用场景。

---

## 3. 架构与数据流

![链路](images/access-chain-quickq-jump.png)

```
Win11 (QuickQ)  ──►  跳板 VPS:80  ──DNAT/SNAT──►  DSH 198.51.100.10:3080
   浏览器              iptables 转发                  ufw: 仅跳板 IP 可连
```

| 观察点 | 看到什么 |
|---|---|
| 你的 ISP | 你在用 QuickQ（到 QuickQ 节点的流量） |
| QuickQ | 你的真实 IP、跳板 IP |
| 跳板 | QuickQ 出口 IP；HTTP 明文（若只做 DNAT，则仅转发字节流） |
| DSH | 跳板 IP；面板访问来源 `JUMP_IP`，家庭 IP 不出现在日志 |

---

## 4. 变更清单

### 4.1 DSH（3 处）

| # | 变更 | 现值 | 目标值 |
|---|---|---|---|
| 1 | 监听地址 | `127.0.0.1:3080` | `198.51.100.10:3080`（`DSH_BIND`） |
| 2 | authority | `http://198.51.100.10/`、`198.51.100.10` | `http://JUMP_IP/`、`JUMP_IP` |
| 3 | 防火墙 | 80 开放、3080 仅回环 | `allow from JUMP_IP to 3080` + `deny 3080` + 关 nginx |

脚本改动：`~/dshctl.sh`、`~/dsh-watchdog.sh` 各 2 处 `127.0.0.1` → `$DSH_BIND`（否则 `status` 误报、看门狗会重复拉起）。

### 4.2 跳板（5 条 iptables + 持久化）

```bash
J=JUMP_IP ; D=198.51.100.10
sysctl -w net.ipv4.ip_forward=1
iptables -t nat -A PREROUTING  -p tcp -d $J --dport 80 -j DNAT --to-destination $D:3080
iptables -t nat -A POSTROUTING -p tcp -d $D --dport 3080 -j MASQUERADE
iptables -A FORWARD -p tcp -d $D --dport 3080 -j ACCEPT
iptables -A FORWARD -p tcp -s $D --sport 3080 -j ACCEPT
apt install -y iptables-persistent && netfilter-persistent save
```

`MASQUERADE` 不可省：否则 DSH 看到 QuickQ 出口 IP，会被白名单挡掉。

### 4.3 客户端

QuickQ 保持开启；浏览器访问 `http://JUMP_IP/?token=...`（由 `dshctl token` 输出），一次换 30 天 cookie。

---

## 5. 操作步骤（P0–P5）

| 阶段 | 动作 | 命令要点 | 通过标准 | 失败回退 |
|---|---|---|---|---|
| P0 快照 | 备份现状 | `cp .dsh-web-env{,.bak}`、`cp dshctl.sh{,.bak}`、`cp dsh-watchdog.sh{,.bak}`、`crontab -l > crontab.bak`、`ss -ltn > listen.before.txt`、`cp /etc/nginx/sites-available/dsh{,.bak}` | 6 个备份文件存在 | — |
| P1 跳板 | 配转发 | §4.2 五条 + `ufw allow 80/tcp` | 跳板上 `sysctl net.ipv4.ip_forward`=1；`iptables -t nat -L -n` 见 DNAT | `iptables -t nat -F` |
| P2 DSH 绑定 | 改监听 + 脚本 | `.dsh-web-env` 写 `DSH_BIND=198.51.100.10`、`DSH_PUBLIC_URL=http://JUMP_IP/`、`DSH_TRUSTED_HOST=JUMP_IP`；脚本替换 2 处 | `ss -ltnp \| grep 3080` 显示 `198.51.100.10:3080` | 改回 `127.0.0.1` + restart |
| P3 白名单 | 收防火墙 | `ufw allow from JUMP_IP to any port 3080 proto tcp`、`ufw deny 3080` | 公网 `curl --max-time 3 http://198.51.100.10:3080/` 超时 | `ufw allow 3080` |
| P4 切换入口 | 验证登录 | `dshctl token` 取链接 → 客户端 QuickQ 打开 | 登录成功、能发消息、`/api` 不 403 | 见 §6 |
| P5 收尾 | 关旧入口 | `systemctl stop nginx && systemctl disable nginx`；清 `service.log` 历史 token | 公网 80 不可达；跳板入口正常 | `systemctl enable --now nginx` |

> P5 之前旧链路（`http://198.51.100.10/`）保持可用，作为退路。

---

## 6. 回滚

三条互相独立，按需单点执行：

```bash
# 1) DSH 退回回环 + 恢复 nginx
sed -i 's/^export DSH_BIND=.*/export DSH_BIND=127.0.0.1/' ~/dsh-home/.dsh-web-env
sed -i "s#^export DSH_PUBLIC_URL=.*#export DSH_PUBLIC_URL='http://198.51.100.10/'#" ~/dsh-home/.dsh-web-env
sed -i "s#^export DSH_TRUSTED_HOST=.*#export DSH_TRUSTED_HOST='198.51.100.10'#" ~/dsh-home/.dsh-web-env
~/dshctl.sh restart ; systemctl enable --now nginx

# 2) 撤销跳板转发
iptables -t nat -F ; netfilter-persistent save

# 3) 恢复脚本原件
cp ~/dshctl.sh.bak ~/dshctl.sh ; cp ~/dsh-watchdog.sh.bak ~/dsh-watchdog.sh
```

---

## 7. 验收清单

- [ ] `ss -ltnp | grep 3080` → 只有 `198.51.100.10:3080`，无 `0.0.0.0`
- [ ] 公网直连 `http://198.51.100.10:3080/` 超时（被 ufw 拒）
- [ ] 公网 80 已关闭（P5 后）
- [ ] `http://JUMP_IP/?token=...` 登录成功，cookie 30 天
- [ ] 面板能发消息、能打开工作区、无 `/api` 403
- [ ] 跳板 `iptables -t nat -L -n -v` 有计数增长
- [ ] `~/dshctl.sh status` 显示运行中（不再误报）
- [ ] `~/dshctl.sh token` 输出的链接是跳板地址
- [ ] 看门狗日志无“重复拉起/端口冲突”

---

## 8. 遗留待办（在 A 之上降级风险）

| 对应风险 | 待办 | 预计耗时 |
|---|---|---|
| R1 | 跳板 nginx + `auth_basic`（或直接升级方案 B） | 10 分钟 |
| R2 | 跳板→DSH 改 TLS 或 WG | 10–15 分钟 |
| R3 | 首次登录关 QuickQ；token 每周轮换 | 2 分钟 |
| R7 | 浏览器清历史；若上 nginx 则 `access_log off` | 2 分钟 |

---

## 9. 变更记录

| 日期 | 版本 | 变更 | 执行人 |
|---|---|---|---|
| 2026-12-13 | v1.0 | 建立决议：方案 A 入选，登记 R1–R8；**尚未执行** | — |
