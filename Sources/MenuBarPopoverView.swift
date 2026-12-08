import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var engine: SwitchEngine
    @ObservedObject var updater: UpdateManager
    let onOpenMainWindow: () -> Void
    let onQuitApp: () -> Void

    private var pinnedStatuses: [RuntimeAppStatus] {
        engine.snapshot.appStatuses.filter { engine.pinnedIds.contains($0.profile.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Compact navy-blue hero header
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("proxy")
                            .font(.system(size: 15, weight: .semibold))
                            .fontWidth(.expanded)
                            .foregroundColor(.white)
                        Text("(switch)")
                            .font(.system(size: 14, weight: .light))
                            .italic()
                            .foregroundColor(EgoTheme.blue1)
                    }
                    Spacer()
                    EgoStatusChip(
                        text: engine.snapshot.verdict.shortBadge,
                        color: EgoTheme.verdictColor(engine.snapshot.verdict),
                        filled: true
                    )
                }

                Text(engine.snapshot.headline)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(EgoTheme.blue0)
                    .lineLimit(2)

                if engine.dryRunMode {
                    Text("演练模式开启中（仅模拟，不改真实进程）")
                        .font(.system(size: 10.5))
                        .foregroundColor(EgoTheme.amber)
                }
            }
            .padding(14)
            .background(EgoTheme.heroGradient)

            VStack(alignment: .leading, spacing: 10) {
                // Quick telemetry strip
                VStack(alignment: .leading, spacing: 4) {
                    let miniTunText: String = {
                        if let tun = engine.snapshot.xingyunTunInterface {
                            return "\(tun.name) · 172.18.0.2"
                        }
                        if let first = engine.snapshot.activeIPv4UtunInterfaces.first {
                            return "\(first.name) (\(first.ipv4 ?? ""))"
                        }
                        return "无活跃代理 TUN"
                    }()
                    miniRow("TUN / DNS", miniTunText)
                    if engine.snapshot.xingyunNodeCheck.verdict != .notApplicable {
                        let nc = engine.snapshot.xingyunNodeCheck
                        let nodeSummary: String = {
                            switch nc.verdict {
                            case .matched:
                                if let obs = nc.observed {
                                    let asnPart = obs.asn.map { " · AS\($0)" } ?? ""
                                    return "\(obs.countryCode) · \(obs.ip)\(asnPart)"
                                }
                                return nc.pinnedNode?.shortSummary ?? "已命中锁定节点"
                            case .mismatch:
                                if let obs = nc.observed {
                                    return "不匹配！\(obs.countryCode) · \(obs.ip)"
                                }
                                return "不匹配！非锁定节点"
                            case .unpinned:
                                return "未锁定专属节点"
                            case .verifying:
                                return "核验出口节点中..."
                            case .probeFailed:
                                return "出口核验失败"
                            case .notApplicable:
                                return ""
                            }
                        }()
                        miniRow("星云节点", nodeSummary)
                    }
                    miniRow("系统代理", engine.snapshot.systemProxy.summaryText)
                    miniRow("Claude 进程", engine.snapshot.claudeProcessSummary)
                }
                .padding(10)
                .background(EgoTheme.surface1)
                .clipShape(EgoTheme.cardShape(8))
                .overlay(EgoTheme.cardShape(8).strokeBorder(EgoTheme.hairline, lineWidth: 1))

                // Real-time Claude Desktop & Claude Code status + 1-click toggles
                VStack(spacing: 0) {
                    let isSafeEnv = engine.snapshot.verdict == .claudeSafe
                    HStack(spacing: 8) {
                        Circle()
                            .fill(engine.snapshot.isClaudeDesktopRunning ? (isSafeEnv ? EgoTheme.green : EgoTheme.red) : EgoTheme.text3)
                            .frame(width: 7, height: 7)
                        Text("Claude Desktop")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(EgoTheme.text0)
                        Spacer()
                        Text(engine.snapshot.isClaudeDesktopRunning ? "运行中" : "未运行")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(engine.snapshot.isClaudeDesktopRunning ? (isSafeEnv ? EgoTheme.greenDark : EgoTheme.red) : EgoTheme.text3)
                        if engine.snapshot.isClaudeDesktopRunning {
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
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)

                    Divider().background(EgoTheme.hairline)

                    HStack(spacing: 8) {
                        Circle()
                            .fill(engine.snapshot.isClaudeCodeRunning ? (isSafeEnv ? EgoTheme.green : EgoTheme.red) : EgoTheme.text3)
                            .frame(width: 7, height: 7)
                        Text("Claude Code CLI")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(EgoTheme.text0)
                        Spacer()
                        Text(engine.snapshot.isClaudeCodeRunning ? "运行中 (\(engine.snapshot.claudeCliPids.count))" : "未运行")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(engine.snapshot.isClaudeCodeRunning ? (isSafeEnv ? EgoTheme.greenDark : EgoTheme.red) : EgoTheme.text3)
                        if engine.snapshot.isClaudeCodeRunning {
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
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .background(EgoTheme.surface1)
                .clipShape(EgoTheme.cardShape(8))
                .overlay(EgoTheme.cardShape(8).strokeBorder(EgoTheme.hairline, lineWidth: 1))

                // Pinned proxy quick switch list
                VStack(spacing: 0) {
                    ForEach(Array(pinnedStatuses.enumerated()), id: \.element.id) { idx, st in
                        if idx > 0 {
                            Divider().background(EgoTheme.hairline)
                        }
                        let active = st.isEffectiveActive(ignoreIdleAntify: engine.ignoreIdleAntify)
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: st.profile.appPath))
                                .resizable()
                                .frame(width: 20, height: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(st.profile.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(EgoTheme.text0)
                                Text(st.profile.role.rawValue)
                                    .font(.system(size: 10))
                                    .foregroundColor(EgoTheme.text3)
                            }
                            Spacer()
                            if active {
                                EgoStatusChip(text: "当前", color: EgoTheme.green)
                            } else {
                                Button("切换") {
                                    engine.requestSwitch(to: st.profile)
                                }
                                .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                                .disabled(engine.isSwitching)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(active ? EgoTheme.activeTint.opacity(0.6) : Color.clear)
                    }
                }
                .background(EgoTheme.surface1)
                .clipShape(EgoTheme.cardShape(8))
                .overlay(EgoTheme.cardShape(8).strokeBorder(EgoTheme.hairline, lineWidth: 1))

                if engine.snapshot.hasClaudeProcessRunning && engine.snapshot.activeAppId != "xingyun" {
                    Text("⚠️ 非星云状态下检测到 Claude 进程运行中，请打开控制台处理。")
                        .font(.system(size: 11))
                        .foregroundColor(EgoTheme.red)
                }

                if let release = updater.availableRelease {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("有新版本 v\(release.version) (\(release.buildCommit))")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(EgoTheme.blue8)
                            Text("自动校验 SHA-256 并原地更新")
                                .font(.system(size: 10))
                                .foregroundColor(EgoTheme.text2)
                        }
                        Spacer()
                        Button("更新") {
                            updater.downloadAndInstall(dryRun: engine.dryRunMode)
                        }
                        .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))
                        .disabled(updater.isBusy)
                    }
                    .padding(8)
                    .background(EgoTheme.blue5.opacity(0.08))
                    .clipShape(EgoTheme.cardShape(8))
                    .overlay(EgoTheme.cardShape(8).strokeBorder(EgoTheme.blue5.opacity(0.30), lineWidth: 1))
                } else if case .downloading = updater.state {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(updater.statusSummaryText)
                            .font(.system(size: 10.5))
                            .foregroundColor(EgoTheme.blue5)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(EgoTheme.blue5.opacity(0.08))
                    .clipShape(EgoTheme.cardShape(8))
                    .overlay(EgoTheme.cardShape(8).strokeBorder(EgoTheme.blue5.opacity(0.25), lineWidth: 1))
                } else if case .installing = updater.state {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(updater.statusSummaryText)
                            .font(.system(size: 10.5))
                            .foregroundColor(EgoTheme.blue5)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(EgoTheme.blue5.opacity(0.08))
                    .clipShape(EgoTheme.cardShape(8))
                    .overlay(EgoTheme.cardShape(8).strokeBorder(EgoTheme.blue5.opacity(0.25), lineWidth: 1))
                }

                // Footer actions
                HStack(spacing: 8) {
                    Button("打开桌面控制台") {
                        onOpenMainWindow()
                    }
                    .buttonStyle(EgoPrimaryPillButtonStyle(compact: true))

                    Button("断开全部") {
                        engine.requestSwitch(to: nil)
                    }
                    .buttonStyle(EgoOutlinePillButtonStyle(compact: true))
                    .disabled(engine.isSwitching)

                    Spacer()

                    Button("退出") {
                        onQuitApp()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(EgoTheme.text3)
                }
            }
            .padding(12)
            .background(EgoTheme.pageBg)
        }
        .frame(width: 345)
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
    }

    private func miniRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
                .font(.system(size: 11))
                .foregroundColor(EgoTheme.text3)
            Spacer()
            Text(v)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(EgoTheme.text1)
                .lineLimit(1)
        }
    }
}
