# 配置参考

## targets.conf

位置：`~/Library/Application Support/MagpieWebTunnel/targets.conf`（可用 `MAGPIE_TUNNEL_CONFIG` 或 `--config` 覆盖，见下）。

```text
# WebUI 隧道目标配置 —— 改这一个文件，隧道守护和菜单栏 App 都跟着变
TC2C4G2026|3430|ubuntu@43.142.18.254|3430|3bdf4869eb195854f1f322fee217dc6d
ZLab4090D|3431|wangfanlin1@100.68.85.3|3430|
MetaCubeXD-Server|8788|ubuntu@43.142.18.254|8788||http://127.0.0.1:{port}/
Postgres|35432|ubuntu@43.142.18.254|5432|||background
```

### 行格式

```
名字|本地端口|SSH目标|远端端口|密钥|打开地址|类型
```

| 字段 | 规则 |
| --- | --- |
| 名字 | 非空；不得含 `/` `\` `:`，不得以 `.` 开头（防路径穿越，因为名字直接拼进日志/状态文件路径）；不得重复 |
| 本地端口 | 1–65535；**不同目标之间不得重复**（一条隧道就是一个 127.0.0.1 监听）；**拒绝主流浏览器会拦截的受限端口**（WHATWG Fetch / Chromium `ERR_UNSAFE_PORT` 列表，如 `2049`、`6000`、`6665–6669`、`10080` 等） |
| SSH目标 | 非空；`user@host` 形式（与命令行 ssh 一致，可含别名） |
| 远端端口 | 1–65535；远端 sshd 侧转发目标（哪个服务跑在远端 loopback 上就填哪个端口） |
| 密钥 | 可为空（行尾保留 `|` 即 5 段空值，或直接 4 段）；空 = 老规则 URL 不带 `?k=` |
| 打开地址 | 可选；URL 模板，须以 `http://` 或 `https://` 开头并含 `{port}`。`{port}`/`{key}` 分别展开为本机端口/编码后密钥。留空 = 老规则 `http://127.0.0.1:<端口>/?k=<密钥>`；Background 类型不校验、也不使用该字段 |
| 类型 | 可选；`webui`（默认，省略即 Web UI）或 `background`。Web UI 隧道在菜单栏面板里有「打开页面」「复制链接」按钮；Background 隧道只在后台运行，面板里不显示这两个按钮（显示「后台」标识） |

### 为什么有「打开地址」

同一个守护既能转 magpie web（URL 需要 `?k=<key>` 这种约定），也能转 Jupyter（`/lab?token=…`）、
MetaCubeXD（裸 `http://127.0.0.1:<port>/`）、Grafana 等任意远端 loopback HTTP 服务。
前五个字段与具体 WebUI 无关；第 6 段把这些服务的 URL 差异也用配置表达出来，而不是在代码里特判。
**旧的两条内置规则没有第 6 段，因此行为逐字节不变。** 第 7 段「类型」同样可省略，省略时按 Web UI 处理。

### 解析行为

- `#` 开头为注释，空行忽略；**保存时注释与空行原样保留**（配置窗口写回时也会保留它们）
- 坏行不致命：字段数不是 4/5/6/7、端口越界、名字非法、重复名字/端口 —— 该行忽略，诊断写入主日志，其余行正常生效。配置窗口会把坏行显示成可编辑的一行，原地改好即可
- 文件**首次**启动时不存在 → 使用内置默认值（上面的 TC2C4G2026 / ZLab4090D 两条），`--no-default-targets` 可关掉这个兼容行为
- 文件存在但 0 条有效目标 → 一条隧道都不跑（旧 bash 版此时会退回默认值，这是唯一有意的行为差异，避免幽灵隧道）
- 运行中重读时文件缺失 → 同样按 0 条目标处理（不会复活刚删掉的隧道）；文件暂时不可读（权限等）→ 保持现有目标不变，下个周期重试

### 生效节奏

守护每 `--reload-interval`（默认 20s）轮询重读一次并**差量**应用：同名且同配置的隧道不重启；变化的先停后启；删除的写 `down|<epoch>|配置移除`。

在配置窗口按「保存并应用」时不等轮询：App 写一份 `reload.request`（请求 id + 文件内容摘要），守护每 0.25s 扫这个目录，读到就立刻 apply，并把实际应用的内容摘要与目标数写进 `reload.ack`。App 只有在请求 id 与摘要都对得上时才显示「已应用」；10 秒内没等到则显示「配置已保存，尚未确认应用」，绝不谎报成功。

WebUI-Tunnel 每 `--refresh-interval`（默认 10s）重读状态目录；面板打开时会立即刷新一次。

## 环境变量覆盖

测试与隔离部署用，优先级：**命令行 > 环境变量 > 默认路径**。

变量名保留 `MAGPIE_TUNNEL_` 前缀是**有意的兼容决定**：运行中的生产守护、用户现有的启动脚本与隔离验收脚本都依赖这些名字和默认路径，改名只会制造无收益的破坏。

| 变量 | 覆盖对象 |
| --- | --- |
| `MAGPIE_TUNNEL_CONFIG` | targets.conf 路径 |
| `MAGPIE_TUNNEL_STATUS_DIR` | 状态文件目录（默认 `…/MagpieWebTunnel/status`） |
| `MAGPIE_TUNNEL_LOG_DIR` | 日志目录（默认 `~/Library/Logs`） |
| `MAGPIE_TUNNEL_LOCK_DIR` | 锁目录（默认 `…/MagpieWebTunnel`） |
| `MAGPIE_TUNNEL_SSH_BIN` | ssh 可执行文件路径（默认 `/usr/bin/ssh`；测试注入 mock） |

## webui-tunneld 命令行

```
webui-tunneld [--config <path>] [--status-dir <path>] [--log-dir <path>]
               [--lock-dir <path>] [--ssh-bin <path>]
               [--poll-interval <sec>] [--reload-interval <sec>]
               [--health-interval <sec>] [--probe-settle <sec>]
               [--http-probe-timeout <sec>]
               [--owner-pid <pid>] [--no-default-targets] [-h]
```

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `--poll-interval` | 0.5 | 隧道启动后 TCP 探测就绪的步长（60 步 = 30s 上限） |
| `--reload-interval` | 20 | 配置差量重载周期（旧版同值） |
| `--health-interval` | 10 | 隧道建立后的端到端健康复查间隔 |
| `--probe-settle` | 0.8 | 被动 TCP 探测观察窗口（识别远端未监听的立即 EOF） |
| `--http-probe-timeout` | 3.0 | 端到端 HTTP `HEAD /` 存活探测超时（连续 3 次超时判定转发卡死并重启 `ssh`） |
| `--owner-pid` | 无 | 绑定到这个菜单栏 App；App 消失（含崩溃、被强退）后守护 2s 内自行退出并杀掉全部 ssh。App 启动时会自己带上这个参数 |
| `--no-default-targets` | 关 | 配置文件缺失时不要回退到内置默认目标（跑 0 条） |

参数错误 exit 64；已有守护在跑（flock 冲突或旧目录锁里有活 pid）exit 1 并提示对方 pid；SIGTERM/SIGINT 优雅退出 exit 0。

## WebUITunnelStatus 命令行

```
WebUITunnelStatus [--config <path>] [--status-dir <path>] [--log-dir <path>]
                   [--lock-dir <path>] [--ssh-bin <path>]
                   [--refresh-interval <sec>] [--smoke-test]
```

这五个路径参数是 App 的**唯一真相**：App 拉起包内 `webui-tunneld` 时会把它们连同 `--owner-pid` 一起原样传给守护（同时继承 App 的环境变量，命令行为准）。所以隔离运行（如 `--lock-dir /tmp/magpie-accept/lock`）不会去抢生产锁，也不会误杀生产守护。

`--ssh-bin`：覆盖隧道使用的 ssh 可执行文件（默认 `/usr/bin/ssh`），用于注入 mock ssh；不传时仍可由 `MAGPIE_TUNNEL_SSH_BIN` 覆盖。

`--smoke-test`：不接触状态栏，构建一次菜单模型打印后退出（exit 0）——用于 CI/脚本自检。

## SSH 参数（不可配置，固化在 SSHProcess.swift）

```
ssh -N \
  -o ExitOnForwardFailure=yes -o BatchMode=yes -o ConnectTimeout=15 \
  -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o TCPKeepAlive=yes \
  -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
  -o NumberOfPasswordPrompts=0 \
  -L 127.0.0.1:<本地端口>:127.0.0.1:<远端端口> <SSH目标>
```

全部非交互硬化项与旧 bash 版一致（`ServerAliveInterval` 从 `30` 收紧至 `10`，使断链/黑洞场景的兜底检测从 90–120s 缩短至约 30s）；只支持公钥认证 —— 私钥请先配好 `ssh-agent` / `~/.ssh/config`。

## 排查网络代理 / TUN 干扰（如 Stash）

本机开启 Stash / Clash TUN（Enhanced Mode）时，**分流规则写 `DIRECT` 只会绕过代理节点，不会绕过 `utun` 虚拟网卡**。此时 `ssh` 仍连向 fake-IP（如 `198.18.0.1`），由代理进程代为建连，`TCPKeepAlive=yes` 只能探测到本机 TUN，链路抖动时更容易出现 `keepalive_timeout` 与转发通道卡死。

验证 SSH 主机是否真正绕过 TUN：

```bash
route -n get <服务器IP>
netstat -anv -p tcp | grep "<服务器IP>.22"
```

- **尚未绕过 TUN**：`route -n get` 的 `interface` 为 `utun*`，`netstat` 中可见 `ssh` 连向 `198.18.0.1`、再由 `Stash`/`mihomo` 转发出去。
- **真正直连**：`route -n get` 的 `interface` 为物理网卡（如 `en0` / `en11`），`netstat` 中仅 `ssh` 直接连向服务器 `:22`。

如需真正绕过 TUN，需在代理的 **TUN 排除路由**（如 Stash UI「跳过路由」/ 配置项 `tun.route-exclude-address`）中加入 `<服务器IP>/32`（**必须是 IP/CIDR 网段，不能带 `:22` 端口**），并**关开一次增强模式 / TUN** 让系统扩展重建路由表，然后重连隧道。

此外，远端 Linux 主机的 `sshd` 若保持默认 `ClientAliveInterval 0`，客户端异常断开后旧会话会长时间残留；建议在远端 `/etc/ssh/sshd_config` 配置：

```text
ClientAliveInterval 30
ClientAliveCountMax 3
```
