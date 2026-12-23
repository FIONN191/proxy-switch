import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var engine: SwitchEngine!
    private var updater: UpdateManager!
    private var xingyunAutoStart: XingyunAutoStartManager!
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var mainWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private let isLoginLaunch = CommandLine.arguments.contains("--login-launch")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        engine = SwitchEngine()
        updater = UpdateManager(startAutoCheck: true)
        updater.onLog = { [weak engine] level, msg in
            engine?.appendLog(level, msg)
        }
        updater.onUpdateAvailable = { [weak self] _ in
            guard let self else { return }
            self.showMainWindow()
        }
        xingyunAutoStart = XingyunAutoStartManager(startObserving: true)
        xingyunAutoStart.onLog = { [weak engine] level, msg in
            engine?.appendLog(level, msg)
        }
        xingyunAutoStart.onAccessibilityBlockedAtLogin = { [weak self] in
            self?.showMainWindow()
        }
        engine.onXingyunLaunchedReadyForAutoConnect = { [weak self] in
            guard let self,
                  self.xingyunAutoStart.autoStartAndConnectEnabled,
                  self.xingyunAutoStart.selectedTarget.isXingyun,
                  self.xingyunAutoStart.accessibilityGranted else { return }
            let ignoreIdle = self.engine.ignoreIdleAntify
            self.xingyunAutoStart.performAutoConnect(
                trigger: "切换星云",
                dryRun: false,
                waitForNetwork: false,
                snapshotProvider: {
                    SystemProbe.collect(installedApps: ProxyCatalog.installedApps(), ignoreIdleAntify: ignoreIdle)
                }
            )
        }

        setupStatusItem()
        setupMainWindow()
        bindStatusTitle()

        if !isLoginLaunch {
            mainWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        if isLoginLaunch && xingyunAutoStart.autoStartAndConnectEnabled {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard let self, self.xingyunAutoStart.autoStartAndConnectEnabled else { return }
                let ignoreIdle = self.engine.ignoreIdleAntify
                self.xingyunAutoStart.performAutoConnect(
                    trigger: "开机自启",
                    dryRun: false,
                    waitForNetwork: true,
                    snapshotProvider: {
                        SystemProbe.collect(installedApps: ProxyCatalog.installedApps(), ignoreIdleAntify: ignoreIdle)
                    }
                )
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        xingyunAutoStart?.refreshStatus()
        updater?.checkIfStaleOnActivate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            updateStatusButton(engine.snapshot)
        }

        popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 345, height: 525)
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                engine: engine,
                updater: updater,
                onOpenMainWindow: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.showMainWindow()
                },
                onQuitApp: {
                    NSApp.terminate(nil)
                }
            )
        )
    }

    private func setupMainWindow() {
        let rootView = MainWindowView(engine: engine, updater: updater, xingyunAutoStart: xingyunAutoStart)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 830),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "proxy(switch) — 代理切换与 Claude 防封控制台"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.center()
        win.delegate = self
        win.contentViewController = hosting
        self.mainWindow = win
    }

    private func bindStatusTitle() {
        Publishers.CombineLatest(engine.$snapshot, updater.$state)
            .receive(on: RunLoop.main)
            .sink { [weak self] snap, _ in
                self?.updateStatusButton(snap)
            }
            .store(in: &cancellables)
    }

    private func updateStatusButton(_ snap: NetworkSnapshot) {
        guard let button = statusItem.button else { return }
        let dot: String
        switch snap.verdict {
        case .claudeSafe: dot = "🟢"
        case .generalProtected: dot = "🔵"
        case .generalUnprotected: dot = "🟡"
        case .directClean: dot = "⚪"
        case .conflict, .attention: dot = "🔴"
        }
        let updateBadge = updater?.hasMenuBarIndicator == true ? " ↑" : ""
        button.title = "\(dot) \(snap.verdict.shortBadge)\(updateBadge)"
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            engine.refreshNow()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func showMainWindow() {
        if mainWindow == nil {
            setupMainWindow()
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
private func makeSanitizedDemoEngine() -> SwitchEngine {
    let demoApps = ProxyCatalog.installedApps().isEmpty
        ? Array(ProxyCatalog.allApps.prefix(8))
        : ProxyCatalog.installedApps()

    let demoPinned = PinnedXingyunNode(
        label: "Australia-Residential 1",
        expectedIP: "203.0.113.42",
        expectedSubnet24: "203.0.113.",
        expectedCountryCode: "AU",
        expectedASN: 64512,
        expectedOrg: "Example Residential ISP",
        expectedWindowNodeName: "Australia-Residential 1",
        pinnedAt: Date()
    )
    let demoObs = XingyunExitObservation(
        ip: "203.0.113.42",
        countryCode: "AU",
        country: "Australia",
        city: "Sydney",
        asn: 64512,
        org: "Example Residential ISP",
        windowNodeName: "Australia-Residential 1",
        routeEpoch: "demo",
        observedAt: Date()
    )
    let demoNodeCheck = XingyunNodeCheckStatus(
        verdict: .matched,
        enforceLock: true,
        pinnedNode: demoPinned,
        observed: demoObs,
        reason: "已命中专属节点（IP 精确匹配）"
    )

    let demoInput = EvaluationInput(
        timestamp: Date(),
        installedApps: demoApps,
        runningGuiBundleIds: [
            "com.locklayertech.astral-win": [1024],
            "com.lester.Antify": [1098],
            "com.anthropic.claudefordesktop": [4096],
        ],
        processRecords: [
            ProcessRecord(pid: 1025, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun"),
            ProcessRecord(pid: 312, comm: "clash-verge-service", fullCommand: "clash-verge-service"),
            ProcessRecord(pid: 315, comm: "PangeaDaemon", fullCommand: "PangeaDaemon"),
        ],
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun4", ipv4: "172.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(
            httpEnabled: false,
            httpsEnabled: false,
            socksEnabled: false,
            pacEnabled: false,
            httpHost: "",
            httpPort: 0,
            socksHost: "",
            socksPort: 0
        ),
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(
            pfAnchorInstalled: true,
            clashVergeRejectCount: 10,
            flClashRejectCount: 10,
            shadowrocket: ShadowrocketStatus(
                routingMethod: "Config",
                currentRuleFile: "防止 DNS+WEBRTC 泄露.conf",
                claudeModuleRejectCount: 8
            )
        ),
        antifyIsIdle: true,
        ignoreIdleAntify: true,
        xingyunNodeCheck: demoNodeCheck
    )
    let demoSnap = SnapshotEvaluator.evaluate(input: demoInput)
    let engine = SwitchEngine(
        installedApps: demoApps,
        executor: MockSystemExecutor(),
        snapshotProvider: { _, _ in demoSnap },
        startPolling: false
    )
    engine.dryRunMode = false
    engine.logs = [
        SwitchLogEntry(time: Date(), level: .ok, message: "星云 utun4 (172.18.0.1) 与 DNS (172.18.0.2) 已就绪，可安全使用 Claude。"),
        SwitchLogEntry(time: Date().addingTimeInterval(-120), level: .info, message: "[演练模式 4/4] 校验 Clash Verge 全局 10 条 REJECT 规则通过。"),
        SwitchLogEntry(time: Date().addingTimeInterval(-360), level: .info, message: "监控已启动，检测到 \(demoApps.count) 个已安装代理软件。"),
    ]
    return engine
}

@MainActor
private func renderSwiftUIViewToPNG<V: View>(_ view: V, width: CGFloat, fixedHeight: CGFloat?, outFile: URL) -> Bool {
    let sizedView: AnyView = fixedHeight.map { AnyView(view.frame(width: width, height: $0)) }
        ?? AnyView(view.frame(width: width).fixedSize(horizontal: false, vertical: true))
    let hosting = NSHostingController(rootView: sizedView)
    hosting.view.layoutSubtreeIfNeeded()
    let height = fixedHeight ?? max(hosting.view.fittingSize.height, 120)
    hosting.view.frame = NSRect(x: 0, y: 0, width: width, height: height)

    let win = NSWindow(
        contentRect: NSRect(x: -10000, y: -10000, width: width, height: height),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    win.appearance = NSAppearance(named: .aqua)
    win.backgroundColor = .clear
    win.isOpaque = false
    win.contentViewController = hosting
    win.setContentSize(NSSize(width: width, height: height))
    win.orderBack(nil)

    hosting.view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    hosting.view.layoutSubtreeIfNeeded()

    let scale = 2
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(width) * scale,
        pixelsHigh: Int(height) * scale,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        win.orderOut(nil)
        return false
    }
    rep.size = NSSize(width: width, height: height)
    hosting.view.cacheDisplay(in: hosting.view.bounds, to: rep)
    win.orderOut(nil)

    guard let png = rep.representation(using: .png, properties: [:]) else {
        return false
    }
    do {
        try png.write(to: outFile)
        return true
    } catch {
        return false
    }
}

let args = CommandLine.arguments
if args.contains("--dump-snapshot") {
    let apps = ProxyCatalog.installedApps()
    let snap = SystemProbe.collect(installedApps: apps, ignoreIdleAntify: true, allowSyncNodeProbe: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    if let data = try? encoder.encode(snap), let text = String(data: data, encoding: .utf8) {
        print(text)
        exit(0)
    }
    exit(1)
} else if let idx = args.firstIndex(of: "--render-screenshots"), idx + 1 < args.count {
    let outDirPath = args[idx + 1]
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let outDir = URL(fileURLWithPath: outDirPath)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let engine = makeSanitizedDemoEngine()
        let demoUpdater = UpdateManager(
            startAutoCheck: false,
            localBuild: LocalBuildInfo(version: "1.0.0", buildCommit: "main", buildTime: "")
        )
        let demoAutoStart = XingyunAutoStartManager.makeSanitizedPreview()
        let clashVerge = engine.installedApps.first(where: { $0.id == "clash-verge" })
            ?? ProxyCatalog.allApps.first(where: { $0.id == "clash-verge" })
        let gate = ClaudeGatePrompt(
            targetApp: clashVerge,
            claudeCliPids: [3096],
            claudeDesktopPids: [],
            tokenMonitorPids: [2048]
        )

        let ok1 = renderSwiftUIViewToPNG(
            MainWindowView(engine: engine, updater: demoUpdater, xingyunAutoStart: demoAutoStart),
            width: 960,
            fixedHeight: 830,
            outFile: outDir.appendingPathComponent("desktop-console.png")
        )
        let ok2 = renderSwiftUIViewToPNG(
            MenuBarPopoverView(engine: engine, updater: demoUpdater, onOpenMainWindow: {}, onQuitApp: {}),
            width: 345,
            fixedHeight: nil,
            outFile: outDir.appendingPathComponent("menubar-popover.png")
        )
        let ok3 = renderSwiftUIViewToPNG(
            ClaudeSafetyGateSheet(gate: gate, onConfirm: {}, onCancel: {}),
            width: 470,
            fixedHeight: nil,
            outFile: outDir.appendingPathComponent("claude-safety-gate.png")
        )
        let demoRelease = RemoteReleaseInfo(
            version: "1.0.0",
            buildCommit: "0164760",
            buildTime: "2026-12-17T16:45:28Z",
            dmgUrl: "https://github.com/FIONN191/proxy-switch/releases/latest/download/ProxySwitch-arm64.dmg",
            dmgSha256: "b0c41c04854c643fbfe7d760b069da41ac44dbab5bdd14f7a32d4b57f18e0be1",
            releaseUrl: "https://github.com/FIONN191/proxy-switch/releases/latest",
            notes: "feat: auto-popup update card & monochrome black-and-white icon"
        )
        let ok4 = renderSwiftUIViewToPNG(
            UpdateAvailableSheet(
                release: demoRelease,
                localVersionLabel: "v1.0.0 (b729b18)",
                state: .available(demoRelease),
                dryRunMode: false,
                onInstall: {},
                onOpenReleases: {},
                onDismiss: {}
            ),
            width: 470,
            fixedHeight: nil,
            outFile: outDir.appendingPathComponent("update-available-card.png")
        )

        if ok1 && ok2 && ok3 && ok4 {
            print("Rendered 4 screenshots to \(outDirPath)")
            exit(0)
        } else {
            fputs("Screenshot rendering failed: \(ok1) \(ok2) \(ok3) \(ok4)\n", stderr)
            exit(1)
        }
    }
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
