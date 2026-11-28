import AppKit
import Darwin
import Foundation

protocol SystemActionExecutor {
    func terminateApp(bundleId: String, pids: [Int32])
    func sendSigterm(pid: Int32)
    func stopNetworkService(named serviceName: String)
    func launchApp(at appPath: String) -> Bool
    func clearWifiSystemProxy() -> Bool
}

final class LiveSystemExecutor: SystemActionExecutor {
    func terminateApp(bundleId: String, pids: [Int32]) {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleId) {
            app.terminate()
        }
        for pid in pids {
            if let app = NSRunningApplication(processIdentifier: pid) {
                app.terminate()
            } else {
                kill(pid, SIGTERM)
            }
        }
    }

    func sendSigterm(pid: Int32) {
        kill(pid, SIGTERM)
    }

    func stopNetworkService(named serviceName: String) {
        _ = SystemProbe.runCommand("/usr/sbin/scutil", ["--nc", "stop", serviceName])
    }

    func launchApp(at appPath: String) -> Bool {
        let url = URL(fileURLWithPath: appPath)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let sem = DispatchSemaphore(value: 0)
        var launched = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, _ in
            launched = (app != nil)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 5)
        return launched
    }

    func clearWifiSystemProxy() -> Bool {
        let cmds = [
            ["-setwebproxystate", "Wi-Fi", "off"],
            ["-setsecurewebproxystate", "Wi-Fi", "off"],
            ["-setsocksfirewallproxystate", "Wi-Fi", "off"],
            ["-setautoproxystate", "Wi-Fi", "off"],
        ]
        for args in cmds {
            _ = SystemProbe.runCommand("/usr/sbin/networksetup", args)
        }
        return true
    }
}

final class MockSystemExecutor: SystemActionExecutor {
    enum RecordedAction: Equatable {
        case terminate(bundleId: String, pids: [Int32])
        case sigterm(pid: Int32)
        case stopNc(String)
        case launch(String)
        case clearProxy
    }

    var actions: [RecordedAction] = []
    var launchResult = true

    func terminateApp(bundleId: String, pids: [Int32]) {
        actions.append(.terminate(bundleId: bundleId, pids: pids))
    }

    func sendSigterm(pid: Int32) {
        actions.append(.sigterm(pid: pid))
    }

    func stopNetworkService(named serviceName: String) {
        actions.append(.stopNc(serviceName))
    }

    func launchApp(at appPath: String) -> Bool {
        actions.append(.launch(appPath))
        return launchResult
    }

    func clearWifiSystemProxy() -> Bool {
        actions.append(.clearProxy)
        return true
    }
}

@MainActor
final class SwitchEngine: ObservableObject {
    @Published private(set) var snapshot: NetworkSnapshot
    @Published private(set) var isSwitching = false
    @Published private(set) var switchingStatusText = ""
    @Published var pendingGate: ClaudeGatePrompt?
    @Published var pendingDirtyProxyFix = false
    @Published var dryRunMode = false
    @Published var logs: [SwitchLogEntry] = []

    @Published var pinnedIds: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(pinnedIds), forKey: "ProxySwitch.pinnedIds")
        }
    }

    @Published var ignoreIdleAntify: Bool {
        didSet {
            UserDefaults.standard.set(ignoreIdleAntify, forKey: "ProxySwitch.ignoreIdleAntify")
            refreshNow()
        }
    }

    let installedApps: [ProxyAppProfile]
    private let executor: SystemActionExecutor
    private let snapshotProvider: ([ProxyAppProfile], Bool) -> NetworkSnapshot
    private var timer: Timer?

    init(
        installedApps: [ProxyAppProfile] = ProxyCatalog.installedApps(),
        executor: SystemActionExecutor = LiveSystemExecutor(),
        snapshotProvider: @escaping ([ProxyAppProfile], Bool) -> NetworkSnapshot = SystemProbe.collect,
        startPolling: Bool = true
    ) {
        self.installedApps = installedApps
        self.executor = executor
        self.snapshotProvider = snapshotProvider

        let savedPinned = UserDefaults.standard.stringArray(forKey: "ProxySwitch.pinnedIds")
        if let saved = savedPinned, !saved.isEmpty {
            self.pinnedIds = Set(saved)
        } else {
            self.pinnedIds = Set(installedApps.filter { $0.defaultPinned }.map { $0.id })
        }

        let ignoreIdle: Bool
        if UserDefaults.standard.object(forKey: "ProxySwitch.ignoreIdleAntify") != nil {
            ignoreIdle = UserDefaults.standard.bool(forKey: "ProxySwitch.ignoreIdleAntify")
        } else {
            ignoreIdle = true
        }
        self.ignoreIdleAntify = ignoreIdle
        self.snapshot = snapshotProvider(installedApps, ignoreIdle)
        appendLog(.info, "监控已启动，检测到 \(installedApps.count) 个已安装代理软件。")

        if startPolling {
            let t = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshNow()
                }
            }
            RunLoop.main.add(t, forMode: .common)
            self.timer = t
        }
    }

    func refreshNow() {
        let apps = installedApps
        let ignoreIdle = ignoreIdleAntify
        let provider = snapshotProvider
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let next = provider(apps, ignoreIdle)
            DispatchQueue.main.async {
                self?.snapshot = next
            }
        }
    }

    func togglePin(_ appId: String) {
        if pinnedIds.contains(appId) {
            if appId == "xingyun" { return }
            pinnedIds.remove(appId)
        } else {
            pinnedIds.insert(appId)
        }
    }

    func shouldTriggerClaudeGate(for target: ProxyAppProfile?, on snap: NetworkSnapshot) -> Bool {
        let leavingXingyun = (target?.id != "xingyun")
        guard leavingXingyun else { return false }
        return snap.hasClaudeProcessRunning
    }

    func requestSwitch(to target: ProxyAppProfile?) {
        guard !isSwitching else { return }
        let snap = snapshotProvider(installedApps, ignoreIdleAntify)
        snapshot = snap

        if shouldTriggerClaudeGate(for: target, on: snap) {
            pendingGate = ClaudeGatePrompt(
                targetApp: target,
                claudeCliPids: snap.claudeCliPids,
                claudeDesktopPids: snap.claudeDesktopPids,
                tokenMonitorPids: snap.tokenMonitorPids
            )
            appendLog(.warn, "安全门禁拦截：切向「\(target?.name ?? "纯直连")」前仍有 Claude / Token Monitor 在运行。")
            return
        }
        performSwitch(to: target, quitClaudeFirst: false)
    }

    func confirmGateAndSwitch() {
        guard let gate = pendingGate else { return }
        pendingGate = nil
        performSwitch(to: gate.targetApp, quitClaudeFirst: true)
    }

    func cancelGate() {
        pendingGate = nil
        appendLog(.info, "已取消切换，保持当前代理不变。")
    }

    func fixDirtySystemProxy() {
        if dryRunMode {
            appendLog(.info, "[演练模式] 将清理 Wi-Fi 的 HTTP/HTTPS/SOCKS/PAC 系统代理。")
            return
        }
        _ = executor.clearWifiSystemProxy()
        pendingDirtyProxyFix = false
        appendLog(.ok, "已清理 Wi-Fi 系统代理设置。")
        refreshNow()
    }

    func performSwitch(to target: ProxyAppProfile?, quitClaudeFirst: Bool) {
        isSwitching = true
        let targetName = target?.name ?? "纯直连（断开所有代理）"

        if dryRunMode {
            simulateSwitch(to: target, targetName: targetName, quitClaudeFirst: quitClaudeFirst)
            isSwitching = false
            switchingStatusText = ""
            return
        }

        switchingStatusText = "正在安全切换到 \(targetName)..."
        let apps = installedApps
        let ignoreIdle = ignoreIdleAntify
        let exec = executor
        let provider = snapshotProvider

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            var currentSnap = provider(apps, ignoreIdle)

            if quitClaudeFirst {
                await self.updateStatus("第 1/4 步：优雅退出 Claude 与 Token Monitor...")
                if !currentSnap.tokenMonitorPids.isEmpty {
                    exec.terminateApp(bundleId: "com.tokenmonitor.app", pids: currentSnap.tokenMonitorPids)
                }
                if !currentSnap.claudeDesktopPids.isEmpty {
                    exec.terminateApp(bundleId: "com.anthropic.claudefordesktop", pids: currentSnap.claudeDesktopPids)
                }
                for pid in currentSnap.claudeCliPids {
                    exec.sendSigterm(pid: pid)
                }
                for _ in 0..<10 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    currentSnap = provider(apps, ignoreIdle)
                    if !currentSnap.hasClaudeProcessRunning { break }
                }
                await self.logOnMain(
                    currentSnap.hasClaudeProcessRunning ? .warn : .ok,
                    currentSnap.hasClaudeProcessRunning ? "部分 Claude 进程仍在退出中，请检查终端/桌面窗口。" : "已退出全部 Claude / Token Monitor 进程。"
                )
            }

            // Step 2: Terminate all running non-target proxy apps
            await self.updateStatus("第 2/4 步：优雅退出其它代理软件...")
            let othersToStop = currentSnap.appStatuses.filter { status in
                status.profile.id != target?.id && status.isEffectiveActive(ignoreIdleAntify: ignoreIdle)
            }
            for st in othersToStop {
                await self.logOnMain(.info, "正在退出「\(st.profile.name)」...")
                exec.terminateApp(bundleId: st.profile.bundleId, pids: st.guiPids)
                if st.vpnConnected, let svc = st.profile.ncServiceName {
                    exec.stopNetworkService(named: svc)
                }
            }

            // Step 3: Wait up to 10s for core processes, utun4 (when leaving xingyun), and system proxy to clear
            await self.updateStatus("第 3/4 步：等待 TUN 释放与系统代理归零...")
            var cleared = false
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                currentSnap = provider(apps, ignoreIdle)
                let stillActiveOthers = currentSnap.appStatuses.contains {
                    $0.profile.id != target?.id && $0.isEffectiveActive(ignoreIdleAntify: ignoreIdle)
                }
                let leavingXingyun = (target?.id != "xingyun")
                let utun4StillBusy = leavingXingyun && currentSnap.utun4Up
                if !stillActiveOthers && !utun4StillBusy && !currentSnap.systemProxy.anyEnabled {
                    cleared = true
                    break
                }
            }

            if currentSnap.systemProxy.anyEnabled {
                let snapToReport = currentSnap
                await MainActor.run {
                    self.pendingDirtyProxyFix = true
                    self.snapshot = snapToReport
                    self.isSwitching = false
                    self.switchingStatusText = ""
                    self.appendLog(.error, "旧代理退出后仍残留系统代理（\(snapToReport.systemProxy.summaryText)），已暂停启动新代理，请先点击「一键清零系统代理」。")
                }
                return
            }

            if !cleared {
                let snapToReport = currentSnap
                await self.logOnMain(.warn, "等待 10 秒后旧代理尚未完全释放，已中止切换以防 TUN 冲突。")
                await MainActor.run {
                    self.snapshot = snapToReport
                    self.isSwitching = false
                    self.switchingStatusText = ""
                }
                return
            }

            // Step 4: Launch target app (if not pure direct)
            if let target = target {
                await self.updateStatus("第 4/4 步：启动「\(target.name)」并体检...")
                let launched = exec.launchApp(at: target.appPath)
                await self.logOnMain(launched ? .ok : .error, launched ? "已启动「\(target.name)」。" : "启动「\(target.name)」失败。")

                if launched && target.id == "xingyun" {
                    for _ in 0..<30 {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        currentSnap = provider(apps, ignoreIdle)
                        if currentSnap.utun4Up && currentSnap.xingyunDnsReady && !currentSnap.systemProxy.anyEnabled {
                            break
                        }
                    }
                    await self.logOnMain(
                        (currentSnap.utun4Up && currentSnap.xingyunDnsReady) ? .ok : .warn,
                        (currentSnap.utun4Up && currentSnap.xingyunDnsReady)
                            ? "星云 utun4 (172.18.0.1) 与 DNS (172.18.0.2) 已就绪，可安全启动 Claude。"
                            : "星云窗口已打开，请确认节点已连接（utun4 暂未就绪）。"
                    )
                } else if launched && target.role == .generalBlocked {
                    currentSnap = provider(apps, ignoreIdle)
                    let cnt = target.id == "clash-verge" ? currentSnap.protection.clashVergeRejectCount : currentSnap.protection.flClashRejectCount
                    await self.logOnMain(cnt >= 10 ? .ok : .warn, "已切换至「\(target.name)」，当前 Claude 屏蔽规则：\(cnt) 条 REJECT。")
                }
            } else {
                currentSnap = provider(apps, ignoreIdle)
                await self.logOnMain(.ok, "已全部断开，进入纯直连状态。")
            }

            let finalSnap = currentSnap
            await MainActor.run {
                self.snapshot = finalSnap
                self.isSwitching = false
                self.switchingStatusText = ""
            }
        }
    }

    private func simulateSwitch(to target: ProxyAppProfile?, targetName: String, quitClaudeFirst: Bool) {
        appendLog(.info, "[演练模式] 开始模拟切换到「\(targetName)」— 不改动任何真实进程。")
        if quitClaudeFirst {
            appendLog(.info, "[演练模式 1/4] 将优雅退出：\(snapshot.claudeProcessSummary)（并提醒关 Chrome claude.ai 标签页）。")
        } else {
            appendLog(.info, "[演练模式 1/4] Claude 门禁检查通过。")
        }
        let others = snapshot.appStatuses
            .filter { $0.profile.id != target?.id && $0.isEffectiveActive(ignoreIdleAntify: ignoreIdleAntify) }
            .map { $0.profile.name }
        appendLog(.info, "[演练模式 2/4] 将优雅退出其它运行中的代理：\(others.isEmpty ? "无" : others.joined(separator: "、"))。")
        appendLog(.info, "[演练模式 3/4] 将等待旧核心与 utun 释放，并校验系统代理全为 0。")
        if let target = target {
            appendLog(.ok, "[演练模式 4/4] 将启动「\(target.name)」并核验切后护盾状态。")
        } else {
            appendLog(.ok, "[演练模式 4/4] 将进入纯直连状态。")
        }
    }

    private func updateStatus(_ text: String) async {
        await MainActor.run {
            self.switchingStatusText = text
        }
    }

    private func logOnMain(_ level: SwitchLogEntry.Level, _ msg: String) async {
        await MainActor.run {
            self.appendLog(level, msg)
        }
    }

    func appendLog(_ level: SwitchLogEntry.Level, _ msg: String) {
        logs.insert(SwitchLogEntry(time: Date(), level: level, message: msg), at: 0)
        if logs.count > 60 {
            logs.removeLast(logs.count - 60)
        }
    }
}
