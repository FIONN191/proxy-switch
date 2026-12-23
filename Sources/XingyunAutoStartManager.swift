import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

struct LoginAutoStartTarget: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let appPath: String
    let bundleId: String

    var isXingyun: Bool {
        id == "xingyun"
            || bundleId == XingyunAutoConnectEvaluator.xingyunBundleId
            || appPath == XingyunAutoConnectEvaluator.xingyunAppPath
    }

    static let xingyun = LoginAutoStartTarget(
        id: "xingyun",
        name: "星云加速器",
        appPath: XingyunAutoConnectEvaluator.xingyunAppPath,
        bundleId: XingyunAutoConnectEvaluator.xingyunBundleId
    )

    static func fromProfile(_ profile: ProxyAppProfile) -> LoginAutoStartTarget {
        LoginAutoStartTarget(
            id: profile.id,
            name: profile.name,
            appPath: profile.appPath,
            bundleId: profile.bundleId
        )
    }
}

enum AutoConnectDecision: Equatable, Sendable {
    case alreadyConnected(tunName: String)
    case alreadyRunning(appName: String)
    case skipConflict(otherAppNames: [String])
    case skipAlreadyConnecting
    case proceed
}

enum XingyunAutoConnectEvaluator {
    nonisolated static let launchAgentLabel = "io.github.fionn191.proxyswitch"
    nonisolated static let xingyunBundleId = "com.locklayertech.astral-win"
    nonisolated static let xingyunAppPath = "/Applications/星云加速器.app"

    static func launchAgentURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist")
    }

    nonisolated static func autostartLogURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("ProxySwitch-autostart.log")
    }

    static func resolveInstallAppPath(runningBundleURL: URL, fileManager: FileManager = .default) -> String {
        let preferred = "/Applications/ProxySwitch.app"
        if fileManager.fileExists(atPath: preferred) {
            return preferred
        }
        let runningPath = runningBundleURL.path
        if runningBundleURL.pathExtension == "app", !runningPath.hasPrefix("/Volumes/") {
            return runningPath
        }
        return preferred
    }

    static func renderLaunchAgentPlist(appPath: String) -> String {
        let escapedAppPath = xmlEscape(appPath)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(launchAgentLabel)</string>
          <key>ProgramArguments</key>
          <array>
            <string>/usr/bin/open</string>
            <string>-a</string>
            <string>\(escapedAppPath)</string>
            <string>--args</string>
            <string>--login-launch</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>LimitLoadToSessionType</key>
          <string>Aqua</string>
        </dict>
        </plist>
        """
    }

    static func shouldTriggerAutoConnect(snapshot: NetworkSnapshot) -> AutoConnectDecision {
        if let tun = snapshot.xingyunTunInterface, snapshot.xingyunDnsReady {
            return .alreadyConnected(tunName: tun.name)
        }
        let activeOthers = snapshot.appStatuses.filter {
            $0.profile.id != "xingyun" && $0.isEffectiveActive(ignoreIdleAntify: snapshot.ignoreIdleAntify)
        }
        if !activeOthers.isEmpty {
            return .skipConflict(otherAppNames: activeOthers.map(\.profile.name))
        }
        if let xingyunStatus = snapshot.appStatuses.first(where: { $0.profile.id == "xingyun" }),
           !xingyunStatus.corePids.isEmpty {
            return .skipAlreadyConnecting
        }
        return .proceed
    }

    static func matchesTarget(_ status: RuntimeAppStatus, target: LoginAutoStartTarget) -> Bool {
        status.profile.id == target.id
            || (!target.bundleId.isEmpty && status.profile.bundleId == target.bundleId)
            || status.profile.appPath == target.appPath
    }

    static func shouldTriggerGenericAutoLaunch(
        target: LoginAutoStartTarget,
        snapshot: NetworkSnapshot
    ) -> AutoConnectDecision {
        let activeOthers = snapshot.appStatuses.filter {
            !matchesTarget($0, target: target) && $0.isEffectiveActive(ignoreIdleAntify: snapshot.ignoreIdleAntify)
        }
        if !activeOthers.isEmpty {
            return .skipConflict(otherAppNames: activeOthers.map(\.profile.name))
        }
        if let targetStatus = snapshot.appStatuses.first(where: { matchesTarget($0, target: target) }),
           targetStatus.isRunningAny {
            return .alreadyRunning(appName: target.name)
        }
        return .proceed
    }

    static func defaultTarget(installedApps: [ProxyAppProfile]) -> LoginAutoStartTarget {
        if let xingyun = installedApps.first(where: { $0.id == "xingyun" }) {
            return LoginAutoStartTarget.fromProfile(xingyun)
        }
        if let clashVerge = installedApps.first(where: { $0.id == "clash-verge" }) {
            return LoginAutoStartTarget.fromProfile(clashVerge)
        }
        if let first = installedApps.first {
            return LoginAutoStartTarget.fromProfile(first)
        }
        return .xingyun
    }

    static func availableTargets(
        installedApps: [ProxyAppProfile],
        selected: LoginAutoStartTarget?
    ) -> [LoginAutoStartTarget] {
        var list = installedApps.map(LoginAutoStartTarget.fromProfile)
        if let selected,
           !list.contains(where: { $0.id == selected.id || $0.appPath == selected.appPath }) {
            list.append(selected)
        }
        return list
    }

    static func makeCustomTarget(from appURL: URL) -> LoginAutoStartTarget? {
        guard appURL.pathExtension.lowercased() == "app" else { return nil }
        let path = appURL.standardizedFileURL.path
        let bundle = Bundle(url: appURL)
        let bundleId = bundle?.bundleIdentifier ?? ""
        let rawName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? appURL.deletingPathExtension().lastPathComponent : cleanName
        let id = bundleId.isEmpty ? "custom:\(path)" : "custom:\(bundleId)"
        return LoginAutoStartTarget(
            id: id,
            name: finalName,
            appPath: path,
            bundleId: bundleId
        )
    }

    static func computeConnectButtonPoint(windowBounds: CGRect) -> CGPoint {
        CGPoint(
            x: windowBounds.origin.x + windowBounds.width * 0.50,
            y: windowBounds.origin.y + windowBounds.height * 0.55
        )
    }

    nonisolated static func isOnscreenXingyunMainWindow(
        owner: String,
        layer: Int,
        isOnscreen: Bool,
        bounds: CGRect
    ) -> Bool {
        owner == "星云加速器"
            && layer == 0
            && isOnscreen
            && bounds.width >= 260
            && bounds.width <= 440
            && bounds.height >= 480
    }

    nonisolated static func isConnectButtonCandidateFrame(_ frame: CGRect, in windowBounds: CGRect) -> Bool {
        let centerY = windowBounds.origin.y + windowBounds.height * 0.55
        return frame.width >= 75
            && frame.width <= 220
            && frame.height >= 75
            && frame.height <= 220
            && abs(frame.midX - windowBounds.midX) <= 65
            && abs(frame.midY - centerY) <= 95
    }

    static func indicatesAlreadyConnected(texts: [String]) -> Bool {
        for raw in texts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { continue }
            if trimmed.contains("disconnected") || trimmed.contains("not connected") || trimmed.contains("未连接") || trimmed.contains("已断开") {
                continue
            }
            if trimmed == "connected" || trimmed == "已连接" || trimmed.contains("status: connected") || trimmed.contains("- 已连接") {
                return true
            }
        }
        return false
    }

    static func indicatesConnecting(texts: [String]) -> Bool {
        for raw in texts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { continue }
            if trimmed.contains("disconnected") || trimmed.contains("not connected") || trimmed.contains("未连接") || trimmed.contains("已断开") {
                continue
            }
            if trimmed.contains("正在连接") || trimmed.contains("正在重连") || trimmed.contains("connecting") || trimmed.contains("reconnecting") {
                return true
            }
        }
        return false
    }

    private static func xmlEscape(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

@MainActor
final class XingyunAutoStartManager: ObservableObject {
    nonisolated static let enabledKey = "ProxySwitchXingyunLoginAutoConnect"
    nonisolated static let targetKey = "ProxySwitchLoginAutoStartTargetJSON"

    @Published var autoStartAndConnectEnabled: Bool {
        didSet {
            guard !isPreviewMode else { return }
            userDefaults.set(autoStartAndConnectEnabled, forKey: Self.enabledKey)
            syncLaunchAgent(enabled: autoStartAndConnectEnabled)
        }
    }
    @Published private(set) var selectedTarget: LoginAutoStartTarget
    @Published private(set) var launchAgentInstalled: Bool = false
    @Published private(set) var accessibilityGranted: Bool = false
    @Published private(set) var targetAppInstalled: Bool = false
    @Published private(set) var isConnecting: Bool = false
    @Published private(set) var statusDetail: String = ""

    var targetNeedsAccessibility: Bool {
        selectedTarget.isXingyun && !accessibilityGranted
    }

    var onLog: ((SwitchLogEntry.Level, String) -> Void)?
    var onAccessibilityBlockedAtLogin: (() -> Void)?

    private let isPreviewMode: Bool
    private let shouldObserveSystem: Bool
    private let userDefaults: UserDefaults
    private let bundleURL: URL

    init(
        startObserving: Bool = true,
        userDefaults: UserDefaults = .standard,
        bundleURL: URL = Bundle.main.bundleURL,
        installedApps: [ProxyAppProfile]? = nil,
        isPreviewMode: Bool = false
    ) {
        self.isPreviewMode = isPreviewMode
        self.shouldObserveSystem = startObserving && !isPreviewMode
        self.userDefaults = userDefaults
        self.bundleURL = bundleURL
        self.autoStartAndConnectEnabled = userDefaults.bool(forKey: Self.enabledKey)
        if let data = userDefaults.data(forKey: Self.targetKey),
           let decoded = try? JSONDecoder().decode(LoginAutoStartTarget.self, from: data) {
            self.selectedTarget = decoded
        } else {
            let apps = installedApps ?? (startObserving ? ProxyCatalog.installedApps() : [])
            self.selectedTarget = XingyunAutoConnectEvaluator.defaultTarget(installedApps: apps)
        }
        if self.shouldObserveSystem {
            refreshStatus()
        }
    }

    static func makeSanitizedPreview() -> XingyunAutoStartManager {
        let manager = XingyunAutoStartManager(startObserving: false, isPreviewMode: true)
        manager.selectedTarget = .xingyun
        manager.autoStartAndConnectEnabled = true
        manager.launchAgentInstalled = true
        manager.accessibilityGranted = true
        manager.targetAppInstalled = true
        manager.statusDetail = "已就绪：登录后自动启动并连接「星云加速器」（已连则跳过）"
        return manager
    }

    func selectTarget(_ target: LoginAutoStartTarget) {
        guard selectedTarget != target else { return }
        selectedTarget = target
        if !isPreviewMode, let data = try? JSONEncoder().encode(target) {
            userDefaults.set(data, forKey: Self.targetKey)
            if shouldObserveSystem {
                let note = target.isXingyun
                    ? "开机自启目标已切换为「\(target.name)」（登录与切回时将自动点连接，需辅助功能权限）。"
                    : "开机自启目标已切换为「\(target.name)」（登录后自动启动，无需辅助功能权限）。"
                onLog?(.info, note)
                Self.appendFileLog("Selected login autostart target: name=\(target.name) path=\(target.appPath)")
            }
        }
        if shouldObserveSystem {
            refreshStatus()
        }
    }

    func chooseCustomTargetApp() {
        guard !isPreviewMode else { return }
        let panel = NSOpenPanel()
        panel.title = "选择开机自动启动的代理软件"
        panel.message = "请选择一个 macOS 应用程序（.app）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let target = XingyunAutoConnectEvaluator.makeCustomTarget(from: url) {
            if let catalogMatch = ProxyCatalog.allApps.first(where: {
                $0.appPath == target.appPath || (!target.bundleId.isEmpty && $0.bundleId == target.bundleId)
            }) {
                selectTarget(LoginAutoStartTarget.fromProfile(catalogMatch))
            } else {
                selectTarget(target)
            }
        }
    }

    func refreshStatus() {
        guard !isPreviewMode else { return }
        launchAgentInstalled = FileManager.default.fileExists(
            atPath: XingyunAutoConnectEvaluator.launchAgentURL().path
        )
        accessibilityGranted = AXIsProcessTrusted()
        targetAppInstalled = FileManager.default.fileExists(atPath: selectedTarget.appPath)

        if selectedTarget.isXingyun {
            if isConnecting {
                statusDetail = "正在自动唤醒星云并执行安全连接…"
            } else if !targetAppInstalled {
                statusDetail = "未找到「\(selectedTarget.name)」（\(selectedTarget.appPath)），请重新选择代理软件"
            } else if !accessibilityGranted {
                statusDetail = autoStartAndConnectEnabled
                    ? "自启已开，但当前版本签名需在「辅助功能」先移除再重加 ProxySwitch"
                    : "已选星云加速器：需授予「辅助功能」权限以支持自动点击连接按钮"
            } else if autoStartAndConnectEnabled {
                statusDetail = launchAgentInstalled
                    ? "已就绪：登录后自动启动并连接星云（已连则自动跳过，不误断开）"
                    : "开关已开启，但 LaunchAgent 文件未找到，请重切开关以修复"
            } else {
                statusDetail = "未开启开机自启；开启后将在登录与切回星云时自动点连接"
            }
        } else {
            if isConnecting {
                statusDetail = "正在启动「\(selectedTarget.name)」…"
            } else if !targetAppInstalled {
                statusDetail = "未找到「\(selectedTarget.name)」（\(selectedTarget.appPath)），请重新选择代理软件"
            } else if autoStartAndConnectEnabled {
                statusDetail = launchAgentInstalled
                    ? "已就绪：登录后自动启动「\(selectedTarget.name)」（无需辅助功能，已运行或有其他代理时跳过）"
                    : "开关已开启，但 LaunchAgent 文件未找到，请重切开关以修复"
            } else {
                statusDetail = "未开启开机自启；开启后将在登录时自动启动「\(selectedTarget.name)」（无需辅助功能）"
            }
        }
    }

    func syncLaunchAgent(enabled: Bool) {
        guard shouldObserveSystem else { return }
        let plistURL = XingyunAutoConnectEvaluator.launchAgentURL()
        let fm = FileManager.default

        if enabled {
            do {
                try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let appPath = XingyunAutoConnectEvaluator.resolveInstallAppPath(runningBundleURL: bundleURL, fileManager: fm)
                let xml = XingyunAutoConnectEvaluator.renderLaunchAgentPlist(appPath: appPath)
                try xml.write(to: plistURL, atomically: true, encoding: .utf8)
                onLog?(.ok, "已启用「\(selectedTarget.name)」开机自启并写入 LaunchAgent（将在下次登录时自动拉起）。")
                Self.appendFileLog("LaunchAgent enabled for appPath=\(appPath) target=\(selectedTarget.name)")
            } catch {
                onLog?(.error, "写入 LaunchAgent 失败：\(error.localizedDescription)")
                Self.appendFileLog("LaunchAgent write error: \(error.localizedDescription)")
            }
        } else {
            if fm.fileExists(atPath: plistURL.path) {
                try? fm.removeItem(at: plistURL)
            }
            let uid = getuid()
            _ = Self.runCommand(
                "/bin/launchctl",
                ["bootout", "gui/\(uid)/\(XingyunAutoConnectEvaluator.launchAgentLabel)"]
            )
            onLog?(.info, "已关闭「\(selectedTarget.name)」开机自启并清理 LaunchAgent。")
            Self.appendFileLog("LaunchAgent disabled and removed")
        }
        refreshStatus()
    }

    func requestAccessibilityPermission() {
        guard !isPreviewMode else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        onLog?(.info, "已打开系统「辅助功能」授权页面；若此前授权过旧版，请选中 ProxySwitch 点「-」移除再点「+」重新添加。")
        refreshStatus()
    }

    func openAutostartLog() {
        guard !isPreviewMode else { return }
        let logURL = XingyunAutoConnectEvaluator.autostartLogURL()
        if FileManager.default.fileExists(atPath: logURL.path) {
            NSWorkspace.shared.open(logURL)
        } else {
            let dir = logURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            Self.appendFileLog("Autostart log initialized")
            NSWorkspace.shared.open(logURL)
        }
    }

    func performAutoConnect(
        trigger: String,
        dryRun: Bool,
        waitForNetwork: Bool = false,
        snapshotProvider: @escaping @Sendable () -> NetworkSnapshot
    ) {
        guard !isPreviewMode, !isConnecting else { return }
        let target = selectedTarget
        if !target.isXingyun {
            performGenericAutoLaunch(
                target: target,
                trigger: trigger,
                dryRun: dryRun,
                waitForNetwork: waitForNetwork,
                snapshotProvider: snapshotProvider
            )
            return
        }
        Self.appendFileLog("[\(trigger)] performAutoConnect invoked (dryRun=\(dryRun), waitForNetwork=\(waitForNetwork))")

        let initialDecision = XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: snapshotProvider())
        switch initialDecision {
        case .alreadyConnected(let tunName):
            let msg = "[\(trigger)] 星云已处于连接状态（\(tunName) · 172.18.0.1），跳过点击。"
            onLog?(.ok, msg)
            Self.appendFileLog(msg)
            refreshStatus()
            return
        case .alreadyRunning(let appName):
            let msg = "[\(trigger)] 「\(appName)」已在运行，跳过重复启动。"
            onLog?(.ok, msg)
            Self.appendFileLog(msg)
            refreshStatus()
            return
        case .skipConflict(let others):
            let msg = "[\(trigger)] 检测到其它代理运行中（\(others.joined(separator: "、"))），已跳过自动连接星云以防冲突。"
            onLog?(.warn, msg)
            Self.appendFileLog(msg)
            refreshStatus()
            return
        case .skipAlreadyConnecting:
            let msg = "[\(trigger)] 检测到 astral-tun 正在启动连接，跳过重复点击。"
            onLog?(.info, msg)
            Self.appendFileLog(msg)
            refreshStatus()
            return
        case .proceed:
            break
        }

        if dryRun {
            onLog?(.info, "[演练模式 1/3][\(trigger)] 将校验无其它代理冲突且星云未连接。")
            onLog?(.info, "[演练模式 2/3][\(trigger)] 将从托盘/窗口唤醒 /Applications/星云加速器.app 并确认屏幕可见。")
            onLog?(.info, "[演练模式 3/3][\(trigger)] 将通过辅助功能点击主连接按钮并等待 utun + 172.18.0.2 就绪（演练已跳过实际操作）。")
            Self.appendFileLog("[\(trigger)] Dry-run completed without actions")
            return
        }

        guard FileManager.default.fileExists(atPath: XingyunAutoConnectEvaluator.xingyunAppPath) else {
            let msg = "[\(trigger)] 未找到 /Applications/星云加速器.app，无法自动启动。"
            onLog?(.error, msg)
            Self.appendFileLog(msg)
            refreshStatus()
            return
        }

        let trusted = AXIsProcessTrusted()
        accessibilityGranted = trusted
        guard trusted else {
            let msg = "[\(trigger)] 尚未授予「辅助功能」权限（更新应用后需先移除再重加 ProxySwitch），无法自动点击星云连接按钮。"
            onLog?(.warn, msg)
            Self.appendFileLog("[\(trigger)] BLOCKED: AXIsProcessTrusted() == false")
            refreshStatus()
            if waitForNetwork {
                onAccessibilityBlockedAtLogin?()
            }
            return
        }

        isConnecting = true
        refreshStatus()
        onLog?(.info, "[\(trigger)] 开始自动唤醒并连接星云加速器…")
        Self.appendFileLog("[\(trigger)] Starting detached flow")

        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isConnecting = false
                self.refreshStatus()
            }

            let outcome = await Task.detached(priority: .userInitiated) {
                Self.executeAutoConnectFlow(
                    trigger: trigger,
                    waitForNetwork: waitForNetwork,
                    snapshotProvider: snapshotProvider
                )
            }.value

            Self.appendFileLog("[\(trigger)] Outcome(\(outcome.level.rawValue)): \(outcome.message)")
            self.onLog?(outcome.level, outcome.message)
        }
    }

    private func performGenericAutoLaunch(
        target: LoginAutoStartTarget,
        trigger: String,
        dryRun: Bool,
        waitForNetwork: Bool,
        snapshotProvider: @escaping @Sendable () -> NetworkSnapshot
    ) {
        Self.appendFileLog("[\(trigger)] performGenericAutoLaunch target=\(target.name) path=\(target.appPath) dryRun=\(dryRun) waitForNetwork=\(waitForNetwork)")

        let initialDecision = XingyunAutoConnectEvaluator.shouldTriggerGenericAutoLaunch(target: target, snapshot: snapshotProvider())
        switch initialDecision {
        case .alreadyRunning(let appName), .alreadyConnected(let appName):
            let msg = "[\(trigger)] 「\(appName)」已在运行，跳过重复启动。"
            onLog?(.ok, msg)
            Self.appendFileLog(msg)
            refreshStatus()
            return
        case .skipConflict(let others):
            let msg = "[\(trigger)] 检测到其它代理运行中（\(others.joined(separator: "、"))），已跳过自动启动「\(target.name)」以防冲突。"
            onLog?(.warn, msg)
            Self.appendFileLog(msg)
            refreshStatus()
            return
        case .skipAlreadyConnecting, .proceed:
            break
        }

        if Self.isTargetAppRunning(target) {
            let msg = "[\(trigger)] 「\(target.name)」已在运行，跳过重复启动。"
            onLog?(.ok, msg)
            Self.appendFileLog(msg)
            refreshStatus()
            return
        }

        if dryRun {
            onLog?(.info, "[演练模式 1/2][\(trigger)] 将校验无其它代理冲突且「\(target.name)」尚未运行。")
            onLog?(.info, "[演练模式 2/2][\(trigger)] 将启动 \(target.appPath) 并等待主进程就绪（演练已跳过实际启动）。")
            Self.appendFileLog("[\(trigger)] Dry-run completed for generic target \(target.name)")
            return
        }

        guard FileManager.default.fileExists(atPath: target.appPath) else {
            let msg = "[\(trigger)] 未找到「\(target.name)」（\(target.appPath)），无法自动启动。"
            onLog?(.error, msg)
            Self.appendFileLog(msg)
            refreshStatus()
            return
        }

        isConnecting = true
        refreshStatus()
        onLog?(.info, "[\(trigger)] 正在自动启动「\(target.name)」…")

        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isConnecting = false
                self.refreshStatus()
            }

            let outcome = await Task.detached(priority: .userInitiated) {
                Self.executeGenericAutoLaunchFlow(
                    target: target,
                    trigger: trigger,
                    waitForNetwork: waitForNetwork,
                    snapshotProvider: snapshotProvider
                )
            }.value

            Self.appendFileLog("[\(trigger)] Outcome(\(outcome.level.rawValue)): \(outcome.message)")
            self.onLog?(outcome.level, outcome.message)
        }
    }

    // MARK: - Detached GUI Automation Flow

    nonisolated private static func executeGenericAutoLaunchFlow(
        target: LoginAutoStartTarget,
        trigger: String,
        waitForNetwork: Bool,
        snapshotProvider: @Sendable () -> NetworkSnapshot
    ) -> (level: SwitchLogEntry.Level, message: String) {
        if waitForNetwork {
            var routeReady = false
            for sec in 0..<20 {
                if hasDefaultIPv4Route() {
                    appendFileLog("[\(trigger)] Default IPv4 route ready after \(sec)s")
                    routeReady = true
                    break
                }
                Thread.sleep(forTimeInterval: 1.0)
            }
            if !routeReady {
                appendFileLog("[\(trigger)] Default IPv4 route timed out after 20s; proceeding to launch \(target.name)")
            }
        }

        switch XingyunAutoConnectEvaluator.shouldTriggerGenericAutoLaunch(target: target, snapshot: snapshotProvider()) {
        case .alreadyRunning(let appName), .alreadyConnected(let appName):
            return (.ok, "[\(trigger)] 「\(appName)」已在运行，跳过重复启动。")
        case .skipConflict(let others):
            return (.warn, "[\(trigger)] 检测到其它代理（\(others.joined(separator: "、"))）正在运行，已中止自动启动「\(target.name)」。")
        case .skipAlreadyConnecting, .proceed:
            break
        }

        if isTargetAppRunning(target) {
            return (.ok, "[\(trigger)] 「\(target.name)」已在运行，跳过重复启动。")
        }

        let res = runCommand("/usr/bin/open", ["-a", target.appPath])
        if res.exitCode != 0 {
            return (.error, "[\(trigger)] 启动「\(target.name)」失败（退出码 \(res.exitCode)），请检查路径 \(target.appPath)。")
        }

        for _ in 0..<16 {
            Thread.sleep(forTimeInterval: 0.5)
            if isTargetAppRunning(target) {
                return (.ok, "[\(trigger)] 已自动启动「\(target.name)」。")
            }
        }
        return (.warn, "[\(trigger)] 已向系统发送启动「\(target.name)」指令，但暂未检测到进程，请点「自启日志」排查。")
    }

    nonisolated private static func isTargetAppRunning(_ target: LoginAutoStartTarget) -> Bool {
        if !target.bundleId.isEmpty {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleId)
            if apps.contains(where: { !$0.isTerminated }) {
                return true
            }
        }
        let targetStd = URL(fileURLWithPath: target.appPath).standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.contains { app in
            guard !app.isTerminated, let url = app.bundleURL else { return false }
            return url.standardizedFileURL.path == targetStd
        }
    }

    nonisolated private static func executeAutoConnectFlow(
        trigger: String,
        waitForNetwork: Bool,
        snapshotProvider: @Sendable () -> NetworkSnapshot
    ) -> (level: SwitchLogEntry.Level, message: String) {
        if waitForNetwork {
            var routeReady = false
            for sec in 0..<30 {
                if hasDefaultIPv4Route() {
                    appendFileLog("[\(trigger)] Default IPv4 route ready after \(sec)s")
                    routeReady = true
                    break
                }
                Thread.sleep(forTimeInterval: 1.0)
            }
            if !routeReady {
                appendFileLog("[\(trigger)] Default IPv4 route timed out after 30s; proceeding")
            }
        }

        switch XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: snapshotProvider()) {
        case .alreadyConnected(let tunName):
            return (.ok, "[\(trigger)] 星云已处于连接状态（\(tunName) · 172.18.0.1），跳过点击。")
        case .alreadyRunning(let appName):
            return (.ok, "[\(trigger)] 「\(appName)」已在运行，跳过重复启动。")
        case .skipConflict(let others):
            return (.warn, "[\(trigger)] 检测到其它代理（\(others.joined(separator: "、"))）正在运行，已中止自动连接星云。")
        case .skipAlreadyConnecting, .proceed:
            break
        }

        let ensured = ensureOnscreenXingyunMainWindow(trigger: trigger, snapshotProvider: snapshotProvider)
        guard let pid = ensured.pid else {
            return (.error, "[\(trigger)] 启动星云加速器超时，未检测到主进程。")
        }

        if let revealedBounds = ensured.bounds {
            appendFileLog("[\(trigger)] Onscreen Xingyun window detected at \(revealedBounds); hydrating WebView 2.5s")
            Thread.sleep(forTimeInterval: 2.5)
        } else {
            appendFileLog("[\(trigger)] Warning: onscreen window still not detected after 3-stage reveal (pid=\(pid))")
        }

        for attempt in 1...3 {
            let decision = XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: snapshotProvider())
            switch decision {
            case .alreadyConnected(let tunName):
                hideXingyunWindow(pid: pid)
                return (.ok, "[\(trigger)] 星云已自动连接并就绪（\(tunName) · 172.18.0.2）。")
            case .alreadyRunning(let appName):
                return (.ok, "[\(trigger)] 「\(appName)」已在运行，跳过重复启动。")
            case .skipConflict(let others):
                return (.warn, "[\(trigger)] 检测到其它代理（\(others.joined(separator: "、"))）接入，已停止自动连接。")
            case .skipAlreadyConnecting:
                appendFileLog("[\(trigger)] attempt \(attempt): astral-tun already spawning; polling without click")
            case .proceed:
                let currentBounds = findOnscreenXingyunMainWindowBounds()
                    ?? ensureOnscreenXingyunMainWindow(trigger: trigger, snapshotProvider: snapshotProvider).bounds

                guard let bounds = currentBounds else {
                    appendFileLog("[\(trigger)] attempt \(attempt): no onscreen window found; skipping blind click")
                    break
                }

                activateApp(pid: pid)
                Thread.sleep(forTimeInterval: 0.65)

                let refreshedBounds = findOnscreenXingyunMainWindowBounds() ?? bounds
                let axTexts = collectStaticTexts(pid: pid)
                if XingyunAutoConnectEvaluator.indicatesAlreadyConnected(texts: axTexts) {
                    appendFileLog("[\(trigger)] attempt \(attempt): AX text indicates Connected; waiting for TUN")
                } else if XingyunAutoConnectEvaluator.indicatesConnecting(texts: axTexts) {
                    appendFileLog("[\(trigger)] attempt \(attempt): AX text indicates Connecting; waiting without click")
                } else {
                    var didPressAX = false
                    if let buttonElement = findConnectCandidateElement(pid: pid, windowBounds: refreshedBounds) {
                        didPressAX = AXUIElementPerformAction(buttonElement, kAXPressAction as CFString) == .success
                        appendFileLog("[\(trigger)] attempt \(attempt): AXPress returned \(didPressAX)")
                        if didPressAX {
                            Thread.sleep(forTimeInterval: 2.0)
                        }
                    }

                    let postPressDecision = XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: snapshotProvider())
                    if case .proceed = postPressDecision {
                        let axTextsAfter = collectStaticTexts(pid: pid)
                        if !XingyunAutoConnectEvaluator.indicatesAlreadyConnected(texts: axTextsAfter),
                           !XingyunAutoConnectEvaluator.indicatesConnecting(texts: axTextsAfter) {
                            let clickPoint = findConnectCandidateCenter(pid: pid, windowBounds: refreshedBounds)
                                ?? XingyunAutoConnectEvaluator.computeConnectButtonPoint(windowBounds: refreshedBounds)
                            appendFileLog("[\(trigger)] attempt \(attempt): CGEvent click at (\(Int(clickPoint.x)), \(Int(clickPoint.y))) in window \(refreshedBounds)")
                            postMouseClickPreservingCursor(at: clickPoint)
                        }
                    }
                }
            }

            // Poll up to 12s (extend +10s once if astral-tun started connecting without double-clicking)
            var extraWaitsUsed = false
            var idx = 0
            while idx < 24 {
                Thread.sleep(forTimeInterval: 0.5)
                let snap = snapshotProvider()
                if let tun = snap.xingyunTunInterface, snap.xingyunDnsReady {
                    hideXingyunWindow(pid: pid)
                    return (.ok, "[\(trigger)] 星云已自动连接并就绪（\(tun.name) · \(tun.ipv4 ?? "172.18.0.1") / DNS 172.18.0.2）。")
                }
                let astralRunning = snap.appStatuses.first(where: { $0.profile.id == "xingyun" })?.corePids.isEmpty == false
                if astralRunning && !extraWaitsUsed && idx >= 20 {
                    extraWaitsUsed = true
                    appendFileLog("[\(trigger)] attempt \(attempt): astral-tun detected; extending poll")
                    idx -= 20
                }
                idx += 1
            }

            if attempt < 3 {
                Thread.sleep(forTimeInterval: 2.0)
            }
        }

        return (.warn, "[\(trigger)] 已唤醒星云并尝试自动连接，但 TUN 暂未就绪，请点「自启日志」排查或检查星云节点。")
    }

    nonisolated private static func ensureOnscreenXingyunMainWindow(
        trigger: String,
        snapshotProvider: @Sendable () -> NetworkSnapshot
    ) -> (pid: pid_t?, bounds: CGRect?) {
        // Stage 1: standard open -a (brings frontmost if supported, or launches fresh)
        _ = runCommand("/usr/bin/open", ["-a", XingyunAutoConnectEvaluator.xingyunAppPath])
        for _ in 0..<7 {
            Thread.sleep(forTimeInterval: 0.5)
            let pid = findXingyunPid()
            if let bounds = findOnscreenXingyunMainWindowBounds(), pid != nil {
                appendFileLog("[\(trigger)] Stage 1 open -a succeeded")
                return (pid, bounds)
            }
        }

        guard let pid = findXingyunPid() else {
            return (nil, nil)
        }

        // Stage 2: reveal hidden tray-only --autostart instance via menu bar item / AXExtrasMenuBar
        appendFileLog("[\(trigger)] Stage 2 revealing tray-hidden Xingyun window (pid=\(pid))")
        if revealXingyunWindowViaTray(pid: pid) {
            if let bounds = findOnscreenXingyunMainWindowBounds() {
                appendFileLog("[\(trigger)] Stage 2 tray reveal succeeded")
                return (pid, bounds)
            }
        }

        // Stage 3: only if confirmed disconnected, restart tray-hidden --autostart instance cleanly without --autostart
        if case .proceed = XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: snapshotProvider()) {
            appendFileLog("[\(trigger)] Stage 3 restarting tray-only Xingyun without --autostart")
            terminateXingyunProcess(pid: pid)
            for _ in 0..<8 {
                Thread.sleep(forTimeInterval: 0.5)
                if findXingyunPid() == nil { break }
            }
            _ = runCommand("/usr/bin/open", ["-a", XingyunAutoConnectEvaluator.xingyunAppPath])
            for _ in 0..<16 {
                Thread.sleep(forTimeInterval: 0.5)
                if let newPid = findXingyunPid(), let bounds = findOnscreenXingyunMainWindowBounds() {
                    appendFileLog("[\(trigger)] Stage 3 fresh launch revealed window (newPid=\(newPid))")
                    return (newPid, bounds)
                }
            }
        }

        return (findXingyunPid(), findOnscreenXingyunMainWindowBounds())
    }

    nonisolated private static func hasDefaultIPv4Route() -> Bool {
        let out = runCommand("/usr/sbin/netstat", ["-rn", "-f", "inet"]).stdout
        return out.split(separator: "\n").contains { line in
            line.trimmingCharacters(in: .whitespaces).hasPrefix("default ")
        }
    }

    nonisolated private static func findXingyunPid() -> pid_t? {
        NSRunningApplication
            .runningApplications(withBundleIdentifier: XingyunAutoConnectEvaluator.xingyunBundleId)
            .first(where: { !$0.isTerminated })?.processIdentifier
    }

    nonisolated private static func activateApp(pid: pid_t) {
        DispatchQueue.main.sync {
            if let app = NSRunningApplication(processIdentifier: pid) {
                app.unhide()
                _ = app.activate(options: [.activateAllWindows])
            }
        }
    }

    nonisolated private static func terminateXingyunProcess(pid: pid_t) {
        DispatchQueue.main.sync {
            _ = NSRunningApplication(processIdentifier: pid)?.terminate()
        }
    }

    nonisolated private static func hideXingyunWindow(pid: pid_t) {
        DispatchQueue.main.async {
            NSRunningApplication(processIdentifier: pid)?.hide()
        }
    }

    nonisolated private static func findOnscreenXingyunMainWindowBounds() -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        for info in list {
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let layer = info[kCGWindowLayer as String] as? Int ?? -1
            let onScreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? true
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            if XingyunAutoConnectEvaluator.isOnscreenXingyunMainWindow(
                owner: owner,
                layer: layer,
                isOnscreen: onScreen,
                bounds: rect
            ) {
                return rect
            }
        }
        return nil
    }

    nonisolated private static func findXingyunTrayIconBounds() -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  owner == "星云加速器",
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 25,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 16, rect.width <= 64,
                  rect.height >= 16, rect.height <= 48 else {
                continue
            }
            return rect
        }
        return nil
    }

    nonisolated private static func revealXingyunWindowViaTray(pid: pid_t) -> Bool {
        let appEl = AXUIElementCreateApplication(pid)
        var extrasRef: CFTypeRef?
        var trayItems: [AXUIElement] = []

        if AXUIElementCopyAttributeValue(appEl, "AXExtrasMenuBar" as CFString, &extrasRef) == .success,
           let extrasRef {
            let extrasBar = unsafeBitCast(extrasRef, to: AXUIElement.self)
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(extrasBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let items = childrenRef as? [AXUIElement] {
                trayItems = items
            }
        }

        if let firstItem = trayItems.first {
            _ = AXUIElementPerformAction(firstItem, kAXPressAction as CFString)
            Thread.sleep(forTimeInterval: 0.45)
            if findOnscreenXingyunMainWindowBounds() != nil {
                return true
            }
            var menuChildrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(firstItem, kAXChildrenAttribute as CFString, &menuChildrenRef) == .success,
               let subMenus = menuChildrenRef as? [AXUIElement],
               pressShowMenuItem(in: subMenus) {
                Thread.sleep(forTimeInterval: 0.8)
                if findOnscreenXingyunMainWindowBounds() != nil {
                    return true
                }
            }
        }

        if let trayBounds = findXingyunTrayIconBounds() {
            let trayPoint = CGPoint(x: trayBounds.midX, y: trayBounds.midY)
            postMouseClickPreservingCursor(at: trayPoint)
            Thread.sleep(forTimeInterval: 0.45)
            if findOnscreenXingyunMainWindowBounds() != nil {
                return true
            }
            if pressShowMenuItem(in: [appEl]) {
                Thread.sleep(forTimeInterval: 0.8)
                return findOnscreenXingyunMainWindowBounds() != nil
            }
        }

        return false
    }

    nonisolated private static func pressShowMenuItem(in roots: [AXUIElement]) -> Bool {
        for element in flattenAXTree(roots: roots, maxDepth: 5) {
            let role = axStringAttr(element, kAXRoleAttribute as CFString) ?? ""
            guard role == (kAXMenuItemRole as String) else { continue }
            let title = (axStringAttr(element, kAXTitleAttribute as CFString) ?? "").lowercased()
            if title.contains("显示窗口") || title.contains("显示") || title.contains("打开") || title.contains("show") || title.contains("open") {
                return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            }
        }
        return false
    }

    nonisolated static func readVisibleXingyunNodeName(guiPids: [Int32]) -> String? {
        guard AXIsProcessTrusted(),
              let pid = guiPids.first,
              findOnscreenXingyunMainWindowBounds() != nil else {
            return nil
        }
        let texts = collectStaticTexts(pid: pid)
        return XingyunNodeEvaluator.extractWindowNodeName(from: texts)
    }

    nonisolated private static func collectStaticTexts(pid: pid_t) -> [String] {
        let appEl = AXUIElementCreateApplication(pid)
        let elements = flattenAXTree(roots: [appEl], maxDepth: 9)
        var texts: [String] = []
        for el in elements {
            for attr in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                if let val = axStringAttr(el, attr as CFString), !val.isEmpty {
                    texts.append(val)
                }
            }
        }
        return texts
    }

    nonisolated private static func findConnectCandidateElement(pid: pid_t, windowBounds: CGRect) -> AXUIElement? {
        let appEl = AXUIElementCreateApplication(pid)
        let elements = flattenAXTree(roots: [appEl], maxDepth: 10)

        for el in elements {
            let role = axStringAttr(el, kAXRoleAttribute as CFString) ?? ""
            guard role == (kAXButtonRole as String) || role == (kAXGroupRole as String) || role == "AXLink" else {
                continue
            }
            guard let frame = axFrame(of: el),
                  XingyunAutoConnectEvaluator.isConnectButtonCandidateFrame(frame, in: windowBounds) else {
                continue
            }
            let combined = [
                axStringAttr(el, kAXTitleAttribute as CFString),
                axStringAttr(el, kAXDescriptionAttribute as CFString),
                axStringAttr(el, kAXValueAttribute as CFString),
            ]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()

            if combined.contains("disconnect") || combined.contains("断开")
                || combined.contains("smart") || combined.contains("auto start") {
                continue
            }
            return el
        }
        return nil
    }

    nonisolated private static func findConnectCandidateCenter(pid: pid_t, windowBounds: CGRect) -> CGPoint? {
        guard let el = findConnectCandidateElement(pid: pid, windowBounds: windowBounds),
              let frame = axFrame(of: el) else {
            return nil
        }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    nonisolated private static func flattenAXTree(roots: [AXUIElement], maxDepth: Int) -> [AXUIElement] {
        var result: [AXUIElement] = []
        var queue: [(AXUIElement, Int)] = roots.map { ($0, 0) }
        var visited = 0
        while !queue.isEmpty && visited < 300 {
            let (node, depth) = queue.removeFirst()
            result.append(node)
            visited += 1
            guard depth < maxDepth else { continue }
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(40) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return result
    }

    nonisolated private static func axStringAttr(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success, let str = ref as? String else {
            return nil
        }
        return str
    }

    nonisolated private static func axFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        let axPos = unsafeBitCast(posVal, to: AXValue.self)
        let axSize = unsafeBitCast(sizeVal, to: AXValue.self)
        guard AXValueGetValue(axPos, .cgPoint, &point),
              AXValueGetValue(axSize, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    nonisolated private static func postMouseClickPreservingCursor(at point: CGPoint) {
        let previousLocation = CGEvent(source: nil)?.location
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(45_000)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(65_000)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        if let previousLocation {
            usleep(45_000)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: previousLocation, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
    }

    nonisolated private static func appendFileLog(_ message: String) {
        let url = XingyunAutoConnectEvaluator.autostartLogURL()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = (attrs[.size] as? NSNumber)?.intValue,
               size > 65_536,
               let existing = try? Data(contentsOf: url),
               existing.count > 32_768 {
                let tail = Data(existing.suffix(32_768))
                try tail.write(to: url, options: .atomic)
            }
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime]
            let line = "[\(fmt.string(from: Date()))] \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            if fm.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            // Ignore log write failure so automation never aborts
        }
    }

    nonisolated private static func runCommand(_ executable: String, _ arguments: [String]) -> (exitCode: Int32, stdout: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do {
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, "")
        }
    }
}
