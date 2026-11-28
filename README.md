# `proxy(switch)` (`ProxySwitch.app`) + `pf-killswitch`

> macOS 原生 SwiftUI 代理互斥切换桌面端 & 菜单栏工具 + 内核级 `pf` 物理网卡防直连泄露兜底套件。

面向需要在 **Claude 专属固定节点（如星云加速器 `utun`）** 与 **其他日常代理（Clash Verge / FlClash / Shadowrocket 等）** 之间频繁切换的 macOS 用户，彻底杜绝多客户端同时抢 TUN、残留脏系统代理、后台进程偷连 Anthropic 导致的 IP 漂移或封号风险。

---

## 核心特性

1. **双形态原生客户端（桌面控制台 + 顶部菜单栏红绿灯）**
   - 原生 SwiftUI + AppKit 构建，轻量零运行时依赖。
   - 桌面主窗口（`960 × 680`）与顶部菜单栏实时状态弹窗同步展示 TUN 接口、DNS、系统代理（`scutil --proxy`）、三层防护规则和 Claude 进程状态。
2. **21+ 代理客户端识别与防误报机制**
   - 默认置顶核心代理（支持星标自由置顶），其余已装代理折叠并全程纳管监控。
   - 单独识别随系统自启的休眠 Helper（如 `clash-verge-service`、`PangeaDaemon` 等），并可忽略 `direct` 空转且 0 规则的 Antify，避免误报多代理冲突。
3. **安全互斥切换状态机 + Claude 门禁**
   - **Claude 安全门禁**：离开专属代理前若检测到 `claude` CLI、`Claude Desktop` 或 `Token Monitor` 仍在运行，强制弹窗拦截（并提醒关闭浏览器 `claude.ai` 标签页），支持一键优雅退出后再切。
   - **防抢 TUN / 脏代理保护**：通过 `NSRunningApplication.terminate()` 与 `scutil --nc stop` 优雅退出旧代理，轮询确认旧核心进程、TUN 与系统代理归零后才启动目标代理。
   - **演练模式（Dry-Run）**：开启后只模拟打印 4 步切换日志，不改动任何真实进程。
4. **`pf-killswitch` 内核级物理网卡兜底（`pf-killswitch/`）**
   - 在 macOS 原生防火墙 `/etc/pf.anchors/` 中阻止物理网卡（`en0`–`en8`）直连 Anthropic 官方 IP 段（`160.79.104.0/21`、`153.61.224.0/22`、`2607:6bc0::/48`），完全放行 `utun*` 隧道流量。
   - 通过系统级 `LaunchDaemon` 开机早于登录加载，封死加速器启动前或异常退出时的直连空窗。

---

## 目录结构

```text
proxy-switch/
├── Sources/                     # SwiftUI + AppKit 原生源码
│   ├── Models.swift             # 代理目录、状态模型与评估结果
│   ├── SystemProbe.swift        # 纯只读系统探测器与 SnapshotEvaluator
│   ├── SwitchEngine.swift       # 安全互斥切换状态机与 Dry-Run 模拟
│   ├── EgoTheme.swift           # 视觉主题与组件样式
│   ├── MainWindowView.swift     # 桌面控制台界面
│   ├── MenuBarPopoverView.swift # 顶部菜单栏弹窗界面
│   └── main.swift               # App 入口与 --dump-snapshot 只读输出
├── Tests/
│   └── ProxySwitchTests.swift   # 冲突检测、防误报与门禁/Dry-Run 单测
├── scripts/
│   ├── generate_icon.swift      # 生成 1024px 应用图标
│   ├── build.sh                 # 编译并 ad-hoc 签名 build/ProxySwitch.app
│   ├── run_tests.sh             # 编译并运行单元测试
│   └── install-to-applications.sh
├── pf-killswitch/               # macOS 原生 pf 防直连兜底套件与切换自检
│   ├── com.local.anthropic-killswitch
│   ├── anthropic-pf-load.sh
│   ├── com.local.anthropic-killswitch.plist
│   ├── install.sh
│   ├── status.sh
│   ├── uninstall.sh
│   └── check-switch.sh
└── docs/superpowers/specs/
    └── 2026-11-28-proxy-switch-design.md
```

---

## 快速使用（macOS 14+ / Apple Silicon）

### 1. 构建并安装 `ProxySwitch.app`

```bash
# 运行单元测试
bash scripts/run_tests.sh

# 编译与签名 build/ProxySwitch.app
bash scripts/build.sh

# 只读检查当前系统快照（不改任何状态）
build/ProxySwitch.app/Contents/MacOS/ProxySwitch --dump-snapshot

# 安装到 /Applications/ProxySwitch.app 并启动
bash scripts/install-to-applications.sh && open /Applications/ProxySwitch.app
```

### 2. 安装 `pf` 物理网卡兜底与切换自检

```bash
# 启用内核级物理网卡防直连 Anthropic 规则（需 sudo）
sudo bash pf-killswitch/install.sh

# 查看当前 pf 状态与拦截统计
sudo bash pf-killswitch/status.sh

# 一键无密码绿灯自检（切换前后跑一次）
bash pf-killswitch/check-switch.sh

# 需要彻底卸载回滚 pf 规则时
sudo bash pf-killswitch/uninstall.sh
```

---

## 安全边界说明

- `pf` 规则在内核层拦截发往 Anthropic 官方 API IP 段的物理网卡直连流量（可覆盖 Claude Code CLI 与后台 API 工具），不影响 VPN/TUN 隧道，也不影响日常关闭代理浏览国内网站。
- 由于 `claude.ai` 网页端与 Cloudflare 共享 CDN IP，无法仅凭单组 IP 在 `en0` 上封死；建议将 `claude.ai` 隔离到独立浏览器或 Profile，并在切换代理前彻底退出浏览器与后台额度监控工具，同时在 Clash Verge / FlClash 中为 Anthropic/Claude 域名配置永久 `REJECT` 规则。
