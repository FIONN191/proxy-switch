import AppKit
import SwiftUI

struct MainWindowView: View {
    @ObservedObject var engine: SwitchEngine
    @ObservedObject var updater: UpdateManager
    @ObservedObject var xingyunAutoStart: XingyunAutoStartManager
    @State private var showAllApps = false

    private var pinnedStatuses: [RuntimeAppStatus] {
        engine.snapshot.appStatuses.filter { engine.pinnedIds.contains($0.profile.id) }
    }

    private var otherStatuses: [RuntimeAppStatus] {
        engine.snapshot.appStatuses.filter { !engine.pinnedIds.contains($0.profile.id) }
    }

    private var conflictApps: [RuntimeAppStatus] {
        engine.snapshot.appStatuses.filter { engine.snapshot.conflictAppIds.contains($0.profile.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            heroHeader
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    telemetryStrip
                    claudeControlBar
                    alertBanners
                    mainColumns
                }
                .padding(14)
            }
            .background(EgoTheme.pageBg)
        }
        .frame(minWidth: 920, minHeight: 700)
        .background(EgoTheme.pageBg)
        .preferredColorScheme(.light)
        .sheet(item: $engine.pendingGate) { gate in
            ClaudeSafetyGateSheet(
                gate: gate,
                onConfirm: { engine.confirmGateAndSwitch() },
                onCancel: { engine.cancelGate() }
            )
        }
        .sheet(item: $engine.pendingClaudeLaunchGuard) { prompt in
            ClaudeLaunchGuardSheet(
                prompt: prompt,
                hasXingyunInstalled: engine.installedApps.contains(where: { $0.id == "xingyun" }),
                onSwitchToXingyun: { engine.switchToXingyunFromLaunchGuard() },
                onConfirmLaunch: { engine.confirmForceLaunchClaude() },
                onCancel: { engine.cancelClaudeLaunchGuard() }
            )
        }
        .background(
            Color.clear
                .sheet(item: $updater.presentedUpdateSheet) { release in
                    UpdateAvailableSheet(
                        release: release,
                        localVersionLabel: updater.localVersionLabel,
                        state: updater.state,
                        dryRunMode: engine.dryRunMode,
                        onInstall: { updater.downloadAndInstall(dryRun: engine.dryRunMode) },
                        onOpenReleases: { updater.openReleasePage() },
                        onDismiss: { updater.dismissUpdateSheet() }
                    )
                }
        )
    }

    // MARK: - Hero Header (lite.ego.app deep navy to sky blue)

    private var heroHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("proxy")
                        .font(.system(size: 24, weight: .semibold))
                        .fontWidth(.expanded)
                        .foregroundColor(.white)
                    Text("(switch)")
                        .font(.system(size: 22, weight: .light))
                        .italic()
                        .foregroundColor(EgoTheme.blue1.opacity(0.92))
                }

                EgoStatusChip(
                    text: engine.snapshot.verdict.title,
                    color: EgoTheme.verdictColor(engine.snapshot.verdict),
                    filled: true
                )

                Spacer()

                Toggle(isOn: $engine.dryRunMode) {
                    Text("演练模式")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(EgoTheme.blue0)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("开启后点击切换只输出模拟步骤，不会退出或启动任何真实软件。")

                Button("立即体检") {
                    engine.refreshNow(forceNodeProbe: true)
                }
                .buttonStyle(EgoHeroInvertedPillStyle())
            }

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(engine.snapshot.headline)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                    Text(engine.snapshot.detailMessage)
                        .font(.system(size: 12))
                        .foregroundColor(EgoTheme.blue1.opacity(0.92))
                        .lineLimit(2)
                }
                Spacer()
                if engine.isSwitching {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text(engine.switchingStatusText)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(EgoTheme.blue0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 16)
        .background(
            ZStack {
                EgoTheme.heroGradient
                RadialGradient(
                    colors: [Color.white.opacity(0.16), Color.clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 360
                )
            }
        )
    }

    // MARK: - 4-Column Hairline Telemetry Strip

    private var telemetryStrip: some View {
        HStack(spacing: 0) {
            let activeUtunSummary: String = {
                if let tun = engine.snapshot.xingyunTunInterface {
                    return "\(tun.name) (\(tun.ipv4 ?? "172.18.0.1"))"
                }
                let active = engine.snapshot.activeIPv4UtunInterfaces
                if active.isEmpty {
                    return "无活跃代理 TUN"
                }
                return active.map { "\($0.name) (\($0.ipv4 ?? ""))" }.joined(separator: ", ")
            }()
            telemetryCell(
                title: "TUN / 虚拟网卡",
                value: activeUtunSummary,
                sub: "DNS: \(engine.snapshot.dnsServers.isEmpty ? "默认" : engine.snapshot.dnsServers.joined(separator: ", "))",
                dotColor: engine.snapshot.xingyunTunUp
                    ? EgoTheme.green
                    : ((!engine.snapshot.activeIPv4UtunInterfaces.isEmpty || engine.snapshot.activeAppId != nil) ? EgoTheme.blue5 : EgoTheme.text3)
            )
            dividerV
            telemetryCell(
                title: "系统代理（scutil）",
                value: engine.snapshot.systemProxy.summaryText,
                sub: engine.snapshot.dirtySystemProxyWithXingyun ? "警告：与星云互斥，建议清零" : "与当前模式匹配",
                dotColor: engine.snapshot.dirtySystemProxyWithXingyun ? EgoTheme.red : (engine.snapshot.systemProxy.anyEnabled ? EgoTheme.amber : EgoTheme.green)
            )
            dividerV
            let sr = engine.snapshot.protection.shadowrocket
            let cv = engine.snapshot.protection.clashVergeRuntime
            let srLabel = sr.isProtected ? "SR✓" : (sr.isDeferred ? "SR(按需)" : "SR(\(sr.routingMethod))")
            let cvLabel: String = {
                if cv.isGlobalMode { return "CV 全局(失效!)" }
                if cv.isSplitPinnedStrict { return "CV 分流(\(cv.liveClaudePinnedRuleCount)条)" }
                if cv.isReachable && cv.isBlockedStrict { return "CV 拦截(\(cv.liveRejectRuleCount)/10)" }
                return "CV \(engine.snapshot.protection.clashVergeRejectCount)/10"
            }()
            let cvHealthy = cv.isSplitPinnedStrict
                || (cv.isReachable ? cv.isBlockedStrict : engine.snapshot.protection.clashVergeRejectCount >= 10)
            telemetryCell(
                title: "三层防封护盾",
                value: engine.snapshot.protection.pfAnchorInstalled ? "pf 物理拦截 已装" : "pf 未安装",
                sub: "\(cvLabel) · Fl \(engine.snapshot.protection.flClashRejectCount)/10 · \(srLabel)",
                dotColor: (engine.snapshot.protection.pfAnchorInstalled && cvHealthy && engine.snapshot.protection.flClashRejectCount >= 10 && (sr.isProtected || sr.isDeferred))
                    ? EgoTheme.green : EgoTheme.amber
            )
            dividerV
            telemetryCell(
                title: "Claude 与直连检测",
                value: engine.snapshot.claudeProcessSummary,
                sub: engine.snapshot.directLeakCount > 0
                    ? "发现 \(engine.snapshot.directLeakCount) 条物理网卡直连！"
                    : "en0 无直连 Anthropic 残留",
                dotColor: engine.snapshot.directLeakCount > 0
                    ? EgoTheme.red
                    : (engine.snapshot.hasClaudeProcessRunning ? (engine.snapshot.verdict == .claudeSafe ? EgoTheme.green : EgoTheme.amber) : EgoTheme.text3)
            )
        }
        .background(EgoTheme.surface1)
        .clipShape(EgoTheme.cardShape(10))
        .overlay(
            EgoTheme.cardShape(10)
                .strokeBorder(EgoTheme.hairline, lineWidth: 1)
        )
    }

    private var claudeControlBar: some View {
        let isSafeEnv = engine.snapshot.verdict == .claudeSafe
        let desktopRunning = engine.snapshot.isClaudeDesktopRunning
        let codeRunning = engine.snapshot.isClaudeCodeRunning

        return HStack(spacing: 0) {
            HStack(spacing: 10) {
                if FileManager.default.fileExists(atPath: ClaudeTargetApp.claudeDesktop.desktopAppPath) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: ClaudeTargetApp.claudeDesktop.desktopAppPath))
                        .resizable()
                        .frame(width: 24, height: 24)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(EgoTheme.blue0)
                            .frame(width: 24, height: 24)
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(EgoTheme.blue5)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Claude Desktop")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(EgoTheme.text0)
                        EgoStatusChip(
                            text: desktopRunning ? "运行中" : "未运行",
                            color: desktopRunning ? (isSafeEnv ? EgoTheme.green : EgoTheme.red) : EgoTheme.text3
                        )
                    }
                    Text(
                        desktopRunning
                            ? "PID \(engine.snapshot.claudeDesktopPids.map(String.init).joined(separator: ",")) · \(isSafeEnv ? "星云护航中" : "非星云风险")"
                            : (isSafeEnv ? "星云安全就绪 · 可点击开启" : "开启前会先检查当前链路")
                    )
                    .font(.system(size: 10.5))
                    .foregroundColor(desktopRunning && !isSafeEnv ? EgoTheme.red : EgoTheme.text2)
                    .lineLimit(1)
                }

                Spacer()

                if desktopRunning {
                    Button("关闭") {
                        engine.requestToggleClaude(.claudeDesktop)
                    }
                    .buttonStyle(EgoOutlinePillButtonStyle(compact: true, danger: true))
                } else {
                    Button("开启") {
                        engine.requestToggleClaude(.claudeDesktop)
                    }
                    .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            dividerV

            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(codeRunning ? (isSafeEnv ? EgoTheme.green.opacity(0.14) : EgoTheme.red.opacity(0.14)) : EgoTheme.surface2)
                        .frame(width: 24, height: 24)
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(codeRunning ? (isSafeEnv ? EgoTheme.greenDark : EgoTheme.red) : EgoTheme.blue8)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Claude Code CLI")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(EgoTheme.text0)
                        EgoStatusChip(
                            text: codeRunning ? "运行中 (\(engine.snapshot.claudeCliPids.count))" : "未运行",
                            color: codeRunning ? (isSafeEnv ? EgoTheme.green : EgoTheme.red) : EgoTheme.text3
                        )
                    }
                    Text(
                        codeRunning
                            ? "CLI PID \(engine.snapshot.claudeCliPids.map(String.init).joined(separator: ",")) · \(isSafeEnv ? "星云护航中" : "非星云风险")"
                            : "点击将打开终端运行 claude CLI"
                    )
                    .font(.system(size: 10.5))
                    .foregroundColor(codeRunning && !isSafeEnv ? EgoTheme.red : EgoTheme.text2)
                    .lineLimit(1)
                }

                Spacer()

                if codeRunning {
                    Button("关闭") {
                        engine.requestToggleClaude(.claudeCode)
                    }
                    .buttonStyle(EgoOutlinePillButtonStyle(compact: true, danger: true))
                } else {
                    Button("开启") {
                        engine.requestToggleClaude(.claudeCode)
                    }
                    .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                }

                if engine.snapshot.hasClaudeProcessRunning {
                    Button("全关") {
                        engine.stopAllClaudeProcesses()
                    }
                    .buttonStyle(EgoOutlinePillButtonStyle(compact: true, danger: true))
                    .help("一键退出全部运行中的 Claude Desktop / Claude Code / Token Monitor")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .background(EgoTheme.surface1)
        .clipShape(EgoTheme.cardShape(10))
        .overlay(
            EgoTheme.cardShape(10)
                .strokeBorder(
                    (engine.snapshot.hasClaudeProcessRunning && !isSafeEnv) ? EgoTheme.red.opacity(0.42) : EgoTheme.hairline,
                    lineWidth: 1
                )
        )
    }

    private func telemetryCell(title: String, value: String, sub: String, dotColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle().fill(dotColor).frame(width: 6.5, height: 6.5)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(EgoTheme.text3)
            }
            Text(value)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(EgoTheme.text0)
                .lineLimit(1)
            Text(sub)
                .font(.system(size: 11))
                .foregroundColor(EgoTheme.text2)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var dividerV: some View {
        Rectangle()
            .fill(EgoTheme.hairline)
            .frame(width: 1)
            .padding(.vertical, 8)
    }

    // MARK: - Conflict / Dirty Proxy Alert Banners

    @ViewBuilder
    private var alertBanners: some View {
        if let release = updater.availableRelease, !updater.bannerDismissed {
            HStack(spacing: 12) {
                Circle().fill(EgoTheme.blue5).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text("发现新版本 v\(release.version) (\(release.buildCommit))")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(EgoTheme.text0)
                    Text("点击一键下载并自动校验 SHA-256 与签名，完成后原地替换并重启。")
                        .font(.system(size: 11.5))
                        .foregroundColor(EgoTheme.text2)
                }
                Spacer()
                Button("立即更新并重启") {
                    updater.downloadAndInstall(dryRun: engine.dryRunMode)
                }
                .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                .disabled(updater.isBusy)

                Button("稍后") {
                    updater.dismissAvailableBanner()
                }
                .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
            }
            .padding(12)
            .background(EgoTheme.blue5.opacity(0.08))
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.blue5.opacity(0.35), lineWidth: 1))
        } else if case .downloading(let progress, let label) = updater.state {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在下载 \(label)… \(Int((progress * 100).rounded()))%")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(EgoTheme.text0)
                    Spacer()
                }
                ProgressView(value: progress)
                    .tint(EgoTheme.blue5)
            }
            .padding(12)
            .background(EgoTheme.blue5.opacity(0.08))
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.blue5.opacity(0.35), lineWidth: 1))
        } else if case .installing(let label) = updater.state {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在校验 SHA-256 与代码签名并替换 \(label)…")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(EgoTheme.text0)
                    Text("校验通过后将自动退出并在 1 秒内重新启动新版本。")
                        .font(.system(size: 11.5))
                        .foregroundColor(EgoTheme.text2)
                }
                Spacer()
            }
            .padding(12)
            .background(EgoTheme.blue5.opacity(0.08))
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.blue5.opacity(0.35), lineWidth: 1))
        } else if case .error(let msg) = updater.state {
            HStack(spacing: 12) {
                Circle().fill(EgoTheme.amber).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text("更新未能完成")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(EgoTheme.text0)
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundColor(EgoTheme.text2)
                }
                Spacer()
                Button("重试检查") {
                    updater.checkForUpdates(manual: true)
                }
                .buttonStyle(EgoOutlinePillButtonStyle(compact: true))

                Button("打开 Releases") {
                    updater.openReleasePage()
                }
                .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
            }
            .padding(12)
            .background(EgoTheme.amber.opacity(0.10))
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.amber.opacity(0.45), lineWidth: 1))
        }

        if xingyunAutoStart.autoStartAndConnectEnabled && xingyunAutoStart.targetNeedsAccessibility {
            HStack(spacing: 12) {
                Circle().fill(EgoTheme.amber).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text("开机自动连接星云待重新授权「辅助功能」")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(EgoTheme.text0)
                    Text("每次应用内更新后签名变更，macOS 需要重新勾选权限：点右侧打开系统设置，先选中 ProxySwitch 点「-」移除再点「+」重新添加即可恢复开机自动连接。")
                        .font(.system(size: 11.5))
                        .foregroundColor(EgoTheme.text2)
                }
                Spacer()
                Button("打开辅助功能设置") {
                    xingyunAutoStart.requestAccessibilityPermission()
                }
                .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
            }
            .padding(12)
            .background(EgoTheme.amber.opacity(0.10))
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.amber.opacity(0.45), lineWidth: 1))
        }

        if !conflictApps.isEmpty {
            HStack(spacing: 12) {
                Circle().fill(EgoTheme.red).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text("检测到多个代理客户端正在运行：\(conflictApps.map { $0.profile.name }.joined(separator: "、"))")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(EgoTheme.text0)
                    Text("同时开启会争抢 utun 路由与 DNS。请选择下方要保留的目标代理点击「切换至此」，将自动优雅退出其余代理。")
                        .font(.system(size: 11.5))
                        .foregroundColor(EgoTheme.text2)
                }
                Spacer()
                if let xingyun = engine.installedApps.first(where: { $0.id == "xingyun" }) {
                    Button("仅保留星云") {
                        engine.requestSwitch(to: xingyun)
                    }
                    .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                }
            }
            .padding(12)
            .background(EgoTheme.red.opacity(0.08))
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.red.opacity(0.35), lineWidth: 1))
        }

        let nodeCheck = engine.snapshot.xingyunNodeCheck
        let nodeCheckApplies = (engine.snapshot.activeAppId == "xingyun")
            || (engine.snapshot.activeAppId == "clash-verge" && engine.snapshot.protection.clashVergeRuntime.isSplitPinnedStrict)
        if nodeCheckApplies && nodeCheck.blocksClaudeSafe && nodeCheck.verdict != .verifying {
            let isMismatch = (nodeCheck.verdict == .mismatch)
            let accent = isMismatch ? EgoTheme.red : EgoTheme.amber
            HStack(spacing: 12) {
                Circle().fill(accent).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        isMismatch
                            ? "星云当前节点不匹配已锁定的 Claude 专属节点"
                            : (nodeCheck.verdict == .unpinned ? "星云尚未锁定 Claude 专属节点" : "星云出口节点核验失败")
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(EgoTheme.text0)
                    Text(
                        nodeCheck.verdict == .unpinned
                            ? "为防止在星云中误切其他节点导致串 IP，请切到「澳洲-住宅 1」后点击右侧锁定当前出口。"
                            : "\(nodeCheck.reason)。切回专属节点并核验绿灯前，开启 Claude 将被自动拦截。"
                    )
                    .font(.system(size: 11.5))
                    .foregroundColor(EgoTheme.text2)
                }
                Spacer()
                if nodeCheck.verdict == .unpinned {
                    Button(engine.isPinningXingyunNode ? "探测中…" : "锁定当前节点") {
                        engine.pinCurrentXingyunNode()
                    }
                    .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                    .disabled(engine.isPinningXingyunNode)
                } else {
                    Button("立即复核") {
                        engine.refreshNow(forceNodeProbe: true)
                    }
                    .buttonStyle(EgoOutlinePillButtonStyle(compact: true, danger: isMismatch))
                }
            }
            .padding(12)
            .background(accent.opacity(0.09))
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(accent.opacity(0.40), lineWidth: 1))
        }

        if engine.pendingDirtyProxyFix || engine.snapshot.dirtySystemProxyWithXingyun {
            HStack(spacing: 12) {
                Circle().fill(EgoTheme.amber).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text("检测到残留系统代理：\(engine.snapshot.systemProxy.summaryText)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(EgoTheme.text0)
                    Text("这可能让浏览器或桌面端绕过星云 TUN，建议一键清零 Wi-Fi 系统代理。")
                        .font(.system(size: 11.5))
                        .foregroundColor(EgoTheme.text2)
                }
                Spacer()
                Button("一键清零系统代理") {
                    engine.fixDirtySystemProxy()
                }
                .buttonStyle(EgoOutlinePillButtonStyle(compact: true, danger: true))
            }
            .padding(12)
            .background(EgoTheme.amber.opacity(0.10))
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.amber.opacity(0.45), lineWidth: 1))
        }
    }

    // MARK: - Main 2-Column Workspace

    private var mainColumns: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                pinnedSection
                allInstalledSection
                xingyunAutoStartSection
                autoUpdateSection
            }
            .frame(maxWidth: .infinity)

            rightRail
                .frame(width: 285)
        }
    }

    private var pinnedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("置顶核心代理")
                    .font(.system(size: 18, weight: .semibold))
                    .fontWidth(.expanded)
                    .foregroundColor(EgoTheme.blue8)
                Spacer()
                Button("全部断开（纯直连）") {
                    engine.requestSwitch(to: nil)
                }
                .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                .disabled(engine.isSwitching)
            }

            VStack(spacing: 0) {
                ForEach(Array(pinnedStatuses.enumerated()), id: \.element.id) { idx, status in
                    if idx > 0 {
                        Divider().background(EgoTheme.hairline)
                    }
                    ProxyRowView(
                        status: status,
                        isPinned: true,
                        ignoreIdleAntify: engine.ignoreIdleAntify,
                        shadowrocket: engine.snapshot.protection.shadowrocket,
                        clashVergeRuntime: engine.snapshot.protection.clashVergeRuntime,
                        isSwitching: engine.isSwitching,
                        onSwitch: { engine.requestSwitch(to: status.profile) },
                        onTogglePin: { engine.togglePin(status.profile.id) }
                    )
                }
            }
            .background(EgoTheme.surface1)
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.hairline, lineWidth: 1))
        }
    }

    private var allInstalledSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showAllApps.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text("全部已装代理（防冲突监控 · \(otherStatuses.count) 个）")
                        .font(.system(size: 14, weight: .semibold))
                        .fontWidth(.expanded)
                        .foregroundColor(EgoTheme.blue8)
                    Image(systemName: showAllApps ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(EgoTheme.blue8)
                    Spacer()
                    let runningOthers = otherStatuses.filter { $0.isEffectiveActive(ignoreIdleAntify: engine.ignoreIdleAntify) }.count
                    if runningOthers > 0 {
                        EgoStatusChip(text: "\(runningOthers) 个运行中", color: EgoTheme.amber)
                    } else if engine.antifyIsIdleSummary {
                        EgoStatusChip(text: "Antify 空转已忽略", color: EgoTheme.text3)
                    } else {
                        Text("全部静默")
                            .font(.system(size: 11))
                            .foregroundColor(EgoTheme.text3)
                    }
                }
            }
            .buttonStyle(.plain)

            if showAllApps {
                VStack(spacing: 0) {
                    ForEach(Array(otherStatuses.enumerated()), id: \.element.id) { idx, status in
                        if idx > 0 {
                            Divider().background(EgoTheme.hairline)
                        }
                        ProxyRowView(
                            status: status,
                            isPinned: false,
                            ignoreIdleAntify: engine.ignoreIdleAntify,
                            shadowrocket: engine.snapshot.protection.shadowrocket,
                            clashVergeRuntime: engine.snapshot.protection.clashVergeRuntime,
                            isSwitching: engine.isSwitching,
                            onSwitch: { engine.requestSwitch(to: status.profile) },
                            onTogglePin: { engine.togglePin(status.profile.id) }
                        )
                    }
                }
                .background(EgoTheme.surface2)
                .clipShape(EgoTheme.cardShape(10))
                .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.hairline, lineWidth: 1))
            }
        }
    }

    private var xingyunAutoStartSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("专属节点锁定 & 开机自启")
                    .font(.system(size: 14, weight: .semibold))
                    .fontWidth(.expanded)
                    .foregroundColor(EgoTheme.blue8)
                Spacer()
                let badgeText: String = {
                    if xingyunAutoStart.autoStartAndConnectEnabled && !xingyunAutoStart.targetAppInstalled {
                        return "目标软件未找到"
                    }
                    if xingyunAutoStart.targetNeedsAccessibility {
                        return "待授权辅助功能"
                    }
                    if xingyunAutoStart.autoStartAndConnectEnabled {
                        if !xingyunAutoStart.launchAgentInstalled {
                            return "自启待修复"
                        }
                        return xingyunAutoStart.selectedTarget.isXingyun
                            ? "LaunchAgent 已装 · 已授权"
                            : "LaunchAgent 已装 · \(xingyunAutoStart.selectedTarget.name)"
                    }
                    return "未开启开机自启"
                }()
                HStack(spacing: 8) {
                    Button("自启日志") {
                        xingyunAutoStart.openAutostartLog()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(EgoTheme.blue5)
                    .help("打开 ~/Library/Logs/ProxySwitch-autostart.log 查看开机自启记录")

                    Text(badgeText)
                        .font(.system(size: 10.5))
                        .foregroundColor(
                            (xingyunAutoStart.targetNeedsAccessibility || (xingyunAutoStart.autoStartAndConnectEnabled && !xingyunAutoStart.targetAppInstalled))
                                ? EgoTheme.amber
                                : (xingyunAutoStart.autoStartAndConnectEnabled && xingyunAutoStart.launchAgentInstalled ? EgoTheme.greenDark : EgoTheme.text3)
                        )
                        .lineLimit(1)
                }
            }

            let statusColor: Color = {
                if xingyunAutoStart.isConnecting { return EgoTheme.blue5 }
                if !xingyunAutoStart.targetAppInstalled || xingyunAutoStart.targetNeedsAccessibility { return EgoTheme.amber }
                if xingyunAutoStart.autoStartAndConnectEnabled && xingyunAutoStart.launchAgentInstalled {
                    return EgoTheme.greenDark
                }
                return EgoTheme.text2
            }()

            let nodeCheck = engine.snapshot.xingyunNodeCheck
            let pinnedNode = nodeCheck.pinnedNode ?? XingyunNodeMonitor.shared.pinnedNode
            let nodeLineColor: Color = {
                if !engine.enforceXingyunNodeLock { return EgoTheme.text3 }
                switch nodeCheck.verdict {
                case .matched: return EgoTheme.greenDark
                case .mismatch: return EgoTheme.red
                case .unpinned, .probeFailed: return EgoTheme.amber
                case .verifying: return EgoTheme.blue5
                case .notApplicable: return pinnedNode == nil ? EgoTheme.amber : EgoTheme.text2
                }
            }()
            let nodeLineText: String = {
                if !engine.enforceXingyunNodeLock {
                    return "节点严格校验已关闭（不推荐：星云切任意节点都会亮绿灯）"
                }
                if let pinned = pinnedNode {
                    switch nodeCheck.verdict {
                    case .matched:
                        return "已命中：\(pinned.shortSummary)"
                    case .mismatch:
                        return "不匹配：\(nodeCheck.reason)"
                    case .verifying:
                        return "正在核验出口… 锁定：\(pinned.shortSummary)"
                    case .probeFailed:
                        return "核验失败：\(nodeCheck.reason)"
                    case .unpinned, .notApplicable:
                        return "已锁定专属节点：\(pinned.shortSummary)"
                    }
                }
                return "未锁定：请在星云切到「澳洲-住宅 1」连接后点右侧「锁定当前节点」"
            }()

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle(isOn: $engine.enforceXingyunNodeLock) {
                            Text("仅允许已锁定的星云节点亮绿灯（切到其他节点自动告警并拦截 Claude）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(EgoTheme.text1)
                        }
                        .toggleStyle(.checkbox)

                        Text(nodeLineText)
                            .font(.system(size: 11))
                            .foregroundColor(nodeLineColor)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        let canPinNow = (engine.snapshot.activeAppId == "xingyun")
                            || (engine.snapshot.activeAppId == "clash-verge" && engine.snapshot.protection.clashVergeRuntime.isSplitPinnedStrict)
                        if pinnedNode == nil && canPinNow {
                            Button(engine.isPinningXingyunNode ? "探测中…" : "锁定当前节点") {
                                engine.pinCurrentXingyunNode()
                            }
                            .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                            .disabled(engine.isPinningXingyunNode)
                        } else {
                            Button(engine.isPinningXingyunNode ? "探测中…" : (pinnedNode == nil ? "锁定当前节点" : "重锁当前")) {
                                engine.pinCurrentXingyunNode()
                            }
                            .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                            .disabled(engine.isPinningXingyunNode)
                        }

                        if canPinNow {
                            Button("复核") {
                                engine.refreshNow(forceNodeProbe: true)
                            }
                            .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                        }
                    }
                }

                Divider().background(EgoTheme.hairline)

                let availableTargets = XingyunAutoConnectEvaluator.availableTargets(
                    installedApps: engine.installedApps,
                    selected: xingyunAutoStart.selectedTarget
                )

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Toggle(isOn: $xingyunAutoStart.autoStartAndConnectEnabled) {
                                Text("开机自动启动")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(EgoTheme.text1)
                            }
                            .toggleStyle(.checkbox)

                            Menu {
                                ForEach(availableTargets) { target in
                                    Button {
                                        xingyunAutoStart.selectTarget(target)
                                    } label: {
                                        if target.id == xingyunAutoStart.selectedTarget.id && target.appPath == xingyunAutoStart.selectedTarget.appPath {
                                            Label(target.name, systemImage: "checkmark")
                                        } else {
                                            Text(target.name)
                                        }
                                    }
                                }
                                Divider()
                                Button("选择其他代理软件…") {
                                    xingyunAutoStart.chooseCustomTargetApp()
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(xingyunAutoStart.selectedTarget.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(EgoTheme.blue8)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundColor(EgoTheme.blue8)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(EgoTheme.blue0)
                                .clipShape(Capsule(style: .circular))
                                .overlay(Capsule(style: .circular).strokeBorder(EgoTheme.blue8.opacity(0.32), lineWidth: 1))
                            }
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("选择登录后自动启动的代理软件（支持已识别代理或手动选取其他 .app）")
                        }

                        Text(xingyunAutoStart.statusDetail)
                            .font(.system(size: 11))
                            .foregroundColor(statusColor)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        if xingyunAutoStart.targetNeedsAccessibility {
                            Button("授权辅助功能") {
                                xingyunAutoStart.requestAccessibilityPermission()
                            }
                            .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                        }

                        let actionTitle: String = {
                            if xingyunAutoStart.selectedTarget.isXingyun {
                                return xingyunAutoStart.isConnecting ? "连接中…" : "立即自动连接"
                            }
                            return xingyunAutoStart.isConnecting ? "启动中…" : "立即启动"
                        }()

                        Button(actionTitle) {
                            let ignoreIdle = engine.ignoreIdleAntify
                            let dryRun = engine.dryRunMode
                            xingyunAutoStart.performAutoConnect(
                                trigger: xingyunAutoStart.selectedTarget.isXingyun ? "手动连接" : "手动启动",
                                dryRun: dryRun,
                                waitForNetwork: false,
                                snapshotProvider: {
                                    SystemProbe.collect(installedApps: ProxyCatalog.installedApps(), ignoreIdleAntify: ignoreIdle)
                                }
                            )
                        }
                        .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                        .disabled(xingyunAutoStart.isConnecting)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(EgoTheme.surface1)
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.hairline, lineWidth: 1))
        }
    }

    private var autoUpdateSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("软件自动更新")
                    .font(.system(size: 14, weight: .semibold))
                    .fontWidth(.expanded)
                    .foregroundColor(EgoTheme.blue8)
                Spacer()
                Text(updater.localVersionLabel)
                    .font(.system(size: 11))
                    .foregroundColor(EgoTheme.text3)
                    .lineLimit(1)
            }

            let statusColor: Color = {
                switch updater.state {
                case .available, .downloading, .installing:
                    return EgoTheme.blue5
                case .upToDate:
                    return EgoTheme.greenDark
                case .error:
                    return EgoTheme.red
                case .idle, .checking:
                    return EgoTheme.text2
                }
            }()

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: $updater.autoCheckEnabled) {
                            Text("启动、激活窗口及每 15 分钟自动检查更新并弹出更新卡片")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(EgoTheme.text1)
                        }
                        .toggleStyle(.checkbox)

                        Text(updater.statusSummaryText)
                            .font(.system(size: 11))
                            .foregroundColor(statusColor)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        if updater.availableRelease != nil {
                            Button("查看更新卡片") {
                                updater.presentUpdateSheetIfAvailable()
                            }
                            .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                            .disabled(updater.isBusy)

                            Button("更新说明") {
                                updater.openReleasePage()
                            }
                            .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                        } else {
                            Button("检查更新") {
                                updater.checkForUpdates(manual: true)
                            }
                            .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                            .disabled(updater.isBusy)

                            Button("Releases") {
                                updater.openReleasePage()
                            }
                            .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                        }
                    }
                }

                if case .downloading(let progress, _) = updater.state {
                    ProgressView(value: progress)
                        .tint(EgoTheme.blue5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(EgoTheme.surface1)
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.hairline, lineWidth: 1))
        }
    }

    // MARK: - Right Rail (Helpers, Quick Tools & Audit Timeline)

    private var rightRail: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("切换守则 & 快捷工具")
                    .font(.system(size: 14, weight: .semibold))
                    .fontWidth(.expanded)
                    .foregroundColor(EgoTheme.blue8)

                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $engine.ignoreIdleAntify) {
                        Text("忽略空转的 Antify（direct 且 0 规则）")
                            .font(.system(size: 11.5))
                            .foregroundColor(EgoTheme.text1)
                    }
                    .toggleStyle(.checkbox)

                    Divider().background(EgoTheme.hairline)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("随系统常驻的休眠 Helper（不抢 TUN）")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(EgoTheme.text3)
                        if engine.snapshot.dormantHelpers.isEmpty {
                            Text("当前无常驻 Helper")
                                .font(.system(size: 11))
                                .foregroundColor(EgoTheme.text3)
                        } else {
                            ForEach(engine.snapshot.dormantHelpers) { helper in
                                HStack {
                                    Circle().fill(EgoTheme.text4).frame(width: 5, height: 5)
                                    Text(helper.ownerAppName)
                                        .font(.system(size: 11))
                                        .foregroundColor(EgoTheme.text2)
                                    Spacer()
                                    Text("PID \(helper.pids.map(String.init).joined(separator: ","))")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(EgoTheme.text3)
                                }
                            }
                        }
                    }

                    Divider().background(EgoTheme.hairline)

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: $engine.autoConfigureShadowrocketSplit) {
                            Text("切小火箭自动设「国内外分流 + 防Claude」")
                                .font(.system(size: 11.5))
                                .foregroundColor(EgoTheme.text1)
                        }
                        .toggleStyle(.checkbox)

                        let sr = engine.snapshot.protection.shadowrocket
                        if sr.isDeferred {
                            Text("小火箭：未运行（按需核验，启动零隐私弹窗）")
                                .font(.system(size: 10.5))
                                .foregroundColor(EgoTheme.text3)
                        } else {
                            Text("小火箭：路由 \(sr.routingMethod) · 模块 \(sr.claudeModuleRejectCount)/8")
                                .font(.system(size: 10.5))
                                .foregroundColor(sr.isProtected ? EgoTheme.greenDark : EgoTheme.amber)
                        }

                        HStack(spacing: 8) {
                            Button("预设小火箭分流") {
                                engine.prepareShadowrocketOffline()
                            }
                            .buttonStyle(EgoOutlinePillButtonStyle(compact: true))

                            Button("激活模块") {
                                engine.activateShadowrocketInApp()
                            }
                            .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                        }
                    }

                    Divider().background(EgoTheme.hairline)

                    HStack(spacing: 6) {
                        let tmSafe = !engine.snapshot.tokenMonitorClaudePollingEnabled
                        Circle()
                            .fill(tmSafe ? EgoTheme.green : EgoTheme.amber)
                            .frame(width: 6, height: 6)
                        Text(tmSafe ? "Token Monitor：已禁 Claude" : "Token Monitor 含 Claude")
                            .font(.system(size: 10.5))
                            .foregroundColor(tmSafe ? EgoTheme.text2 : EgoTheme.amber)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if !tmSafe {
                            Button("禁 Claude") {
                                engine.disableTokenMonitorClaudePolling()
                            }
                            .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                        }
                    }

                    Divider().background(EgoTheme.hairline)

                    HStack(spacing: 8) {
                        Button("pf 兜底目录") {
                            let fm = FileManager.default
                            let home = fm.homeDirectoryForCurrentUser
                            let candidates = [
                                Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("pf-killswitch"),
                                home.appendingPathComponent(".gemini/antigravity/scratch/anthropic-pf-killswitch"),
                                URL(fileURLWithPath: "/etc/pf.anchors"),
                            ]
                            let target = candidates.first(where: { fm.fileExists(atPath: $0.path) }) ?? URL(fileURLWithPath: "/etc/pf.anchors")
                            NSWorkspace.shared.open(target)
                        }
                        .buttonStyle(EgoOutlinePillButtonStyle(compact: true))

                        Button("清零代理") {
                            engine.fixDirtySystemProxy()
                        }
                        .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                    }
                }
                .padding(12)
                .background(EgoTheme.surface1)
                .clipShape(EgoTheme.cardShape(10))
                .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.hairline, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("切换审计日志")
                    .font(.system(size: 14, weight: .semibold))
                    .fontWidth(.expanded)
                    .foregroundColor(EgoTheme.blue8)

                VStack(alignment: .leading, spacing: 0) {
                    if engine.logs.isEmpty {
                        Text("暂无操作记录")
                            .font(.system(size: 11.5))
                            .foregroundColor(EgoTheme.text3)
                            .padding(12)
                    } else {
                        ForEach(Array(engine.logs.prefix(12).enumerated()), id: \.element.id) { idx, entry in
                            if idx > 0 {
                                Divider().background(EgoTheme.hairline)
                            }
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(logColor(entry.level))
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 5)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.message)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(EgoTheme.text1)
                                    Text(Self.timeFmt.string(from: entry.time))
                                        .font(.system(size: 10))
                                        .foregroundColor(EgoTheme.text3)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                        }
                    }
                }
                .background(EgoTheme.surface1)
                .clipShape(EgoTheme.cardShape(10))
                .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.hairline, lineWidth: 1))
            }
        }
    }

    private func logColor(_ level: SwitchLogEntry.Level) -> Color {
        switch level {
        case .info: return EgoTheme.blue5
        case .ok: return EgoTheme.green
        case .warn: return EgoTheme.amber
        case .error: return EgoTheme.red
        }
    }

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

private extension SwitchEngine {
    var antifyIsIdleSummary: Bool {
        snapshot.antifyIsIdle && ignoreIdleAntify
    }
}

struct ProxyRowView: View {
    let status: RuntimeAppStatus
    let isPinned: Bool
    let ignoreIdleAntify: Bool
    let shadowrocket: ShadowrocketStatus
    var clashVergeRuntime: ClashVergeRuntimeStatus = .empty
    let isSwitching: Bool
    let onSwitch: () -> Void
    let onTogglePin: () -> Void

    private var isEffectiveActive: Bool {
        status.isEffectiveActive(ignoreIdleAntify: ignoreIdleAntify)
    }

    private var roleBadgeText: String {
        if status.profile.id == "clash-verge" {
            if clashVergeRuntime.isGlobalMode { return "全局模式 · 规则已跳过" }
            if clashVergeRuntime.isSplitPinnedStrict { return "分流：Claude 锁澳洲住宅1" }
        }
        if status.profile.id == "shadowrocket" {
            return shadowrocket.isProtected ? "国内外分流 · 已屏蔽 Claude" : "需配分流 / 防Claude模块"
        }
        return status.profile.role.rawValue
    }

    private var roleColor: Color {
        if status.profile.id == "clash-verge" {
            if clashVergeRuntime.isGlobalMode { return EgoTheme.red }
            if clashVergeRuntime.isSplitPinnedStrict { return EgoTheme.green }
        }
        if status.profile.id == "shadowrocket" {
            return shadowrocket.isProtected ? EgoTheme.blue5 : EgoTheme.amber
        }
        switch status.profile.role {
        case .claudeDedicated: return EgoTheme.green
        case .generalBlocked: return EgoTheme.blue5
        case .general: return EgoTheme.amber
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if isEffectiveActive {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(status.profile.id == "xingyun" ? EgoTheme.green : EgoTheme.blue5)
                    .frame(width: 3.5, height: 34)
            }

            Image(nsImage: NSWorkspace.shared.icon(forFile: status.profile.appPath))
                .resizable()
                .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(status.profile.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(EgoTheme.text0)

                    EgoStatusChip(text: roleBadgeText, color: roleColor)

                    if status.profile.id == "antify" && status.isIdleDirect && status.isRunningAny {
                        EgoStatusChip(text: "空转未接管", color: EgoTheme.text3)
                    } else if isEffectiveActive {
                        EgoStatusChip(text: "运行中", color: EgoTheme.green)
                    }
                }

                Text(statusDetailLine)
                    .font(.system(size: 11))
                    .foregroundColor(EgoTheme.text2)
                    .lineLimit(1)
            }

            Spacer()

            if status.profile.id != "xingyun" {
                Button {
                    onTogglePin()
                } label: {
                    Image(systemName: isPinned ? "star.fill" : "star")
                        .font(.system(size: 12))
                        .foregroundColor(isPinned ? EgoTheme.blue5 : EgoTheme.text3)
                }
                .buttonStyle(.plain)
                .help(isPinned ? "从置顶区移除" : "置顶到核心列表")
            }

            if isEffectiveActive {
                Button("重新体检") {
                    onSwitch()
                }
                .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                .disabled(isSwitching)
            } else {
                Button("切换至此") {
                    onSwitch()
                }
                .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                .disabled(isSwitching)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isEffectiveActive ? EgoTheme.activeTint.opacity(0.65) : Color.clear)
    }

    private var statusDetailLine: String {
        var parts: [String] = []
        if !status.guiPids.isEmpty {
            parts.append("GUI PID \(status.guiPids.map(String.init).joined(separator: ","))")
        }
        if !status.corePids.isEmpty {
            parts.append("内核 PID \(status.corePids.map(String.init).joined(separator: ","))")
        }
        if status.vpnConnected {
            parts.append("macOS VPN 已连接")
        }
        if status.profile.id == "clash-verge" && clashVergeRuntime.isReachable {
            if clashVergeRuntime.isGlobalMode {
                parts.append("mode=global (请切回 rule)")
            } else if clashVergeRuntime.isSplitPinnedStrict {
                parts.append("rule · \(clashVergeRuntime.liveClaudePinnedRuleCount)条分流 · TUN:\(clashVergeRuntime.tunEnabled ? "开" : "关")")
            } else if clashVergeRuntime.isBlockedStrict {
                parts.append("rule · REJECT \(clashVergeRuntime.liveRejectRuleCount)")
            }
        }
        if status.profile.id == "shadowrocket" {
            if shadowrocket.isDeferred && parts.isEmpty {
                return "未运行 · 切入或点「预设小火箭分流」时按需核验"
            }
            let srSummary = shadowrocket.isDeferred
                ? "路由: 按需核验"
                : "路由: \(shadowrocket.routingMethod) · 模块: \(shadowrocket.claudeModuleRejectCount)/8"
            if parts.isEmpty {
                return srSummary + (shadowrocket.currentRuleFile.isEmpty ? "" : " · \(shadowrocket.currentRuleFile)")
            }
            parts.append(srSummary)
            return parts.joined(separator: " · ")
        }
        if parts.isEmpty {
            return status.profile.tunHint.map { "待命（接管 \($0)）" } ?? "未运行"
        }
        return parts.joined(separator: " · ")
    }
}

struct ClaudeSafetyGateSheet: View {
    let gate: ClaudeGatePrompt
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Circle()
                    .fill(EgoTheme.red)
                    .frame(width: 10, height: 10)
                Text("Claude 安全门禁拦截")
                    .font(.system(size: 18, weight: .semibold))
                    .fontWidth(.expanded)
                    .foregroundColor(EgoTheme.blue8)
            }

            Text("你正准备切换到「\(gate.targetDisplayName)」，但后台仍有以下会向 Anthropic 发请求的进程处于运行状态：")
                .font(.system(size: 12.5))
                .foregroundColor(EgoTheme.text1)

            VStack(alignment: .leading, spacing: 6) {
                if !gate.tokenMonitorPids.isEmpty {
                    gateRow("Token Monitor（后台每 5 分钟轮询额度）", pids: gate.tokenMonitorPids)
                }
                if !gate.claudeDesktopPids.isEmpty {
                    gateRow("Claude Desktop 桌面端", pids: gate.claudeDesktopPids)
                }
                if !gate.claudeCliPids.isEmpty {
                    gateRow("claude Code CLI 终端会话", pids: gate.claudeCliPids)
                }
            }
            .padding(12)
            .background(EgoTheme.surface2)
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.hairline, lineWidth: 1))

            Text("另外：如果你日常 Chrome 里开着 claude.ai 标签页，也请顺手关闭该标签页（如有依赖当前出口 IP 的浏览器扩展，切走代理后也会同步刷新环境状态）。")
                .font(.system(size: 11.5))
                .foregroundColor(EgoTheme.text2)

            HStack {
                Button("取消，保留星云") {
                    onCancel()
                }
                .buttonStyle(EgoOutlinePillButtonStyle())
                Spacer()
                Button("安全退出以上进程并切换") {
                    onConfirm()
                }
                .buttonStyle(EgoPrimaryPillButtonStyle())
            }
        }
        .padding(20)
        .frame(width: 470)
        .background(EgoTheme.surface1)
    }

    private func gateRow(_ label: String, pids: [Int32]) -> some View {
        HStack {
            Circle().fill(EgoTheme.amber).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(EgoTheme.text0)
            Spacer()
            Text("PID \(pids.map(String.init).joined(separator: ", "))")
                .font(.system(size: 11))
                .foregroundColor(EgoTheme.text3)
        }
    }
}

struct ClaudeLaunchGuardSheet: View {
    let prompt: ClaudeLaunchGuardPrompt
    let hasXingyunInstalled: Bool
    let onSwitchToXingyun: () -> Void
    let onConfirmLaunch: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Circle()
                    .fill(EgoTheme.red)
                    .frame(width: 10, height: 10)
                Text("启动 \(prompt.target.displayName) 前安全确认")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(EgoTheme.text0)
            }

            Text("当前链路处于「\(prompt.currentVerdict.title)」（\(prompt.currentHeadline)），未受星云专属固定节点保护。")
                .font(.system(size: 12.5))
                .foregroundColor(EgoTheme.text1)

            Text("在非专属固定 IP 环境下启动 \(prompt.target.displayName)，可能导致账号出口 IP 漂移或触发异常风控；建议先切回星云加速器后再开启。")
                .font(.system(size: 12))
                .foregroundColor(EgoTheme.text2)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(EgoTheme.surface2)
                .clipShape(EgoTheme.cardShape(10))
                .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.hairline, lineWidth: 1))

            HStack(spacing: 8) {
                Button("取消") {
                    onCancel()
                }
                .buttonStyle(EgoOutlinePillButtonStyle())

                Spacer()

                if hasXingyunInstalled {
                    Button("先切回星云") {
                        onSwitchToXingyun()
                    }
                    .buttonStyle(EgoPrimaryPillButtonStyle())
                }

                Button("仍强制启动") {
                    onConfirmLaunch()
                }
                .buttonStyle(EgoOutlinePillButtonStyle(danger: true))
            }
        }
        .padding(20)
        .frame(width: 470)
        .background(EgoTheme.surface1)
    }
}

struct UpdateAvailableSheet: View {
    let release: RemoteReleaseInfo
    let localVersionLabel: String
    let state: UpdateState
    let dryRunMode: Bool
    let onInstall: () -> Void
    let onOpenReleases: () -> Void
    let onDismiss: () -> Void

    private var isInstallingOrDownloading: Bool {
        switch state {
        case .downloading, .installing:
            return true
        default:
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 42, height: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("发现 ProxySwitch 新版本")
                            .font(.system(size: 17, weight: .semibold))
                            .fontWidth(.expanded)
                            .foregroundColor(EgoTheme.blue8)
                        EgoStatusChip(text: "v\(release.version) (\(release.buildCommit))", color: EgoTheme.blue5)
                    }
                    Text("当前版本 \(localVersionLabel) -> 最新版本 v\(release.version) (\(release.buildCommit))")
                        .font(.system(size: 11.5))
                        .foregroundColor(EgoTheme.text2)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("本次更新内容")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(EgoTheme.text2)
                Text((release.notes?.isEmpty == false) ? release.notes! : "包含最新功能改进与安全规则优化。")
                    .font(.system(size: 12.5))
                    .foregroundColor(EgoTheme.text0)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().background(EgoTheme.hairline)

                HStack {
                    Text("构建时间：\(release.buildTime)")
                        .font(.system(size: 10.5))
                        .foregroundColor(EgoTheme.text3)
                    Spacer()
                    Text("SHA-256：\(String(release.dmgSha256.prefix(12)))...")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(EgoTheme.text3)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(EgoTheme.surface2)
            .clipShape(EgoTheme.cardShape(10))
            .overlay(EgoTheme.cardShape(10).strokeBorder(EgoTheme.hairline, lineWidth: 1))

            if case .downloading(let progress, let label) = state {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在下载 \(label)… \(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(EgoTheme.blue8)
                        Spacer()
                    }
                    ProgressView(value: progress)
                        .tint(EgoTheme.blue5)
                }
            } else if case .installing(let label) = state {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在校验 SHA-256 与签名并原地替换 \(label)，完成后将自动重启…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(EgoTheme.blue8)
                }
            } else if case .error(let msg) = state {
                Text("更新失败：\(msg)")
                    .font(.system(size: 11.5))
                    .foregroundColor(EgoTheme.red)
            } else {
                Text(dryRunMode
                     ? "当前处于演练模式：点击更新只会打印模拟日志，不会覆盖本地应用。"
                     : "点击「立即更新并重启」将自动下载 DMG、校验 SHA-256 与代码签名并原地替换重启。")
                    .font(.system(size: 11.5))
                    .foregroundColor(EgoTheme.text2)
            }

            HStack(spacing: 8) {
                Button("稍后提醒") {
                    onDismiss()
                }
                .buttonStyle(EgoOutlinePillButtonStyle())
                .disabled(isInstallingOrDownloading)

                Button("查看 Releases") {
                    onOpenReleases()
                }
                .buttonStyle(EgoOutlinePillButtonStyle())

                Spacer()

                Button(isInstallingOrDownloading ? "更新中…" : "立即更新并重启") {
                    onInstall()
                }
                .buttonStyle(EgoPrimaryPillButtonStyle())
                .disabled(isInstallingOrDownloading)
            }
        }
        .padding(20)
        .frame(width: 470)
        .background(EgoTheme.surface1)
    }
}
