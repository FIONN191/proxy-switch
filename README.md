# `proxy(switch)` (`ProxySwitch.app`) + `pf-killswitch`

> macOS 原生 SwiftUI 代理互斥切换桌面端 & 菜单栏工具 + 内核级 `pf` 物理网卡防直连泄露兜底套件。

面向需要在 **Claude 专属固定节点（如星云加速器 `utun`）** 与 **其他日常代理（Clash Verge / FlClash / Shadowrocket 等）** 之间频繁切换的 macOS 用户，彻底杜绝多客户端同时抢 TUN、残留脏系统代理、后台进程偷连 Anthropic 导致的 IP 漂移或封号风险。

<p align="left">
  <a href="https://github.com/FIONN191/proxy-switch/releases/latest/download/ProxySwitch-arm64.dmg">
    <img src="https://img.shields.io/badge/Download_DMG-ProxySwitch_Latest_(Apple_Silicon)-0880F7?style=for-the-badge&logo=apple&logoColor=white&labelColor=152256" alt="Download ProxySwitch DMG" />
  </a>
  <a href="https://github.com/FIONN191/proxy-switch/releases/latest">
    <img src="https://img.shields.io/badge/Releases-Auto_Synced-204493?style=for-the-badge" alt="GitHub Releases" />
  </a>
  <a href="https://github.com/FIONN191/proxy-switch/actions/workflows/release-dmg.yml">
    <img src="https://github.com/FIONN191/proxy-switch/actions/workflows/release-dmg.yml/badge.svg" alt="Build and Sync DMG Release" />
  </a>
</p>

---

## 界面预览

![ProxySwitch 桌面控制台](docs/images/desktop-console.png)

<table>
  <tr>
    <td align="center" width="44%">
      <img src="docs/images/menubar-popover.png" alt="顶部菜单栏快捷弹窗" width="320" />
      <br />
      <sub><b>顶部菜单栏红绿灯弹窗</b>（一眼看状态，点击即互斥切换）</sub>
    </td>
    <td align="center" width="56%">
      <img src="docs/images/claude-safety-gate.png" alt="Claude 安全门禁拦截弹窗" width="430" />
      <br />
      <sub><b>Claude 安全门禁拦截</b>（切离专属代理前拦截未退出进程）</sub>
    </td>
  </tr>
</table>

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
5. **应用内自动检查更新与 SHA-256 校验一键原地升级**
   - 支持开启/关闭「启动及每 6 小时自动检查更新」，自动对比 GitHub Releases 最新发布的 `version.json`（版本号 + 提交 SHA + UTC 构建时间），有新版本时在顶部菜单栏显示 `↑` 徽标并在控制台弹窗提醒。
   - 点击「立即更新并重启」后自动下载 `ProxySwitch-arm64.dmg`、逐字节校验 SHA-256 与 `codesign` 签名完整性、清除隔离属性并原子替换当前 `.app` 后自动重启。
6. **星云开机自启 & 安全自动连接**
   - 一键写入用户级 `LaunchAgent`（`--login-launch`）实现随系统登录后自动拉起星云加速器，在授予 macOS「辅助功能」权限后自动唤醒主窗口并点击主连接按钮直到处于 `Connected` 状态；切回星云时亦可自动补点连接。
   - 内置多重防误触安全锁：若已检测到活跃 `utun* (172.18.0.1)` + `172.18.0.2`、正在连接（`astral-tun` 运行中）或存在其它代理冲突时自动跳过，绝不会在已连状态下误点成断开。
7. **Claude Desktop / Claude Code 实时状态 & 安全一键开关**
   - 桌面控制台与菜单栏弹窗实时显示 **Claude Desktop** 和 **Claude Code (`claude`)** 运行状态、PID 与会话数，支持一键 **开启 / 关闭 / 全部关闭**。
   - 开启保护：仅在「绿灯 · 星云护航中」下直接放行启动；处于其它代理或直连状态点击「开启」时会先弹窗防串 IP 拦截，支持一键切回星云或手动确认。

---

## 目录结构

```text
proxy-switch/
├── .github/workflows/
│   └── release-dmg.yml          # 自动测试、构建 DMG 与 version.json 并同步更新 latest Release
├── Sources/                     # SwiftUI + AppKit 原生源码
│   ├── Models.swift             # 代理目录、状态模型与评估结果
│   ├── SystemProbe.swift        # 纯只读系统探测器与 SnapshotEvaluator
│   ├── SwitchEngine.swift       # 安全互斥切换状态机与 Dry-Run 模拟
│   ├── UpdateManager.swift      # GitHub Releases version.json 检查与 SHA-256 原地自更新
│   ├── XingyunAutoStartManager.swift # 星云 LaunchAgent 开机自启与辅助功能安全自动连接
│   ├── EgoTheme.swift           # 视觉主题与组件样式
│   ├── MainWindowView.swift     # 桌面控制台界面
│   ├── MenuBarPopoverView.swift # 顶部菜单栏弹窗界面
│   └── main.swift               # App 入口与 --dump-snapshot / --render-screenshots
├── Tests/
│   └── ProxySwitchTests.swift   # 冲突检测、防误报与门禁/Dry-Run 单测
├── scripts/
│   ├── generate_icon.swift      # 生成 1024px 应用图标
│   ├── build.sh                 # 编译并 ad-hoc 签名 build/ProxySwitch.app
│   ├── build-dmg.sh             # 打包校验 ProxySwitch-arm64.dmg 与 SHA-256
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
├── shadowrocket/                # Shadowrocket 防串 IP 模块与配置
│   ├── block-claude-anthropic.sgmodule
│   └── global-proxy-block-claude.conf
└── docs/
    ├── images/                  # README 界面预览截图
    └── superpowers/specs/
        └── 2026-11-28-proxy-switch-design.md
```

---

## 快速使用（macOS 14+ / Apple Silicon）

### 方式 A：直接下载 DMG 安装（推荐，实时自动同步）

1. 点击上方或底部的 **Download DMG** 按钮下载最新 `ProxySwitch-arm64.dmg`。
2. 双击打开 DMG，将 `ProxySwitch.app` 拖入右侧 `Applications` 文件夹。
3. 因为应用使用本地 ad-hoc 签名（未经过 Apple 公证），首次启动若被系统拦截，请在终端运行一次放行命令即可：
   ```bash
   xattr -dr com.apple.quarantine /Applications/ProxySwitch.app && open /Applications/ProxySwitch.app
   ```

### 方式 B：从源码构建

```bash
# 运行单元测试
bash scripts/run_tests.sh

# 编译与签名 build/ProxySwitch.app
bash scripts/build.sh

# 打包 DMG 镜像与 SHA-256 校验文件
bash scripts/build-dmg.sh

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

### 3. Shadowrocket（小火箭）防串 IP 模块

> ⚠️ **关键前提**：Shadowrocket 首页的 **「全局路由」必须设为「配置 (Config)」**。如果设成「代理 (Proxy)」，小火箭会直接跳过所有分流规则！

- **推荐导入模块（`.sgmodule`，叠加在原有分流配置上，订阅自动更新也不会覆盖）**：
  ```text
  https://raw.githubusercontent.com/FIONN191/proxy-switch/main/shadowrocket/block-claude-anthropic.sgmodule
  ```
- **如需“除局域网外全走代理、唯独屏蔽 Claude”的替代配置（`.conf`）**：
  ```text
  https://raw.githubusercontent.com/FIONN191/proxy-switch/main/shadowrocket/global-proxy-block-claude.conf
  ```

导入方式：打开 Shadowrocket → 「配置」→ 「模块」（或右上角 `+`）→ 粘贴链接导入并启用，同时确认首页 **全局路由 = 配置**。

---

## 安全边界说明

- `pf` 规则在内核层拦截发往 Anthropic 官方 API IP 段的物理网卡直连流量（可覆盖 Claude Code CLI 与后台 API 工具），不影响 VPN/TUN 隧道，也不影响日常关闭代理浏览国内网站。
- 由于 `claude.ai` 网页端与 Cloudflare 共享 CDN IP，无法仅凭单组 IP 在 `en0` 上封死；建议将 `claude.ai` 隔离到独立浏览器或 Profile，并在切换代理前彻底退出浏览器与后台额度监控工具，同时在 Clash Verge / FlClash 中为 Anthropic/Claude 域名配置永久 `REJECT` 规则。

---

## 下载最新 DMG（自动同步）

每次推送代码到 `main` 分支或发布 `v*` 标签时，GitHub Actions（[release-dmg.yml](.github/workflows/release-dmg.yml)）会自动运行全部单元测试并重建最新 `ProxySwitch-arm64.dmg` 同步更新至 `latest` Release：

<p align="left">
  <a href="https://github.com/FIONN191/proxy-switch/releases/latest/download/ProxySwitch-arm64.dmg">
    <img src="https://img.shields.io/badge/Download_DMG-ProxySwitch_Latest_(Apple_Silicon)-0880F7?style=for-the-badge&logo=apple&logoColor=white&labelColor=152256" alt="Download Latest ProxySwitch DMG" />
  </a>
</p>
