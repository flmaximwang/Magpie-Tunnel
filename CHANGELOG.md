# Changelog

本项目的所有显著变更记录在此。格式基于 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本遵循 [SemVer](https://semver.org/lang/zh-CN/)。

## [1.5.0] - 2026-12-18

### 新增

- **统一设置窗口**：将配置、日志与通用设置合并为「设置 — WebUI-Tunnel」应用内窗口，使用 `NSToolbar` 的 `.preference` 样式提供「通用」「隧道配置」「隧道日志」三个标签页，支持 `⌘1` / `⌘2` / `⌘3` 切换标签页、`⌘W` 关闭窗口；关闭设置窗口后应用继续在菜单栏运行。首次打开在当前聚焦屏幕居中显示，应用保持后台运行期间再次打开保留上次位置与尺寸（原屏幕不可用时回退到当前聚焦屏幕居中），应用完全退出后重新启动重置为居中打开。重复点击设置入口时将窗口带到前台。
- **通用设置与开机自动启动**：「通用」标签页提供「开机自动启动」开关；macOS 13 及以上通过 `SMAppService.mainApp` 注册或注销登录项，需要用户批准时给出指引并提供「打开登录项设置」按钮；macOS 12 回退到 `LaunchAgent`。
- **菜单栏面板设置入口与外部点击关闭**：面板右上角并排显示「重启全部隧道」（`↻`）与齿轮「设置」图标按钮，右下角仅保留「退出」按钮；「设置」在所有状态下始终可用。无配置或配置损坏时点击「添加隧道」/「修正配置」直接打开设置窗口的「隧道配置」标签页。点击面板外部立即关闭；键盘输入中只有单独的 `Esc` 会关闭面板，其他按键以及应用失活相关的快捷键不会关闭面板。
- **远端目标监听状态检测**：守护进程通过已建立的 SSH 转发链路做端到端探测；当本地 SSH 隧道已通但远端目标端口未监听时写入 `target_down` 状态，面板对应行显示橙点「目标未监听」并附远端端口提示，菜单栏图标同步切换为断尾；远端服务恢复监听后自动恢复为「已连接」与完整尾羽。
- **状态实时同步**：新增状态目录监听（`StatusDirectoryWatcher`）与系统唤醒通知刷新；守护写入状态后菜单栏图标与已打开面板立即同步，重启全部隧道完成后也立即刷新，不再仅依赖定时轮询。
- **标准主菜单与编辑快捷键**：安装标准 macOS 主菜单（应用 / 编辑 / 窗口），使 `NSTextField`、`NSSearchField`、`NSTextView` 等支持 `⌘C` / `⌘V` / `⌘X` / `⌘A` / `⌘Z` / `⌘⇧Z` 等编辑快捷键。
- **配置/日志标签页草稿保持与布局重构**：修改留在草稿中，切换标签页时保留草稿，有未保存改动时标签标题显示「隧道配置 •」；隧道配置与隧道日志标签页重新设计布局（侧栏卡片、表单顶端锚定、空态提示、冲突横幅、底部操作栏），消除空白间隙。日志仅在「隧道日志」标签页可见时轮询。

### 变更

- 隧道配置与隧道日志由独立窗口重构为可复用的标签页视图控制器（`ConfigTabViewController` / `LogTabViewController`），统一挂载到设置窗口。
- 新增纯逻辑弹出面板关闭策略 `PopoverDismissalPolicy`，覆盖键盘与鼠标关闭规则并补充测试。
- 统一菜单栏图标与面板状态刷新路径：面板刷新时同步回写菜单栏图标与无障碍标签，重启与保存配置后统一刷新状态界面。
- 版本号 1.4.0 → 1.5.0，`CFBundleVersion` 8 → 9。

### 修复

- **开机自动启动首次状态**：macOS 13+ 应用包首次注册前系统返回 `.notFound`，现按关闭状态处理以便用户开启开关；`register()` 遇到 `.requiresApproval` 视为成功并展示批准指引；未注册时 `unregister()` 直接返回，不再报错。
- **退出应用卡顿/挂起**：退出时立即关闭菜单栏界面，守护停止改在后台线程执行；各隧道监督线程先并行发送 `SIGTERM` 再等待回收，必要时升级 `SIGKILL`；修复 `SSHProcess` 退出等待的并发竞态，避免退出长时间无响应。
- **弹出面板与设置窗口布局**：修正面板齿轮设置按钮位置、弹出面板头部/底部间距，以及设置窗口首次打开在当前聚焦屏幕居中的问题。
- **配置与日志标签页空白间隙**：修复表单滚动区、列表与日志区布局拉伸产生的空白区域（表单文档视图顶端锚定与相关约束调整）。
- 修复菜单栏图标与面板内状态刷新不同步的问题。

### 兼容性（升级无感）

- bundle ID（`com.maxim.magpie-web-tunnel`）、配置目录 `~/Library/Application Support/MagpieWebTunnel`、状态文件路径、日志文件名与 `MAGPIE_TUNNEL_CONFIG/STATUS_DIR/LOG_DIR/LOCK_DIR/SSH_BIN` 环境变量保持不变。
- 旧配置格式与链接格式不变。

## [1.4.0] - 2026-12-15

### 新增

- **隧道类型（Web UI / Background）**：`targets.conf` 新增可选的第 7 字段「类型」（`webui` 默认 / `background`）；配置窗口新增类型下拉框，选择 Background 时隐藏密钥与打开地址输入。菜单栏面板只为 Web UI 隧道显示「打开页面」「复制链接」按钮，Background 隧道仅后台运行并显示「后台」标识。旧配置省略该字段时按 Web UI 处理。
- **从 magpie 专用升级为通用 SSH WebUI 隧道**：目标配置新增可选的第 6 字段「打开地址」（URL 模板），`{port}`/`{key}` 分别展开为本机端口与编码后的密钥，因此同一个守护可以转发 Jupyter、MetaCubeXD、Grafana 等任意远端 loopback HTTP 服务。配置窗口也新增这一行输入并带校验（必须以 `http(s)://` 开头且含 `{port}`）。
- **内置浏览器受限端口拦截与实时警告**：基于 WHATWG Fetch §2.9 与 Chromium `kRestrictedPorts`（82 个 `1...65535` 端口，如 `2049/nfs`、`6000/x11`、`6665–6669/irc`、`10080/amanda` 等），解析 `targets.conf`、新增自动选端口、编辑输入及保存校验均拒绝受限本机端口并提示 `ERR_UNSAFE_PORT` 原因；远端端口不受限制。
- 配置窗口的字段问题提示增至 5 行，覆盖新增的打开地址校验。
- **调整隧道顺序**：配置窗口列表下方新增「上移」「下移」按钮，可调整选中隧道的顺序；注释与空行原样保留，保存后菜单栏面板也按新顺序显示。

### 变更

- Swift Package 内部命名去掉 magpie：模块 `MagpieTunnelCore/Daemon/Status` → `WebUITunnelCore/Daemon/Status`，可执行 `magpie-tunneld` → `webui-tunneld`，`.app` 显示名与产物为 `WebUI-Tunnel.app`，日志与状态文案去掉「magpie 隧道」字样。
- 运行期环境变量仍为 `MAGPIE_TUNNEL_CONFIG/STATUS_DIR/LOG_DIR/LOCK_DIR/SSH_BIN`：生产守护、既有脚本与隔离验收流程都依赖这些名字。只有构建脚本的版本变量改为 `WEBUI_TUNNEL_VERSION/BUILD/UNIVERSAL`。
- `CFBundleVersion` 7 → 8。

### 修复

- **菜单栏面板点击外部立即收起**：修复 `LSUIElement` 模式下点击桌面或其他 App 不会自动关闭面板、必须再点一次菜单栏图标的问题；现在点击面板外任意位置、按 Esc 或 App 失焦都会立刻关闭面板，点击面板内部与菜单栏图标切换保持原有行为。

### 兼容性（升级无感）

- 旧格式（4/5 字段）逐字节照旧：`confLine` 只在实际使用模板时才追加第 6 段；空 key 仍保留行尾 `|`。
- bundle ID（`com.maxim.magpie-web-tunnel`）、配置目录 `~/Library/Application Support/MagpieWebTunnel`、状态文件格式、日志文件名 `magpie-web-tunnel*.log`、`?k=` 参数名全部不变。

## [1.3.1] - 2026-11-22

### 变更

- **菜单栏面板快捷操作平铺**：
  - 移除底部「更多」二级菜单。
  - 将「重启全部隧道」移至面板右上角，改为 `arrow.clockwise` 纯图标按钮（附悬停提示与无障碍标签）；空配置或配置损坏/不可读时自动置灰禁用。
  - 将「退出」移至面板右下角，常规态使用普通文本色、鼠标悬停时标红，点击后仍沿用原有的断开连接 / 未保存草稿确认对话框。
- `CFBundleVersion` 6 → 7。

## [1.3.0] - 2026-11-22

### 新增

- **菜单栏弹出面板取代原生下拉菜单**：顶部一行连接概况（如「2 条隧道，全部已连接」），中间每条隧道一行 —— 彩色圆点 + 名字 + 「打开页面」/「复制链接」（仅在已连接时可用），第二行是状态与 `127.0.0.1:<端口>`，未连接时附带简短原因。底部是「隧道配置」「隧道日志」入口与「更多」（重启全部隧道 / 退出）。
- **隧道配置窗口**（应用内，列表 + 表单）：新增、编辑、删除与撤销删除、删除清单确认、Web 密钥默认遮挡可显示、字段级校验。编辑全部留在草稿里，「保存并应用」一次校验全部并原子写入，保留原有注释与空行；坏行按行号列出原因并可原地修正。文件被外部改动时保留草稿、提示冲突并要求重新载入。保存结果与应用结果分开反馈：收到守护确认才显示「已应用」，10 秒未确认显示「配置已保存，尚未确认应用」。
- **隧道日志窗口**（应用内）：默认应用日志，可切到单条隧道的 SSH 日志；打开即定位最新并实时跟随，向上滚动暂停、点「跳到最新」恢复；支持搜索已加载内容与复制；轮转后继续读取。
- **即时差量应用**：保存后 App 写 `reload.request`（请求 id + 内容摘要），守护每 0.25s 扫描并立刻 apply，用 `reload.ack` 回执实际应用的摘要与目标数。未变化的隧道完全不重启。
- 状态新增「连接中」，与「未连接（附原因）」「状态未知」区分；配置错误（坏行）与连接断开分开显示。
- 对外名称统一为 `WebUI-Tunnel`（显示名、`.app`、README、发布 ZIP 与 Release 标题）；bundle ID、配置/日志路径、最低 macOS 12.0 均不变。

### 变更（行为差异，升级前请读）

- **应用生命周期与守护绑定**：退出应用（含崩溃、被强制退出）会结束守护进程和所有 SSH 子进程；重新打开应用再按已保存配置启动隧道。旧版「关掉菜单栏后守护继续跑」的行为不再存在。
- 守护新增 `--owner-pid <pid>`：绑定到菜单栏 App，App 消失 2 秒内自行退出并杀掉全部 ssh。
- 正常退出时弹出确认框，有未保存草稿时同一对话框提供「保存并退出」「放弃更改并退出」「取消」。
- 配置文件缺失时不再无条件回退内置默认目标：仅首次启动（文件从未存在）使用内置默认值，运行中把文件删除按 0 条目标处理。
- 配置解析的 CRLF 处理修正：`\r\n` 不再被拆成「一行 + 一个空行」，草稿往返不会多出空行。
- `TargetsParser` 的逐行校验统一收敛到 `ConfigDocument.parseRow`，守护与配置窗口共用同一套规则。
- `CFBundleVersion` 5 → 6。

### 升级

- **从 `Magpie Web 隧道.app` 及更早版本升级**：先退出旧版应用，确认 `pgrep -f 'magpie-web-tunnel|webui-tunneld'` 无输出，把旧 `.app` 手动拖进废纸篓，再装新版 `WebUI-Tunnel.app`。安装脚本不探测、不迁移、不删除旧应用，只在发现残留进程时打印提示。
- 配置、日志、状态文件原地复用，无需迁移。

## [1.2.1] - 2026-11-21

### 变更

- **菜单栏门洞拓宽为圆角方形门框**：外轮廓改为占满 36×36 画布的圆角方形（上角 R9），内轮廓沿用原拱门描边中心线（腿 x5/31、冠 r13），墨迹从 30×30 增至 34×34，菜单栏里更饱满。柱脚保留原 round linecap 语言：半圆帽 r2（柱宽 4 的一半），每根柱子自身左右对称。喜鹊剪影与降级态断尾缺口逐字未动。
- `MenuIcon` 代码兜底同步改为填充该门框单连通路径（不再描边旧拱门）。
- `CFBundleVersion` 4 → 5。

### 升级

- `./scripts/build-apps.sh && ./scripts/install-apps.sh --force`，然后在菜单栏点「重启隧道守护」。菜单栏里若没看到图标，点开右侧的 `«` 折叠区，⌘-拖到想要的位置。

## [1.2.0] - 2026-11-20

### 变更

- **Finder 图标换新**：白底圆角方片 + 背后的石红缎带环 + 一只飞过环心的黑喜鹊。缎带环被上方的翅膀遮住一段，下方的尾羽再从环前扫过，形成前后两层的纵深感。取代 1.1.0 的「拱门 + 栖停喜鹊 + 蓝绿虹彩尾羽」。
- **菜单栏图标同步重画**：改为飞越拱门的喜鹊剪影，翅膀在左、头尾在右，尾巴斜穿拱门。尾羽完整 = 全部就绪；尾羽在拱门处断开出一小块分离的羽毛 = 任一异常（含空配置）。仍是 Template Image，自动适配浅/深色与选中高亮。
- `MenuIcon` 的代码兜底（PNG 缺失时）改为按 36 单位坐标系重绘同一套 SVG 轮廓，含降级态的断尾缺口，替代旧的拱门 + 椭圆拼图版本。

### 升级

- `./scripts/build-apps.sh && ./scripts/install-apps.sh --force`，然后在菜单栏点「重启隧道守护」以让新包内的守护接管；配置、状态、日志原地复用。

## [1.1.0] - 2026-11-19

### 变更

- **两个 App 合成一个**：`Magpie Web 隧道.app` 现在同时是菜单栏入口和隧道守护的宿主。`Contents/MacOS/WebUITunnelStatus` 是 `CFBundleExecutable`，包内 `webui-tunneld` 由它拉起；打开 App 即启动隧道（已在跑则不动），菜单「重启隧道守护」= 先停再起，退出菜单栏不杀守护、隧道继续跑。`Magpie Tunnel Status.app` 不再构建。
- **菜单栏图标从 emoji 换成模板图**：`🔗` / `🔗⃠` 退役。新图标是一只栖在隧道拱门上的喜鹊，尾羽贯穿门洞表示全部就绪、尾羽在门洞中断开表示有异常。图标为 Template Image（黑 + alpha），自动适配浅色/深色菜单栏与选中高亮；无障碍标签同步为「magpie 隧道：全部就绪 / 有隧道异常」。
- **Finder 图标重画**：浅灰圆角底 + 石墨拱门 + 黑背白腹的喜鹊 + 蓝绿虹彩尾羽，与菜单栏图标共用同一套轮廓。
- 图标有了可复现的构建链：`resources/icon/*.svg` → `./scripts/build-icon.sh` → `resources/AppIcon.icns` + `resources/icon/MenuIcon-*.png`（生成物已提交，CI 不需要 rsvg-convert）。

### 新增

- `DaemonController` + `DaemonSystem` 协议：守护的检测/启动/重启决策全部可注入测试，12 个新测试只碰假实现，不 spawn、不 kill。
- `MenuIcon` 渲染层 + 4 个图标测试：18 pt 模板图、1x 与 @2x 双表征、纯黑 alpha、按状态缓存。
- `scripts/build-apps.sh` 打包单 App 时把 `MenuIcon-*.png` 一并放进 `Contents/Resources`；CI 校验图标资源、`CFBundleIdentifier` 与包内双可执行文件，并对打包后的二进制跑 `--smoke-test`。

### 移除

- `dist/Magpie Tunnel Status.app` 与 `CFBundleIdentifier com.maxim.magpie-tunnel-status`。
- `MenuState.iconEmoji`（由 `MenuIconState` 取代）。

### 升级

- `./scripts/build-apps.sh && ./scripts/install-apps.sh --force`，然后打开 `Magpie Web 隧道.app`。
- 首次启动会把旧的 bash 守护替换掉：先停旧进程（其 EXIT trap 会清掉 ssh 子进程），再由新 App 拉起包内 `webui-tunneld`；`targets.conf`、`status/`、日志文件原地复用。
- 旧的 `Magpie Tunnel Status.app` 与它的登录项可以删除（安装脚本会提示路径；登录项用 `系统设置 → 通用 → 登录项` 移除）。
- 最低系统版本从 macOS 12 起（此前的 `LSMinimumSystemVersion` 写的是 11.0，但二进制实际 `minos` 一直是 12.0，二者现已对齐）。

## [1.0.0] - 2026-11-14

首个 Swift Package 版本。行为与旧 ad-hoc bash 守护 + 无版本状态 App 完全兼容（配置/状态/日志/URL/菜单不变），唯一有意差异见下。

### 新增

- **WebUITunnelCore 核心库**：`TargetsParser`（targets.conf 解析/序列化，保留注释空行、坏行诊断）、`TunnelURLBuilder`（`?k=` URL 不变量）、`StatusStore`（原子写一行状态）、`RotatingFileLogger`（>2MB 轮转 `.1`）、`SingleInstanceLock`（flock + 旧版目录锁识别）、`TCPProbe`（非阻塞 connect 探测）、`TunnelPaths`（路径常量 + `MAGPIE_TUNNEL_*` 环境覆盖）
- **webui-tunneld 隧道守护**（打包为 `Magpie Web 隧道.app`，替代 bash 版）
  - ssh 参数与旧版逐字节一致的硬化配置（BatchMode/ExitOnForwardFailure/KeepAlive 等）
  - 每目标独立监督线程：spawn → TCP 就绪探测 → 状态文件 → 断线 `ssh 断开 rc=<n>` → 指数退避重连（5s 起、×2、上限 60s；稳定运行 60s 后重置）
  - **差量热重载**：20s 周期按名字 diff，未变化且健康的隧道不再被重启（旧版每次全量重启）
  - 优雅退出：SIGTERM/SIGINT 杀整棵子进程组，无 PPID=1 孤儿；单实例 flock 锁，识别并尊重旧版 `tunnel.lock` 目录锁
- **WebUITunnelStatus 菜单栏 App**（`Magpie Tunnel Status.app`）
  - 🔗 全部就绪 / 🔗⃠ 降级图标；摘要 `magpie 隧道 X/Y`；每目标 `✓/✗ 名字 localhost:端口`
  - 子菜单：打开 magpie / 复制链接 / 完整 URL；操作：刷新 / 编辑目标配置 / 打开隧道日志 / 重启隧道守护 / 退出菜单栏（隧道继续跑）
  - `--smoke-test` 无头模式与 CLI/env 路径覆盖，可在 CI 验证渲染
- **工程化**：Swift Package（macOS 11+，Swift 5 语言模式）、71 个测试（含 mock-ssh 黑盒集成测试）、`scripts/build-apps.sh`（构建 + ad-hoc 签名两 个 .app 到 dist/）、`scripts/install-apps.sh`（安全显式安装，绝不杀运行中的隧道）、GitHub Actions CI、README / docs/architecture / docs/configuration

### 兼容性

- 升级路径：`./scripts/install-apps.sh --force` 后菜单栏点「重启隧道守护」即可；配置、日志、状态文件原地复用
- 空配置文件旧版回退默认目标、新版跑 0 条 —— 唯一有意行为差异（避免幽灵隧道），其余状态文案（`端口未就绪`/`ssh 启动失败`/`ssh 断开 rc=<n>`/`配置移除`/`守护退出`）、URL 形式、文件路径全部保持
