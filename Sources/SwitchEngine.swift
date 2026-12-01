import AppKit
import Darwin
import Foundation

protocol SystemActionExecutor {
    func terminateApp(bundleId: String, pids: [Int32])
    func sendSigterm(pid: Int32)
    func stopNetworkService(named serviceName: String)
    func launchApp(at appPath: String) -> Bool
    func clearWifiSystemProxy() -> Bool
    func configureShadowrocketOfflineSplitAndModule() -> Bool
    func openURLString(_ urlString: String) -> Bool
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

    func configureShadowrocketOfflineSplitAndModule() -> Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let groupContainer = "\(home)/Library/Group Containers/group.com.liguangming.Shadowrocket"
        let groupPlist = "\(groupContainer)/Library/Preferences/group.com.liguangming.Shadowrocket.plist"
        guard fm.fileExists(atPath: groupContainer) else { return false }

        let defaultsProc = Process()
        defaultsProc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        defaultsProc.arguments = ["write", groupPlist, "group.com.liguangming.GlobalRoutingMethod", "-string", "Config"]
        do {
            try defaultsProc.run()
            defaultsProc.waitUntilExit()
        } catch {
            return false
        }
        guard defaultsProc.terminationStatus == 0 else { return false }

        let modulesDir = "\(home)/Library/Containers/com.liguangming.Shadowrocket/Data/Documents/Modules"
        do {
            try fm.createDirectory(atPath: modulesDir, withIntermediateDirectories: true)
            let modulePath = "\(modulesDir)/\(ShadowrocketAssets.moduleFileName)"
            try ShadowrocketAssets.moduleContent.write(toFile: modulePath, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    func openURLString(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        return NSWorkspace.shared.open(url)
    }
}

final class MockSystemExecutor: SystemActionExecutor {
    enum RecordedAction: Equatable {
        case terminate(bundleId: String, pids: [Int32])
        case sigterm(pid: Int32)
        case stopNc(String)
        case launch(String)
        case clearProxy
        case configureShadowrocket
        case openURL(String)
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

    func configureShadowrocketOfflineSplitAndModule() -> Bool {
        actions.append(.configureShadowrocket)
        return true
    }

    func openURLString(_ urlString: String) -> Bool {
        actions.append(.openURL(urlString))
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

    @Published var autoConfigureShadowrocketSplit: Bool {
        didSet {
            UserDefaults.standard.set(autoConfigureShadowrocketSplit, forKey: "ProxySwitch.autoConfigureShadowrocketSplit")
        }
    }

    let installedApps: [ProxyAppProfile]
    var onXingyunLaunchedReadyForAutoConnect: (() -> Void)?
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

        let autoSr: Bool
        if UserDefaults.standard.object(forKey: "ProxySwitch.autoConfigureShadowrocketSplit") != nil {
            autoSr = UserDefaults.standard.bool(forKey: "ProxySwitch.autoConfigureShadowrocketSplit")
        } else {
            autoSr = true
        }
        self.autoConfigureShadowrocketSplit = autoSr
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

    func prepareShadowrocketOffline() {
        if dryRunMode {
            appendLog(.info, "[演练模式] 将离线把 Shadowrocket 全局路由设为 Config（国内外分流），并写入 block-claude-anthropic.sgmodule（不启动 Shadowrocket）。")
            return
        }
        let ok = executor.configureShadowrocketOfflineSplitAndModule()
        if ok && (executor is LiveSystemExecutor) {
            let sr = SystemProbe.readShadowrocketStatus()
            ShadowrocketStatus.saveCached(sr)
        }
        appendLog(
            ok ? .ok : .error,
            ok ? "已离线设置 Shadowrocket 为「配置 (Config) 国内外分流」，并写入防 Claude 模块。" : "预设 Shadowrocket 配置失败，请确认本机已初始化过小火箭目录。"
        )
        refreshNow()
    }

    func activateShadowrocketInApp() {
        let xingyunRunning = snapshot.appStatuses.first(where: { $0.profile.id == "xingyun" })?.isEffectiveActive(ignoreIdleAntify: ignoreIdleAntify) ?? false
        if xingyunRunning {
            appendLog(.warn, "已拦截唤起小火箭：星云加速器仍在运行中。请先通过上方「切换至此」切到 Shadowrocket 后，再在客户端内激活模块。")
            return
        }
        let encoded = ShadowrocketAssets.moduleRemoteURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ShadowrocketAssets.moduleRemoteURL
        let routeURL = "shadowrocket://route/config"
        let installURL = "shadowrocket://install?module=\(encoded)"
        if dryRunMode {
            appendLog(.info, "[演练模式] 将唤起 URL Scheme：\(routeURL) 与 \(installURL)")
            return
        }
        let ok1 = executor.openURLString(routeURL)
        let ok2 = executor.openURLString(installURL)
        appendLog(
            (ok1 && ok2) ? .ok : .warn,
            (ok1 && ok2) ? "已唤起 Shadowrocket 切换为「配置」路由并请求导入防 Claude 模块，请在小火箭弹窗中确认启用。" : "唤起 Shadowrocket URL Scheme 部分失败，请手动打开小火箭导入模块。"
        )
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
        let autoSr = autoConfigureShadowrocketSplit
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

            // Step 3: Wait up to 10s for core processes, xingyun TUN (when leaving xingyun), and system proxy to clear
            await self.updateStatus("第 3/4 步：等待 TUN 释放与系统代理归零...")
            var cleared = false
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                currentSnap = provider(apps, ignoreIdle)
                let stillActiveOthers = currentSnap.appStatuses.contains {
                    $0.profile.id != target?.id && $0.isEffectiveActive(ignoreIdleAntify: ignoreIdle)
                }
                let leavingXingyun = (target?.id != "xingyun")
                let xingyunTunStillBusy = leavingXingyun && currentSnap.xingyunTunUp
                if !stillActiveOthers && !xingyunTunStillBusy && !currentSnap.systemProxy.anyEnabled {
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
                if target.id == "shadowrocket" && autoSr {
                    await self.updateStatus("第 4/4 步：预设小火箭国内外分流 + 防 Claude 模块...")
                    let presetOk = exec.configureShadowrocketOfflineSplitAndModule()
                    if presetOk && (exec is LiveSystemExecutor) {
                        let sr = SystemProbe.readShadowrocketStatus()
                        ShadowrocketStatus.saveCached(sr)
                    }
                    await self.logOnMain(
                        presetOk ? .ok : .warn,
                        presetOk ? "已预设 Shadowrocket 为「国内外分流 (Config)」并写入防 Claude 模块。" : "Shadowrocket 离线预设未成功，启动后请手动切为「配置」路由。"
                    )
                }

                await self.updateStatus("第 4/4 步：启动「\(target.name)」并体检...")
                let launched = exec.launchApp(at: target.appPath)
                await self.logOnMain(launched ? .ok : .error, launched ? "已启动「\(target.name)」。" : "启动「\(target.name)」失败。")

                if launched && target.id == "xingyun" {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    currentSnap = provider(apps, ignoreIdle)
                    if !currentSnap.xingyunTunUp {
                        await MainActor.run {
                            self.onXingyunLaunchedReadyForAutoConnect?()
                        }
                    }
                    for _ in 0..<40 {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        currentSnap = provider(apps, ignoreIdle)
                        if currentSnap.xingyunTunUp && currentSnap.xingyunDnsReady && !currentSnap.systemProxy.anyEnabled {
                            break
                        }
                    }
                    let tunLabel = currentSnap.xingyunTunInterface.map { "\($0.name) (\($0.ipv4 ?? "172.18.0.1"))" } ?? "星云 TUN (172.18.0.1)"
                    await self.logOnMain(
                        (currentSnap.xingyunTunUp && currentSnap.xingyunDnsReady) ? .ok : .warn,
                        (currentSnap.xingyunTunUp && currentSnap.xingyunDnsReady)
                            ? "星云 \(tunLabel) 与 DNS (172.18.0.2) 已就绪，可安全启动 Claude。"
                            : "星云窗口已打开，请确认节点已连接（星云 TUN 暂未就绪）。"
                    )
                } else if launched && target.role == .generalBlocked {
                    currentSnap = provider(apps, ignoreIdle)
                    let cnt = target.id == "clash-verge" ? currentSnap.protection.clashVergeRejectCount : currentSnap.protection.flClashRejectCount
                    await self.logOnMain(cnt >= 10 ? .ok : .warn, "已切换至「\(target.name)」，当前 Claude 屏蔽规则：\(cnt) 条 REJECT。")
                } else if launched && target.id == "shadowrocket" {
                    currentSnap = provider(apps, ignoreIdle)
                    let sr = currentSnap.protection.shadowrocket
                    await self.logOnMain(
                        sr.isProtected ? .ok : .warn,
                        sr.isProtected
                            ? "Shadowrocket 已设为国内外分流且防 Claude 模块就绪（\(sr.claudeModuleRejectCount)/8）。如首次导入需启用，请点右侧「小火箭内激活模块」。"
                            : "Shadowrocket 已启动（路由=\(sr.routingMethod)，模块=\(sr.claudeModuleRejectCount)/8），请点右侧「小火箭内激活模块」确保生效。"
                    )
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
            if target.id == "shadowrocket" && autoConfigureShadowrocketSplit {
                appendLog(.info, "[演练模式 4/4-预处理] 将离线设置 Shadowrocket 路由为 Config（国内外分流）并写入防 Claude 模块。")
            }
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
