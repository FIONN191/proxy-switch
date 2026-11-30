import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

enum AutoConnectDecision: Equatable, Sendable {
    case alreadyConnected(tunName: String)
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

    static func computeConnectButtonPoint(windowBounds: CGRect) -> CGPoint {
        CGPoint(
            x: windowBounds.origin.x + windowBounds.width * 0.50,
            y: windowBounds.origin.y + windowBounds.height * 0.55
        )
    }

    static func indicatesAlreadyConnected(texts: [String]) -> Bool {
        for raw in texts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { continue }
            if trimmed.contains("disconnected") || trimmed.contains("not connected") || trimmed.contains("未连接") {
                continue
            }
            if trimmed == "connected" || trimmed == "已连接" || trimmed.contains("status: connected") {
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

    @Published var autoStartAndConnectEnabled: Bool {
        didSet {
            guard !isPreviewMode else { return }
            userDefaults.set(autoStartAndConnectEnabled, forKey: Self.enabledKey)
            syncLaunchAgent(enabled: autoStartAndConnectEnabled)
        }
    }
    @Published private(set) var launchAgentInstalled: Bool = false
    @Published private(set) var accessibilityGranted: Bool = false
    @Published private(set) var isConnecting: Bool = false
    @Published private(set) var statusDetail: String = ""

    var onLog: ((SwitchLogEntry.Level, String) -> Void)?

    private let isPreviewMode: Bool
    private let userDefaults: UserDefaults
    private let bundleURL: URL

    init(
        startObserving: Bool = true,
        userDefaults: UserDefaults = .standard,
        bundleURL: URL = Bundle.main.bundleURL
    ) {
        self.isPreviewMode = !startObserving
        self.userDefaults = userDefaults
        self.bundleURL = bundleURL
        self.autoStartAndConnectEnabled = userDefaults.bool(forKey: Self.enabledKey)
        if startObserving {
            refreshStatus()
        }
    }

    static func makeSanitizedPreview() -> XingyunAutoStartManager {
        let manager = XingyunAutoStartManager(startObserving: false)
        manager.autoStartAndConnectEnabled = true
        manager.launchAgentInstalled = true
        manager.accessibilityGranted = true
        manager.statusDetail = "已配置登录自启；星云未连接时将自动唤醒并点击连接"
        return manager
    }

    func refreshStatus() {
        guard !isPreviewMode else { return }
        launchAgentInstalled = FileManager.default.fileExists(
            atPath: XingyunAutoConnectEvaluator.launchAgentURL().path
        )
        accessibilityGranted = AXIsProcessTrusted()

        if isConnecting {
            statusDetail = "正在自动唤醒星云并执行安全连接…"
        } else if !accessibilityGranted {
            statusDetail = autoStartAndConnectEnabled
                ? "开机自启已启用，但需先授予「辅助功能」权限才能自动点击连接"
                : "需授予「辅助功能」权限以支持自动点击星云连接按钮"
        } else if autoStartAndConnectEnabled {
            statusDetail = launchAgentInstalled
                ? "已就绪：登录后自动启动并连接星云（已连则自动跳过，不误断开）"
                : "开关已开启，但 LaunchAgent 文件未找到，请重切开关以修复"
        } else {
            statusDetail = "未开启开机自启；开启后将在登录与切回星云时自动点连接"
        }
    }

    func syncLaunchAgent(enabled: Bool) {
        guard !isPreviewMode else { return }
        let plistURL = XingyunAutoConnectEvaluator.launchAgentURL()
        let fm = FileManager.default

        if enabled {
            do {
                try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let appPath = XingyunAutoConnectEvaluator.resolveInstallAppPath(runningBundleURL: bundleURL, fileManager: fm)
                let xml = XingyunAutoConnectEvaluator.renderLaunchAgentPlist(appPath: appPath)
                try xml.write(to: plistURL, atomically: true, encoding: .utf8)
                onLog?(.ok, "已启用星云开机自启并写入 LaunchAgent（将在下次登录时自动拉起）。")
            } catch {
                onLog?(.error, "写入 LaunchAgent 失败：\(error.localizedDescription)")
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
            onLog?(.info, "已关闭星云开机自启并清理 LaunchAgent。")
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
        onLog?(.info, "已打开系统「隐私与安全性 → 辅助功能」，勾选 ProxySwitch 后切回窗口即可生效。")
        refreshStatus()
    }

    func performAutoConnect(
        trigger: String,
        dryRun: Bool,
        waitForNetwork: Bool = false,
        snapshotProvider: @escaping @Sendable () -> NetworkSnapshot
    ) {
        guard !isPreviewMode, !isConnecting else { return }

        let initialDecision = XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: snapshotProvider())
        switch initialDecision {
        case .alreadyConnected(let tunName):
            onLog?(.ok, "[\(trigger)] 星云已处于连接状态（\(tunName) · 172.18.0.1），跳过点击。")
            refreshStatus()
            return
        case .skipConflict(let others):
            onLog?(.warn, "[\(trigger)] 检测到其它代理运行中（\(others.joined(separator: "、"))），已跳过自动连接星云以防冲突。")
            refreshStatus()
            return
        case .skipAlreadyConnecting:
            onLog?(.info, "[\(trigger)] 检测到 astral-tun 正在启动连接，跳过重复点击。")
            refreshStatus()
            return
        case .proceed:
            break
        }

        if dryRun {
            onLog?(.info, "[演练模式 1/3][\(trigger)] 将校验无其它代理冲突且星云未连接。")
            onLog?(.info, "[演练模式 2/3][\(trigger)] 将唤醒 /Applications/星云加速器.app 主窗口并读取状态。")
            onLog?(.info, "[演练模式 3/3][\(trigger)] 将通过辅助功能点击主连接按钮并等待 utun + 172.18.0.2 就绪（演练已跳过实际操作）。")
            return
        }

        guard FileManager.default.fileExists(atPath: XingyunAutoConnectEvaluator.xingyunAppPath) else {
            onLog?(.error, "[\(trigger)] 未找到 /Applications/星云加速器.app，无法自动启动。")
            refreshStatus()
            return
        }

        let trusted = AXIsProcessTrusted()
        accessibilityGranted = trusted
        guard trusted else {
            onLog?(.warn, "[\(trigger)] 尚未授予「辅助功能」权限，无法自动点击星云连接按钮，请先点击「授权辅助功能」。")
            refreshStatus()
            return
        }

        isConnecting = true
        refreshStatus()
        onLog?(.info, "[\(trigger)] 开始自动启动并连接星云加速器…")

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

            self.onLog?(outcome.level, outcome.message)
        }
    }

    // MARK: - Detached GUI Automation Flow

    nonisolated private static func executeAutoConnectFlow(
        trigger: String,
        waitForNetwork: Bool,
        snapshotProvider: @Sendable () -> NetworkSnapshot
    ) -> (level: SwitchLogEntry.Level, message: String) {
        if waitForNetwork {
            for _ in 0..<20 {
                if hasDefaultIPv4Route() { break }
                Thread.sleep(forTimeInterval: 1.0)
            }
        }

        switch XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: snapshotProvider()) {
        case .alreadyConnected(let tunName):
            return (.ok, "[\(trigger)] 星云已处于连接状态（\(tunName) · 172.18.0.1），跳过点击。")
        case .skipConflict(let others):
            return (.warn, "[\(trigger)] 检测到其它代理（\(others.joined(separator: "、"))）正在运行，已中止自动连接星云。")
        case .skipAlreadyConnecting:
            break
        case .proceed:
            break
        }

        _ = runCommand("/usr/bin/open", ["-a", XingyunAutoConnectEvaluator.xingyunAppPath])

        var runningPid: pid_t?
        var targetBounds: CGRect?
        var trayRevealAttempted = false

        for step in 0..<24 {
            Thread.sleep(forTimeInterval: 0.5)
            runningPid = findXingyunPid()
            targetBounds = findXingyunMainWindowBounds()
            if runningPid != nil, targetBounds != nil {
                break
            }
            if step == 5, let pid = runningPid, targetBounds == nil, !trayRevealAttempted {
                trayRevealAttempted = true
                revealXingyunWindowViaTrayIfNeeded(pid: pid)
                _ = runCommand("/usr/bin/open", ["-a", XingyunAutoConnectEvaluator.xingyunAppPath])
            }
        }

        guard let pid = runningPid else {
            return (.error, "[\(trigger)] 启动星云加速器超时，未检测到主进程。")
        }

        for attempt in 1...3 {
            let decision = XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: snapshotProvider())
            switch decision {
            case .alreadyConnected(let tunName):
                hideXingyunWindow(pid: pid)
                return (.ok, "[\(trigger)] 星云已自动连接并就绪（\(tunName) · 172.18.0.2）。")
            case .skipConflict(let others):
                return (.warn, "[\(trigger)] 检测到其它代理（\(others.joined(separator: "、"))）接入，已停止自动连接。")
            case .skipAlreadyConnecting:
                break
            case .proceed:
                if let bounds = targetBounds ?? findXingyunMainWindowBounds() {
                    targetBounds = bounds
                    activateApp(pid: pid)
                    Thread.sleep(forTimeInterval: 0.65)

                    let refreshedBounds = findXingyunMainWindowBounds() ?? bounds
                    let axTexts = collectStaticTexts(pid: pid)
                    if XingyunAutoConnectEvaluator.indicatesAlreadyConnected(texts: axTexts) {
                        // Already connected in UI; wait for tunnel & DNS without clicking
                    } else {
                        var didPressAX = false
                        if let buttonElement = findConnectCandidateElement(pid: pid, windowBounds: refreshedBounds) {
                            didPressAX = AXUIElementPerformAction(buttonElement, kAXPressAction as CFString) == .success
                            if didPressAX {
                                Thread.sleep(forTimeInterval: 2.0)
                            }
                        }
                        if case .proceed = XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: snapshotProvider()) {
                            let axTextsAfter = collectStaticTexts(pid: pid)
                            if !XingyunAutoConnectEvaluator.indicatesAlreadyConnected(texts: axTextsAfter) {
                                let clickPoint: CGPoint
                                if let elementCenter = findConnectCandidateCenter(pid: pid, windowBounds: refreshedBounds) {
                                    clickPoint = elementCenter
                                } else {
                                    clickPoint = XingyunAutoConnectEvaluator.computeConnectButtonPoint(windowBounds: refreshedBounds)
                                }
                                postMouseClickPreservingCursor(at: clickPoint)
                            }
                        }
                    }
                } else {
                    _ = runCommand("/usr/bin/open", ["-a", XingyunAutoConnectEvaluator.xingyunAppPath])
                }
            }

            // Poll up to 10s (extend +10s if astral-tun started connecting without double-clicking)
            var extraWaitsUsed = false
            var idx = 0
            while idx < 20 {
                Thread.sleep(forTimeInterval: 0.5)
                let snap = snapshotProvider()
                if let tun = snap.xingyunTunInterface, snap.xingyunDnsReady {
                    hideXingyunWindow(pid: pid)
                    return (.ok, "[\(trigger)] 星云已自动连接并就绪（\(tun.name) · \(tun.ipv4 ?? "172.18.0.1") / DNS 172.18.0.2）。")
                }
                let astralRunning = snap.appStatuses.first(where: { $0.profile.id == "xingyun" })?.corePids.isEmpty == false
                if astralRunning && !extraWaitsUsed && idx >= 18 {
                    extraWaitsUsed = true
                    idx -= 20
                }
                idx += 1
            }

            if attempt < 3 {
                Thread.sleep(forTimeInterval: 2.0)
            }
        }

        return (.warn, "[\(trigger)] 已唤醒星云并尝试自动连接，但 TUN 暂未就绪，请检查星云账号登录或节点状态。")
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

    nonisolated private static func hideXingyunWindow(pid: pid_t) {
        DispatchQueue.main.async {
            NSRunningApplication(processIdentifier: pid)?.hide()
        }
    }

    nonisolated private static func findXingyunMainWindowBounds() -> CGRect? {
        if let pid = findXingyunPid() {
            let appEl = AXUIElementCreateApplication(pid)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
               let windows = value as? [AXUIElement] {
                for win in windows {
                    if let frame = axFrame(of: win),
                       frame.width >= 260, frame.width <= 440, frame.height >= 480 {
                        return frame
                    }
                }
            }
        }

        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        var fallback: CGRect?
        for info in list {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  owner == "星云加速器",
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 260, rect.width <= 440, rect.height >= 480 else {
                continue
            }
            if let onScreen = info[kCGWindowIsOnscreen as String] as? Bool, onScreen {
                return rect
            }
            if abs(rect.width - 312) < 4 {
                return rect
            }
            if fallback == nil {
                fallback = rect
            }
        }
        return fallback
    }

    nonisolated private static func revealXingyunWindowViaTrayIfNeeded(pid: pid_t) {
        let appEl = AXUIElementCreateApplication(pid)
        var extrasRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, "AXExtrasMenuBar" as CFString, &extrasRef) == .success,
              let extrasRef else {
            return
        }
        let extrasBar = unsafeBitCast(extrasRef, to: AXUIElement.self)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(extrasBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let items = childrenRef as? [AXUIElement],
              let firstItem = items.first else {
            return
        }
        _ = AXUIElementPerformAction(firstItem, kAXPressAction as CFString)
        Thread.sleep(forTimeInterval: 0.4)

        var menuChildrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(firstItem, kAXChildrenAttribute as CFString, &menuChildrenRef) == .success,
           let subMenus = menuChildrenRef as? [AXUIElement] {
            for element in flattenAXTree(roots: subMenus, maxDepth: 4) {
                let role = axStringAttr(element, kAXRoleAttribute as CFString) ?? ""
                guard role == (kAXMenuItemRole as String) else { continue }
                let title = (axStringAttr(element, kAXTitleAttribute as CFString) ?? "").lowercased()
                if title.contains("打开") || title.contains("显示") || title.contains("open") || title.contains("show") {
                    _ = AXUIElementPerformAction(element, kAXPressAction as CFString)
                    return
                }
            }
        }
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
        let centerX = windowBounds.midX
        let targetY = windowBounds.origin.y + windowBounds.height * 0.55

        for el in elements {
            let role = axStringAttr(el, kAXRoleAttribute as CFString) ?? ""
            guard role == (kAXButtonRole as String) || role == (kAXGroupRole as String) || role == "AXLink" else {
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
            if combined.contains("connect") || combined.contains("连接") || combined.contains("加速") {
                if let frame = axFrame(of: el), frame.height >= 40 {
                    return el
                }
            }
            if let frame = axFrame(of: el),
               frame.width >= 80, frame.width <= 200,
               frame.height >= 80, frame.height <= 200,
               abs(frame.midX - centerX) <= 60,
               abs(frame.midY - targetY) <= 95 {
                return el
            }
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
