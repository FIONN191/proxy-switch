# `proxy(switch)` (`ProxySwitch.app`) 设计说明

## 1. 目标与安全约束
- **核心问题**：本机同时安装了 21 个代理/VPN 客户端；其中「星云加速器」专供 Claude（澳洲住宅 IP + `utun4`），而 Clash Verge / FlClash 等用于其他 IP。并开多个 TUN 客户端会互相抢 `utun` 路由与系统 DNS；切离星云时如果 `claude` CLI / `Claude Desktop` / `Token Monitor` 仍在运行，或切回星云时残留脏系统代理，都会导致真实 IP 或其他代理 IP 暴露给 Anthropic。
- **零触碰原则**：开发、构建、测试及只读巡检期间，绝不停止、重启或干扰正在运行的星云加速器（`astral-tun` / `utun4`）。

## 2. 架构与模块划分
- `Sources/Models.swift`：全部 21 个已装代理软件的注册表、休眠后台辅助进程清单、只读快照 `NetworkSnapshot`、安全门禁与切换日志模型。
- `Sources/SystemProbe.swift`：纯只读系统探测器（`NSWorkspace`、`ps`、`scutil --proxy/--dns/--nc`、`ifconfig`、`netstat -anv -p tcp`、`pf` 锚点、Clash Verge `Script.js`/`profiles/*.yaml`、`SQLite3` 只读打开 FlClash `database.sqlite` 与 Antify `Configuration.store`），以及纯函数 `SnapshotEvaluator.evaluate(input:)` 便于单元测试。
- `Sources/SwitchEngine.swift`：基于 `SystemActionExecutor` 协议（含 `LiveSystemExecutor` 与可测 `MockSystemExecutor`）的一键互斥切换状态机，内置「演练模式（Dry-Run）」开关、Claude 安全门禁、脏系统代理检测与一键修复。
- `Sources/EgoTheme.swift`：对齐 `https://lite.ego.app/` 的视觉设计系统（`#E5E5E5` 画布、`#FFFFFF`/`#F7F7F7` 细描边圆角卡片、深海蓝 `#152256` 到电光蓝 `#0880F7` 渐变胶囊按钮、钴蓝 `#204493` 宽字距标题、`superellipse` 连续圆角）。
- `Sources/MainWindowView.swift` & `Sources/MenuBarPopoverView.swift`：桌面主控制台（`940 × 680`）+ 顶部菜单栏紧凑面板（`340 × 450`）双形态 UI。
- `Sources/main.swift`：AppKit `NSApplicationDelegate` 入口，支持 `--dump-snapshot` 纯只读 CLI 输出。

## 3. 21 个代理客户端分类策略
- **默认置顶核心（4 个）**：`星云加速器`（Claude 专属）、`Clash Verge`（已配 10 条 `REJECT`）、`FlClash`（已配 10 条 `REJECT`）、`Shadowrocket`。
- **其余监控代理（17 个，可折叠与自定义星标置顶）**：`Antify`、`PangeaVPN`、`TopSAP`、`ZodAccess`、`ClashMac`、`Clash`、`Stash`、`v2rayN`、`HZVPN`、`PPVPN`、`QuickQ For Mac`、`SingLinkVPN`、`阿伟云`、`Luoyun`、`影子`、`聚盟云`、`JGJS`。
- **防误报机制**：
  - `clash-verge-service`、`app.clashmac.helper`、`PangeaDaemon`、`LocalTopserv`、`network.singlink.core.helper`、`PPVPN Agent` 等随系统启动的闲置辅助进程单独展示为「休眠后台 Helper」，不计入正在抢 TUN 的冲突。
  - `Antify` 支持只读检查 `Configuration.store`（`ZDEFAULTMODE == 'direct'` 且 0 出站/0 规则时标记为「空转未接管」，默认不触发冲突警报）。

## 4. 一键互斥切换状态机
1. **Claude 安全门禁**：只要离开「星云加速器」且检测到 `claude` CLI / `Claude Desktop` / `Token Monitor` 仍在运行，强制弹出门禁确认窗（提醒顺手关闭 Chrome 里的 `claude.ai` 标签页），支持一键优雅退出后继续或取消。
2. **优雅退出旧代理**：通过 `NSRunningApplication.terminate()`（等价 `Cmd+Q`）与 `scutil --nc stop` 关闭其他已运行代理。
3. **等待通道净空（≤10 秒）**：确认旧核心进程（`astral-tun` / `verge-mihomo` / `FlClashCore`）退出、旧 `utun` 清理完毕、且 `scutil --proxy` 全部归零。若残留脏系统代理，立刻安全中止切换并提示一键清零。
4. **启动目标代理与切后体检**：启动目标 `.app`；切到 Clash Verge / FlClash 时核验 `REJECT` 防串规则；切回星云时跟踪等待 `utun4 (172.18.0.1)` + `172.18.0.2` DNS + 系统代理全 0 + 0 条 `en0` 直连，亮起绿灯。
