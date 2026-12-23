import Foundation

func expect(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func makeSampleApps() -> [ProxyAppProfile] {
    ProxyCatalog.allApps.filter { ["xingyun", "clash-verge", "flclash", "antify", "shadowrocket"].contains($0.id) }
}

func testConflictDetection() {
    let apps = makeSampleApps()
    let input = EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: [
            "com.locklayertech.astral-win": [100],
            "io.github.clash-verge-rev.clash-verge-rev": [200],
        ],
        processRecords: [
            ProcessRecord(pid: 101, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun"),
            ProcessRecord(pid: 201, comm: "verge-mihomo", fullCommand: "verge-mihomo"),
        ],
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun4", ipv4: "172.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: false,
        ignoreIdleAntify: true
    )
    let snap = SnapshotEvaluator.evaluate(input: input)
    expect(snap.verdict == .conflict, "xingyun + clash-verge should be .conflict, got \(snap.verdict)")
    expect(snap.conflictAppIds == ["xingyun", "clash-verge"], "conflictAppIds mismatch: \(snap.conflictAppIds)")
    print("PASS: testConflictDetection")
}

func testDormantHelpersAndIdleAntifyNoFalseConflict() {
    let apps = makeSampleApps()
    let input = EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: [
            "com.locklayertech.astral-win": [89096],
            "com.lester.Antify": [90514],
        ],
        processRecords: [
            ProcessRecord(pid: 90420, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun"),
            ProcessRecord(pid: 312, comm: "clash-verge-service", fullCommand: "/Library/PrivilegedHelperTools/.../clash-verge-service"),
            ProcessRecord(pid: 315, comm: "PangeaDaemon", fullCommand: "/Library/Application Support/PangeaVPN/PangeaDaemon"),
        ],
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun4", ipv4: "172.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: true,
        ignoreIdleAntify: true
    )
    let snap = SnapshotEvaluator.evaluate(input: input)
    expect(snap.verdict == .claudeSafe, "xingyun + idle antify + dormant helpers should be .claudeSafe, got \(snap.verdict)")
    expect(snap.conflictAppIds.isEmpty, "Should have no conflictAppIds, got \(snap.conflictAppIds)")
    expect(snap.dormantHelpers.count == 2, "Expected 2 dormant helpers, got \(snap.dormantHelpers.count)")
    print("PASS: testDormantHelpersAndIdleAntifyNoFalseConflict")
}

@MainActor
func testClaudeSafetyGateAndDryRun() {
    let apps = makeSampleApps()
    let mockExec = MockSystemExecutor()
    let clashVerge = apps.first { $0.id == "clash-verge" }!
    let flClash = apps.first { $0.id == "flclash" }!

    let xingyunWithTmSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.locklayertech.astral-win": [100]],
        processRecords: [
            ProcessRecord(pid: 101, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun"),
            ProcessRecord(pid: 500, comm: "Token Monitor", fullCommand: "/Applications/Token Monitor.app/Contents/MacOS/Token Monitor"),
        ],
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun4", ipv4: "172.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))

    let engine = SwitchEngine(
        installedApps: apps,
        executor: mockExec,
        snapshotProvider: { _, _ in xingyunWithTmSnap },
        startPolling: false
    )
    engine.dryRunMode = true

    engine.requestSwitch(to: clashVerge)
    expect(engine.pendingGate != nil, "Gate must open when Token Monitor is running and switching away from xingyun")
    expect(mockExec.actions.isEmpty, "No system action may happen while gate is pending")

    engine.confirmGateAndSwitch()
    expect(engine.pendingGate == nil, "Gate should clear after confirmation")
    expect(mockExec.actions.isEmpty, "Dry-run switch must execute 0 real kills/launches")
    expect(engine.logs.contains { $0.message.contains("[演练模式 4/4]") }, "Dry-run must log simulated step 4/4")

    // Also test non-xingyun switch with no Claude running does NOT trigger gate
    let clashCleanSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["io.github.clash-verge-rev.clash-verge-rev": [200]],
        processRecords: [ProcessRecord(pid: 201, comm: "verge-mihomo", fullCommand: "verge-mihomo")],
        connectedVpnServices: [],
        utunInterfaces: [],
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["192.168.1.1"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    let engine2 = SwitchEngine(
        installedApps: apps,
        executor: mockExec,
        snapshotProvider: { _, _ in clashCleanSnap },
        startPolling: false
    )
    engine2.dryRunMode = true
    engine2.requestSwitch(to: flClash)
    expect(engine2.pendingGate == nil, "Switching clash-verge -> flclash with no Claude running should not open gate")
    expect(mockExec.actions.isEmpty, "Dry-run must execute 0 real actions")
    print("PASS: testClaudeSafetyGateAndDryRun")
}

@MainActor
func testShadowrocketSplitProtectedVerdict() {
    let apps = makeSampleApps()
    let snap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.liguangming.Shadowrocket": [300]],
        processRecords: [],
        connectedVpnServices: ["Shadowrocket"],
        utunInterfaces: [UtunInterfaceInfo(name: "utun5", ipv4: "198.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["198.18.0.2"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(
            pfAnchorInstalled: true,
            clashVergeRejectCount: 10,
            flClashRejectCount: 10,
            shadowrocket: ShadowrocketStatus(routingMethod: "Config", currentRuleFile: "split.conf", claudeModuleRejectCount: 8)
        ),
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(snap.verdict == .generalProtected, "Shadowrocket Config + 8 rules must be .generalProtected, got \(snap.verdict)")
    print("PASS: testShadowrocketSplitProtectedVerdict")
}

@MainActor
func testShadowrocketGlobalProxyUnprotectedVerdict() {
    let apps = makeSampleApps()
    let snap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.liguangming.Shadowrocket": [300]],
        processRecords: [],
        connectedVpnServices: ["Shadowrocket"],
        utunInterfaces: [],
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["223.5.5.5"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(
            pfAnchorInstalled: true,
            clashVergeRejectCount: 10,
            flClashRejectCount: 10,
            shadowrocket: ShadowrocketStatus(routingMethod: "Proxy", currentRuleFile: "split.conf", claudeModuleRejectCount: 8)
        ),
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(snap.verdict == .generalUnprotected, "Shadowrocket Proxy mode must be .generalUnprotected, got \(snap.verdict)")
    print("PASS: testShadowrocketGlobalProxyUnprotectedVerdict")
}

@MainActor
func testShadowrocketAutoConfigAndXingyunGuard() {
    let apps = makeSampleApps()
    let sr = apps.first { $0.id == "shadowrocket" }!

    // 1) Guard: when xingyun is active, activateShadowrocketInApp() must refuse and do ZERO actions
    let mockExecGuard = MockSystemExecutor()
    let xingyunActiveSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.locklayertech.astral-win": [100]],
        processRecords: [ProcessRecord(pid: 101, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun")],
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun4", ipv4: "172.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    let engineGuard = SwitchEngine(installedApps: apps, executor: mockExecGuard, snapshotProvider: { _, _ in xingyunActiveSnap }, startPolling: false)
    engineGuard.activateShadowrocketInApp()
    expect(mockExecGuard.actions.isEmpty, "activateShadowrocketInApp must NOT open URL while xingyun is active")

    // 2) Switching to Shadowrocket from clean state configures Config + module BEFORE launch
    let mockExecSwitch = MockSystemExecutor()
    let cleanSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: [:],
        processRecords: [],
        connectedVpnServices: [],
        utunInterfaces: [],
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["192.168.1.1"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    let engineSwitch = SwitchEngine(installedApps: apps, executor: mockExecSwitch, snapshotProvider: { _, _ in cleanSnap }, startPolling: false)
    engineSwitch.dryRunMode = false
    engineSwitch.autoConfigureShadowrocketSplit = true
    engineSwitch.requestSwitch(to: sr)

    let deadline = Date().addingTimeInterval(3.0)
    while engineSwitch.isSwitching && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    expect(!engineSwitch.isSwitching, "Switch to Shadowrocket should finish within 3s")
    expect(mockExecSwitch.actions == [.configureShadowrocket, .launch(sr.appPath)], "Expected configureShadowrocket before launch, got \(mockExecSwitch.actions)")
    print("PASS: testShadowrocketAutoConfigAndXingyunGuard")
}

func testUpdateEvaluatorComparison() {
    let dmgURL = "https://github.com/FIONN191/proxy-switch/releases/latest/download/ProxySwitch-arm64.dmg"
    let dummySha = String(repeating: "a", count: 64)

    // 1. Same version + same commit -> false even if CI time is newer
    let sameCommitLocal = LocalBuildInfo(version: "1.0.0", buildCommit: "866b7f6", buildTime: "2026-11-28T09:00:00Z")
    let sameCommitRemote = RemoteReleaseInfo(version: "1.0.0", buildCommit: "866b7f6", buildTime: "2026-11-28T09:10:00Z", dmgUrl: dmgURL, dmgSha256: dummySha, releaseUrl: nil, notes: nil)
    expect(!UpdateEvaluator.isUpdateAvailable(local: sameCommitLocal, remote: sameCommitRemote), "Same commit must not trigger false update")

    // 2. Same version + different commit + newer buildTime -> true
    let newerRemote = RemoteReleaseInfo(version: "1.0.0", buildCommit: "deadbee", buildTime: "2026-11-28T10:00:00Z", dmgUrl: dmgURL, dmgSha256: dummySha, releaseUrl: nil, notes: nil)
    expect(UpdateEvaluator.isUpdateAvailable(local: sameCommitLocal, remote: newerRemote), "Newer remote commit + timestamp must offer update")

    // 3. Same version + different commit + older remote buildTime (local dev build ahead of CI) -> false
    let olderRemote = RemoteReleaseInfo(version: "1.0.0", buildCommit: "1111111", buildTime: "2026-11-28T08:00:00Z", dmgUrl: dmgURL, dmgSha256: dummySha, releaseUrl: nil, notes: nil)
    expect(!UpdateEvaluator.isUpdateAvailable(local: sameCommitLocal, remote: olderRemote), "Older remote buildTime must not offer downgrade")

    // 4. Higher semver vs lower semver
    let higherSemver = RemoteReleaseInfo(version: "1.1.0", buildCommit: "866b7f6", buildTime: "2026-11-28T08:00:00Z", dmgUrl: dmgURL, dmgSha256: dummySha, releaseUrl: nil, notes: nil)
    expect(UpdateEvaluator.isUpdateAvailable(local: sameCommitLocal, remote: higherSemver), "Higher semver must offer update")

    let lowerSemver = RemoteReleaseInfo(version: "0.9.9", buildCommit: "deadbee", buildTime: "2026-11-29T00:00:00Z", dmgUrl: dmgURL, dmgSha256: dummySha, releaseUrl: nil, notes: nil)
    expect(!UpdateEvaluator.isUpdateAvailable(local: sameCommitLocal, remote: lowerSemver), "Lower semver must not offer update")

    // 5. Unknown local build without commit/time vs valid CI build -> true
    let legacyLocal = LocalBuildInfo(version: "1.0.0", buildCommit: "unknown", buildTime: "")
    expect(UpdateEvaluator.isUpdateAvailable(local: legacyLocal, remote: newerRemote), "Legacy build without metadata should update to tracked CI build")
    print("PASS: testUpdateEvaluatorComparison")
}

func testUpdateEvaluatorSHA256() {
    let payload = Data("proxy-switch-dmg-payload".utf8)
    let hex = UpdateEvaluator.sha256Hex(data: payload)
    expect(hex.count == 64, "SHA-256 hex length must be 64, got \(hex.count)")
    expect(UpdateEvaluator.verifySHA256(data: payload, expectedHex: "  \(hex.uppercased()) \n"), "verifySHA256(data:) must handle whitespace & uppercase")
    expect(!UpdateEvaluator.verifySHA256(data: Data("tampered".utf8), expectedHex: hex), "Tampered payload must fail SHA-256")
    expect(!UpdateEvaluator.verifySHA256(data: payload, expectedHex: "not-hex"), "Malformed SHA-256 must fail")

    let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("proxyswitch-sha-test-\(UUID().uuidString).bin")
    defer { try? FileManager.default.removeItem(at: tmpURL) }
    try! payload.write(to: tmpURL)

    expect(try! UpdateEvaluator.verifySHA256(fileURL: tmpURL, expectedHex: hex), "verifySHA256(fileURL:) must pass on matching file")
    expect(!(try! UpdateEvaluator.verifySHA256(fileURL: tmpURL, expectedHex: String(repeating: "0", count: 64))), "verifySHA256(fileURL:) must fail on wrong digest")
    print("PASS: testUpdateEvaluatorSHA256")
}

func testDynamicXingyunUtunDetection() {
    let apps = makeSampleApps()
    let baseUtuns: [UtunInterfaceInfo] = (0...5).map { UtunInterfaceInfo(name: "utun\($0)", ipv4: nil, isUp: true) }

    // 1) Link-local utun0..utun5 + Xingyun on utun6 (172.18.0.1) -> .claudeSafe
    let dynamicSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.locklayertech.astral-win": [1915]],
        processRecords: [ProcessRecord(pid: 2401, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun")],
        connectedVpnServices: [],
        utunInterfaces: baseUtuns + [UtunInterfaceInfo(name: "utun6", ipv4: "172.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(dynamicSnap.verdict == .claudeSafe, "Xingyun on utun6 must be .claudeSafe, got \(dynamicSnap.verdict)")
    expect(dynamicSnap.xingyunTunUp, "xingyunTunUp must be true for utun6 (172.18.0.1)")
    expect(dynamicSnap.xingyunTunInterface?.name == "utun6", "Expected utun6, got \(String(describing: dynamicSnap.xingyunTunInterface?.name))")
    expect(dynamicSnap.detailMessage.contains("utun6 (172.18.0.1)"), "Expected detailMessage to mention utun6 (172.18.0.1)")
    expect(dynamicSnap.activeIPv4UtunInterfaces.count == 1, "Only IPv4 TUN interfaces should be counted as active proxy TUNs")

    // 2) Only link-local utun0..utun5 without 172.18.x -> .attention
    let missingTunSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.locklayertech.astral-win": [1915]],
        processRecords: [ProcessRecord(pid: 2401, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun")],
        connectedVpnServices: [],
        utunInterfaces: baseUtuns,
        systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(missingTunSnap.verdict == .attention, "Missing 172.18.x TUN must still report .attention")
    expect(!missingTunSnap.xingyunTunUp, "xingyunTunUp must be false when no utun carries 172.18.x")
    expect(missingTunSnap.activeIPv4UtunInterfaces.isEmpty, "Link-local utuns must not appear in activeIPv4UtunInterfaces")
    print("PASS: testDynamicXingyunUtunDetection")
}

func testXingyunLaunchAgentPlistAndPath() {
    let appPath = "/Applications/ProxySwitch.app"
    let xml = XingyunAutoConnectEvaluator.renderLaunchAgentPlist(appPath: appPath)
    expect(xml.contains("<string>io.github.fionn191.proxyswitch</string>"), "LaunchAgent label must match")
    expect(xml.contains("<string>--login-launch</string>"), "LaunchAgent must pass --login-launch arg")
    expect(xml.contains("<key>RunAtLoad</key>\n  <true/>"), "LaunchAgent must set RunAtLoad = true")
    expect(xml.contains("<string>Aqua</string>"), "LaunchAgent must target Aqua session")

    let escaped = XingyunAutoConnectEvaluator.renderLaunchAgentPlist(appPath: "/tmp/App & <Test>.app")
    expect(escaped.contains("/tmp/App &amp; &lt;Test&gt;.app"), "App path in plist must be XML escaped")

    let dmgBundle = URL(fileURLWithPath: "/Volumes/ProxySwitch/ProxySwitch.app")
    let resolved = XingyunAutoConnectEvaluator.resolveInstallAppPath(runningBundleURL: dmgBundle)
    expect(resolved == "/Applications/ProxySwitch.app", "DMG mounted bundle must resolve to /Applications/ProxySwitch.app")

    let customHome = URL(fileURLWithPath: "/tmp/test-home")
    let launchURL = XingyunAutoConnectEvaluator.launchAgentURL(homeDirectory: customHome)
    expect(launchURL.path == "/tmp/test-home/Library/LaunchAgents/io.github.fionn191.proxyswitch.plist", "Unexpected LaunchAgent path: \(launchURL.path)")
    print("PASS: testXingyunLaunchAgentPlistAndPath")
}

func testXingyunAutoConnectSafetyGuards() {
    let apps = makeSampleApps()
    let protection = ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10)
    let cleanProxy = SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0)

    // 1. Already connected -> .alreadyConnected (never toggle/disconnect!)
    let connectedSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.locklayertech.astral-win": [100]],
        processRecords: [ProcessRecord(pid: 101, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun")],
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun6", ipv4: "172.18.0.1", isUp: true)],
        systemProxy: cleanProxy,
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: protection,
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: connectedSnap) == .alreadyConnected(tunName: "utun6"), "Must skip when already connected")

    // 2. Other proxy active -> .skipConflict
    let conflictSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["io.github.clash-verge-rev.clash-verge-rev": [200]],
        processRecords: [ProcessRecord(pid: 201, comm: "verge-mihomo", fullCommand: "verge-mihomo")],
        connectedVpnServices: [],
        utunInterfaces: [],
        systemProxy: cleanProxy,
        dnsServers: ["192.168.1.1"],
        anthropicSockets: [],
        protection: protection,
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: conflictSnap) == .skipConflict(otherAppNames: ["Clash Verge"]), "Must skip when Clash Verge is running")

    // 3. astral-tun already spawning without TUN yet -> .skipAlreadyConnecting
    let connectingSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.locklayertech.astral-win": [100]],
        processRecords: [ProcessRecord(pid: 101, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun")],
        connectedVpnServices: [],
        utunInterfaces: [],
        systemProxy: cleanProxy,
        dnsServers: ["192.168.1.1"],
        anthropicSockets: [],
        protection: protection,
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: connectingSnap) == .skipAlreadyConnecting, "Must skip duplicate click while astral-tun is starting")

    // 4. Disconnected & idle -> .proceed
    let idleSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.locklayertech.astral-win": [100]],
        processRecords: [],
        connectedVpnServices: [],
        utunInterfaces: [],
        systemProxy: cleanProxy,
        dnsServers: ["192.168.1.1"],
        anthropicSockets: [],
        protection: protection,
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(XingyunAutoConnectEvaluator.shouldTriggerAutoConnect(snapshot: idleSnap) == .proceed, "Should proceed when clean & disconnected")

    // 5. Text guard & center math
    expect(XingyunAutoConnectEvaluator.indicatesAlreadyConnected(texts: ["Node Selection", "Status: Connected"]), "Must recognize Connected text")
    expect(!XingyunAutoConnectEvaluator.indicatesAlreadyConnected(texts: ["Status: Disconnected", "未连接"]), "Must not treat Disconnected as Connected")
    let pt = XingyunAutoConnectEvaluator.computeConnectButtonPoint(windowBounds: CGRect(x: 100, y: 200, width: 312, height: 576))
    expect(abs(pt.x - 256.0) < 0.01 && abs(pt.y - 516.8) < 0.01, "Connect center point math mismatch: \(pt)")
    print("PASS: testXingyunAutoConnectSafetyGuards")
}

func testOnDemandShadowrocketCacheAndDeferredState() {
    expect(ShadowrocketStatus.deferred.isDeferred, "ShadowrocketStatus.deferred must have isDeferred = true")
    expect(!ShadowrocketStatus.deferred.isProtected, "Deferred ShadowrocketStatus must not claim isProtected")

    let suiteName = "io.github.fionn191.proxyswitch.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    expect(ShadowrocketStatus.loadCached(userDefaults: defaults) == nil, "Fresh defaults must have nil Shadowrocket cache")

    let sample = ShadowrocketStatus(routingMethod: "Config", currentRuleFile: "split.conf", claudeModuleRejectCount: 8, isDeferred: false)
    ShadowrocketStatus.saveCached(sample, userDefaults: defaults)

    let loaded = ShadowrocketStatus.loadCached(userDefaults: defaults)
    expect(loaded == sample, "Cached ShadowrocketStatus must roundtrip accurately")
    expect(loaded?.isProtected == true, "Loaded Config+8/8 cache must satisfy isProtected")

    // Saving .deferred or .empty must NOT overwrite valid cached state
    ShadowrocketStatus.saveCached(.deferred, userDefaults: defaults)
    ShadowrocketStatus.saveCached(.empty, userDefaults: defaults)
    expect(ShadowrocketStatus.loadCached(userDefaults: defaults) == sample, "Deferred/empty must not clobber valid cache")

    // Default probe must not crash or fail when container probing is disabled
    let protection = SystemProbe.readProtectionLayerStatus(probeShadowrocketContainer: false)
    expect(protection.clashVergeRejectCount >= 0 && protection.flClashRejectCount >= 0, "Non-container protection read must return non-negative counts")
    print("PASS: testOnDemandShadowrocketCacheAndDeferredState")
}

@MainActor
func testClaudeToggleLaunchGuardAndStop() {
    let apps = makeSampleApps()
    let cleanProxy = SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0)
    let protection = ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10)

    // 1. In .claudeSafe state -> launches Desktop and Code directly without guard
    let safeSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.locklayertech.astral-win": [100]],
        processRecords: [ProcessRecord(pid: 101, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun")],
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun6", ipv4: "172.18.0.1", isUp: true)],
        systemProxy: cleanProxy,
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: protection,
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    let execSafe = MockSystemExecutor()
    let engineSafe = SwitchEngine(installedApps: apps, executor: execSafe, snapshotProvider: { _, _ in safeSnap }, startPolling: false)
    engineSafe.requestToggleClaude(.claudeDesktop)
    engineSafe.requestToggleClaude(.claudeCode)
    expect(engineSafe.pendingClaudeLaunchGuard == nil, "Must launch without guard in .claudeSafe")
    expect(execSafe.actions == [.launch("/Applications/Claude.app"), .launchClaudeCode], "Expected Desktop + CLI launches, got \(execSafe.actions)")

    // 2. Outside .claudeSafe (Clash Verge active) -> blocks with guard until confirmForceLaunchClaude()
    let clashSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["io.github.clash-verge-rev.clash-verge-rev": [200]],
        processRecords: [ProcessRecord(pid: 201, comm: "verge-mihomo", fullCommand: "verge-mihomo")],
        connectedVpnServices: [],
        utunInterfaces: [],
        systemProxy: cleanProxy,
        dnsServers: ["192.168.1.1"],
        anthropicSockets: [],
        protection: protection,
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    let execGuard = MockSystemExecutor()
    let engineGuard = SwitchEngine(installedApps: apps, executor: execGuard, snapshotProvider: { _, _ in clashSnap }, startPolling: false)
    engineGuard.requestToggleClaude(.claudeDesktop)
    expect(engineGuard.pendingClaudeLaunchGuard?.target == .claudeDesktop, "Expected launch guard outside .claudeSafe")
    expect(execGuard.actions.isEmpty, "Guarded launch must perform 0 actions before confirmation")
    engineGuard.confirmForceLaunchClaude()
    expect(engineGuard.pendingClaudeLaunchGuard == nil, "Guard must clear after confirm")
    expect(execGuard.actions == [.launch("/Applications/Claude.app")], "Confirming guard must launch Desktop")

    // 3. Stopping running Claude Desktop & Claude Code
    let runningClaudeSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: [
            "com.locklayertech.astral-win": [100],
            "com.anthropic.claudefordesktop": [500],
        ],
        processRecords: [
            ProcessRecord(pid: 101, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun"),
            ProcessRecord(pid: 601, comm: "claude", fullCommand: "/Users/test/.local/bin/claude"),
            ProcessRecord(pid: 602, comm: "claude", fullCommand: "/Users/test/.local/bin/claude"),
        ],
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun6", ipv4: "172.18.0.1", isUp: true)],
        systemProxy: cleanProxy,
        dnsServers: ["172.18.0.2"],
        anthropicSockets: [],
        protection: protection,
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    let execStop = MockSystemExecutor()
    let engineStop = SwitchEngine(installedApps: apps, executor: execStop, snapshotProvider: { _, _ in runningClaudeSnap }, startPolling: false)
    engineStop.requestToggleClaude(.claudeDesktop)
    engineStop.requestToggleClaude(.claudeCode)
    expect(
        execStop.actions == [.terminate(bundleId: "com.anthropic.claudefordesktop", pids: [500]), .sigterm(pid: 601), .sigterm(pid: 602)],
        "Expected terminate + sigterm stops, got \(execStop.actions)"
    )

    // 4. Dry run records 0 actions
    let execDry = MockSystemExecutor()
    let engineDry = SwitchEngine(installedApps: apps, executor: execDry, snapshotProvider: { _, _ in safeSnap }, startPolling: false)
    engineDry.dryRunMode = true
    engineDry.requestToggleClaude(.claudeDesktop)
    engineDry.requestToggleClaude(.claudeCode)
    expect(execDry.actions.isEmpty, "Dry-run must execute 0 actions")
    print("PASS: testClaudeToggleLaunchGuardAndStop")
}

func testXingyunOnscreenWindowAndButtonFilter() {
    let validWindow = CGRect(x: 579, y: 155, width: 312, height: 576)
    expect(
        XingyunAutoConnectEvaluator.isOnscreenXingyunMainWindow(
            owner: "星云加速器",
            layer: 0,
            isOnscreen: true,
            bounds: validWindow
        ),
        "Visible 312x576 layer 0 Xingyun window must match"
    )
    expect(
        !XingyunAutoConnectEvaluator.isOnscreenXingyunMainWindow(
            owner: "星云加速器",
            layer: 0,
            isOnscreen: false,
            bounds: validWindow
        ),
        "Offscreen tray-hidden 312x576 window must NOT match"
    )
    expect(
        !XingyunAutoConnectEvaluator.isOnscreenXingyunMainWindow(
            owner: "星云加速器",
            layer: 0,
            isOnscreen: true,
            bounds: CGRect(x: 0, y: 456, width: 500, height: 500)
        ),
        "500x500 WebKit helper window must NOT match"
    )
    expect(
        !XingyunAutoConnectEvaluator.isOnscreenXingyunMainWindow(
            owner: "星云加速器",
            layer: 0,
            isOnscreen: true,
            bounds: CGRect(x: 0, y: 0, width: 1470, height: 36)
        ),
        "1470x36 menu bar window must NOT match"
    )

    // Button candidate frame check: circular center button vs dropdown vs full window
    let circularBtn = CGRect(x: validWindow.midX - 76, y: validWindow.origin.y + validWindow.height * 0.55 - 76, width: 152, height: 152)
    expect(
        XingyunAutoConnectEvaluator.isConnectButtonCandidateFrame(circularBtn, in: validWindow),
        "Center circular button frame must pass"
    )
    let appSelectionDropdown = CGRect(x: validWindow.origin.x + 16, y: validWindow.origin.y + 125, width: 280, height: 44)
    expect(
        !XingyunAutoConnectEvaluator.isConnectButtonCandidateFrame(appSelectionDropdown, in: validWindow),
        "App Selection dropdown must NOT pass connect button frame filter"
    )
    expect(
        !XingyunAutoConnectEvaluator.isConnectButtonCandidateFrame(validWindow, in: validWindow),
        "Full window frame must NOT pass connect button frame filter"
    )

    // Connecting vs Disconnected text guards
    expect(
        XingyunAutoConnectEvaluator.indicatesConnecting(texts: ["星云加速器 - 正在连接...", "Connecting..."]),
        "Must detect connecting strings"
    )
    expect(
        !XingyunAutoConnectEvaluator.indicatesConnecting(texts: ["星云加速器 - 已断开", "Status: Disconnected"]),
        "Must NOT treat disconnected as connecting"
    )
    print("PASS: testXingyunOnscreenWindowAndButtonFilter")
}

@MainActor
private func testTokenMonitorClaudePollingParserAndAllowRule() {
    let disabledByProviders = """
    {
      "limitsEnabled": true,
      "limitProviders": "codex,antigravity,cursor",
      "claudeCliFallbackEnabled": false,
      "claudePrepaidBalanceEnabled": false
    }
    """.data(using: .utf8)!
    expect(
        !SystemProbe.parseTokenMonitorClaudePollingEnabled(from: disabledByProviders),
        "Removing claude and disabling fallback/prepaid must mark Claude polling disabled"
    )

    let disabledMasterSwitch = """
    {
      "limitsEnabled": false,
      "limitProviders": "claude,antigravity"
    }
    """.data(using: .utf8)!
    expect(
        !SystemProbe.parseTokenMonitorClaudePollingEnabled(from: disabledMasterSwitch),
        "limitsEnabled=false must mark Claude polling disabled"
    )

    let enabledByProvider = """
    {
      "limitsEnabled": true,
      "limitProviders": "claude,antigravity",
      "claudeCliFallbackEnabled": false,
      "claudePrepaidBalanceEnabled": false
    }
    """.data(using: .utf8)!
    expect(
        SystemProbe.parseTokenMonitorClaudePollingEnabled(from: enabledByProvider),
        "Present claude provider must mark Claude polling enabled"
    )

    let enabledByFallback = """
    {
      "limitsEnabled": true,
      "limitProviders": "antigravity",
      "claudeCliFallbackEnabled": true,
      "claudePrepaidBalanceEnabled": false
    }
    """.data(using: .utf8)!
    expect(
        SystemProbe.parseTokenMonitorClaudePollingEnabled(from: enabledByFallback),
        "claudeCliFallbackEnabled=true must conservatively keep Claude polling enabled"
    )

    expect(
        SystemProbe.parseTokenMonitorClaudePollingEnabled(from: Data("not-json".utf8)),
        "Malformed JSON must conservatively default Claude polling enabled"
    )

    let apps = makeSampleApps()
    let baseRecords = [
        ProcessRecord(pid: 201, comm: "verge-mihomo", fullCommand: "verge-mihomo"),
        ProcessRecord(pid: 777, comm: "Token Monitor", fullCommand: "/Applications/Token Monitor.app/Contents/MacOS/Token Monitor"),
    ]

    let allowedSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["io.github.clash-verge-rev.clash-verge-rev": [200]],
        processRecords: baseRecords,
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun3", ipv4: "198.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: true, httpsEnabled: true, socksEnabled: true, pacEnabled: false, httpHost: "127.0.0.1", httpPort: 7897, socksHost: "127.0.0.1", socksPort: 7897),
        dnsServers: [],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: false,
        ignoreIdleAntify: true,
        tokenMonitorClaudePollingEnabled: false
    ))
    expect(allowedSnap.verdict == .generalProtected, "Clash Verge with disabled TM Claude polling should remain generalProtected")
    expect(!allowedSnap.hasClaudeProcessRunning, "hasClaudeProcessRunning must exclude TM when Claude polling is disabled")
    expect(allowedSnap.activeTokenMonitorRiskPids.isEmpty, "activeTokenMonitorRiskPids must be empty when disabled")
    expect(allowedSnap.claudeProcessSummary.contains("仅本地/无Claude"), "Summary should note TM is local/no-Claude")

    let leakBlockedSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["io.github.clash-verge-rev.clash-verge-rev": [200]],
        processRecords: baseRecords,
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun3", ipv4: "198.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: true, httpsEnabled: true, socksEnabled: true, pacEnabled: false, httpHost: "127.0.0.1", httpPort: 7897, socksHost: "127.0.0.1", socksPort: 7897),
        dnsServers: [],
        anthropicSockets: [AnthropicSocketInfo(localAddress: "192.168.1.50.54321", remoteAddress: "160.79.104.10.443", pid: 777, isDirectPhysical: true)],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: false,
        ignoreIdleAntify: true,
        tokenMonitorClaudePollingEnabled: false
    ))
    expect(leakBlockedSnap.verdict == .attention, "Real physical direct Anthropic socket must ALWAYS trigger attention even when TM Claude polling is off")

    let pollingEnabledSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["io.github.clash-verge-rev.clash-verge-rev": [200]],
        processRecords: baseRecords,
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun3", ipv4: "198.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: true, httpsEnabled: true, socksEnabled: true, pacEnabled: false, httpHost: "127.0.0.1", httpPort: 7897, socksHost: "127.0.0.1", socksPort: 7897),
        dnsServers: [],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: false,
        ignoreIdleAntify: true,
        tokenMonitorClaudePollingEnabled: true
    ))
    expect(pollingEnabledSnap.verdict == .attention, "TM with active Claude polling must still trigger attention under non-Xingyun proxy")
    expect(pollingEnabledSnap.activeTokenMonitorRiskPids == [777], "activeTokenMonitorRiskPids must include TM PID when polling enabled")

    let xingyunEngine = SwitchEngine(
        installedApps: apps,
        executor: MockSystemExecutor(),
        snapshotProvider: { _, _ in allowedSnap },
        startPolling: false
    )
    xingyunEngine.dryRunMode = true
    xingyunEngine.requestSwitch(to: nil)
    expect(xingyunEngine.pendingGate == nil, "Gate must NOT trigger for TM alone when Claude polling is disabled")

    print("PASS: testTokenMonitorClaudePollingParserAndAllowRule")
}

@MainActor
private func testXingyunPinnedNodeStrictVerification() {
    // 1. GeoIP JSON parser across all 3 providers
    let ipSbJson = """
    {"ip":"203.0.113.47","country":"Australia","country_code":"AU","city":"Sydney","isp":"Example Residential ISP","asn":64512}
    """.data(using: .utf8)!
    let obsSb = XingyunNodeEvaluator.parseGeoIPResponse(data: ipSbJson, routeEpoch: "ep1", windowNodeName: "澳洲-住宅 1")
    expect(obsSb?.ip == "203.0.113.47" && obsSb?.countryCode == "AU" && obsSb?.asn == 64512 && obsSb?.windowNodeName == "澳洲-住宅 1", "api.ip.sb payload must parse cleanly")

    let ipInfoJson = """
    {"ip":"198.51.100.12","country":"JP","city":"Tokyo","org":"AS64513 Tokyo Datacenter"}
    """.data(using: .utf8)!
    let obsInfo = XingyunNodeEvaluator.parseGeoIPResponse(data: ipInfoJson, routeEpoch: "ep2")
    expect(obsInfo?.ip == "198.51.100.12" && obsInfo?.countryCode == "JP" && obsInfo?.asn == 64513 && obsInfo?.org == "Tokyo Datacenter", "ipinfo.io payload must parse ASN and org")

    let ipWhoJson = """
    {"success":true,"ip":"203.0.113.88","country":"Australia","country_code":"AU","city":"Sydney","connection":{"asn":64512,"isp":"Example Residential ISP"}}
    """.data(using: .utf8)!
    let obsWho = XingyunNodeEvaluator.parseGeoIPResponse(data: ipWhoJson, routeEpoch: "ep3")
    expect(obsWho?.ip == "203.0.113.88" && obsWho?.countryCode == "AU" && obsWho?.asn == 64512, "ipwho.is payload must parse nested connection.asn")

    expect(XingyunNodeEvaluator.ipv4Subnet24(of: "203.0.113.47") == "203.0.113.", "IPv4 /24 helper must extract first 3 octets")
    expect(XingyunNodeEvaluator.ipv4Subnet24(of: "2001:db8::1") == nil, "IPv6 must return nil for IPv4 /24 helper")

    // 2. Nebula VPN AX window node name extraction
    let jpTexts = ["Nebula VPN", "Node Selection", "🇯🇵", "Japan unlock auto", "App Selection", "Accelerate all apps", "Status: Connected"]
    expect(XingyunNodeEvaluator.extractWindowNodeName(from: jpTexts) == "Japan unlock auto", "Must extract Japan unlock auto after Node Selection")
    let auTexts = ["星云加速器", "节点选择", "🇦🇺 澳洲-住宅 1", "应用选择", "状态: 已连接"]
    expect(XingyunNodeEvaluator.extractWindowNodeName(from: auTexts) == "澳洲-住宅 1", "Must strip leading flag emoji and extract AU residential node name")

    // 3. Strict matching rules
    let pinned = PinnedXingyunNode(
        label: "澳洲-住宅 1",
        expectedIP: "203.0.113.47",
        expectedSubnet24: "203.0.113.",
        expectedCountryCode: "AU",
        expectedASN: 64512,
        expectedOrg: "Example Residential ISP",
        expectedWindowNodeName: "澳洲-住宅 1",
        pinnedAt: Date()
    )

    let unpinnedRes = XingyunNodeEvaluator.evaluate(enforceLock: true, pinned: nil, observed: obsSb, isProbing: false, probeError: nil)
    expect(unpinnedRes.verdict == .unpinned && unpinnedRes.blocksClaudeSafe, "Unpinned lock must block green light")

    let exactRes = XingyunNodeEvaluator.evaluate(enforceLock: true, pinned: pinned, observed: obsSb, isProbing: false, probeError: nil)
    expect(exactRes.verdict == .matched && !exactRes.blocksClaudeSafe, "Exact AU IP + ASN + node name must pass")

    let subnetRes = XingyunNodeEvaluator.evaluate(enforceLock: true, pinned: pinned, observed: obsWho, isProbing: false, probeError: nil)
    expect(subnetRes.verdict == .matched && !subnetRes.blocksClaudeSafe, "Same /24 + AU + same ASN must pass when window name is hidden")

    let jpMismatch = XingyunNodeEvaluator.evaluate(enforceLock: true, pinned: pinned, observed: obsInfo, isProbing: false, probeError: nil)
    expect(jpMismatch.verdict == .mismatch && jpMismatch.blocksClaudeSafe, "Japan exit must trigger mismatch and block green light")

    let wrongAsnObs = XingyunExitObservation(
        ip: "203.0.113.47", countryCode: "AU", country: "Australia", city: "Sydney",
        asn: 13335, org: "Cloudflare", windowNodeName: nil, routeEpoch: "ep4", observedAt: Date()
    )
    let wrongAsnRes = XingyunNodeEvaluator.evaluate(enforceLock: true, pinned: pinned, observed: wrongAsnObs, isProbing: false, probeError: nil)
    expect(wrongAsnRes.verdict == .mismatch && wrongAsnRes.blocksClaudeSafe, "Different ASN in AU must trigger mismatch")

    let wrongSubnetObs = XingyunExitObservation(
        ip: "203.0.114.47", countryCode: "AU", country: "Australia", city: "Melbourne",
        asn: 64512, org: "Example Residential ISP", windowNodeName: nil, routeEpoch: "ep5", observedAt: Date()
    )
    let wrongSubnetRes = XingyunNodeEvaluator.evaluate(enforceLock: true, pinned: pinned, observed: wrongSubnetObs, isProbing: false, probeError: nil)
    expect(wrongSubnetRes.verdict == .mismatch && wrongSubnetRes.blocksClaudeSafe, "Different /24 subnet must trigger mismatch under strict lock")

    let instantWindowMismatch = XingyunNodeEvaluator.evaluate(
        enforceLock: true, pinned: pinned, observed: obsSb, isProbing: true, probeError: nil, windowNodeName: "Japan unlock auto"
    )
    expect(instantWindowMismatch.verdict == .mismatch && instantWindowMismatch.blocksClaudeSafe, "Mismatched visible Nebula window node must short-circuit immediately even while probing")

    let verifyingRes = XingyunNodeEvaluator.evaluate(enforceLock: true, pinned: pinned, observed: nil, isProbing: true, probeError: nil)
    expect(verifyingRes.verdict == .verifying && verifyingRes.blocksClaudeSafe, "In-flight probe must not show green prematurely")

    let failedRes = XingyunNodeEvaluator.evaluate(enforceLock: true, pinned: pinned, observed: nil, isProbing: false, probeError: "timeout")
    expect(failedRes.verdict == .probeFailed && failedRes.blocksClaudeSafe, "Failed GeoIP probe must safe-fail and block green light")

    // 4. End-to-end SnapshotEvaluator + SwitchEngine Claude launch guard
    let apps = makeSampleApps()
    let makeXingyunSnap = { (check: XingyunNodeCheckStatus) -> NetworkSnapshot in
        SnapshotEvaluator.evaluate(input: EvaluationInput(
            timestamp: Date(),
            installedApps: apps,
            runningGuiBundleIds: ["com.locklayertech.astral-win": [100]],
            processRecords: [ProcessRecord(pid: 101, comm: "astral-tun", fullCommand: "/usr/local/bin/astral-tun")],
            connectedVpnServices: [],
            utunInterfaces: [UtunInterfaceInfo(name: "utun6", ipv4: "172.18.0.1", isUp: true)],
            systemProxy: SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0),
            dnsServers: ["172.18.0.2"],
            anthropicSockets: [],
            protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
            antifyIsIdle: false,
            ignoreIdleAntify: true,
            xingyunNodeCheck: check
        ))
    }

    let jpSnap = makeXingyunSnap(jpMismatch)
    expect(jpSnap.verdict == .attention, "Xingyun connected on Japan node must NOT show claudeSafe green light")

    let mockExec = MockSystemExecutor()
    let jpEngine = SwitchEngine(installedApps: apps, executor: mockExec, snapshotProvider: { _, _ in jpSnap }, startPolling: false)
    jpEngine.requestToggleClaude(.claudeDesktop)
    expect(jpEngine.pendingClaudeLaunchGuard != nil, "Launching Claude Desktop on wrong Xingyun node must open safety guard")
    expect(mockExec.actions.isEmpty, "Wrong Xingyun node must block Claude launch")

    let auSnap = makeXingyunSnap(exactRes)
    expect(auSnap.verdict == .claudeSafe, "Xingyun connected on matched AU residential node must show claudeSafe green light")

    let auEngine = SwitchEngine(installedApps: apps, executor: mockExec, snapshotProvider: { _, _ in auSnap }, startPolling: false)
    auEngine.requestToggleClaude(.claudeDesktop)
    expect(auEngine.pendingClaudeLaunchGuard == nil, "Matched pinned AU node must allow Claude Desktop launch without guard")
    expect(mockExec.actions == [.launch("/Applications/Claude.app")], "Matched pinned AU node must launch Claude Desktop")

    print("PASS: testXingyunPinnedNodeStrictVerification")
}

@MainActor
private func testAutoPopupUpdateCardAndThrottle() {
    let suiteName = "ProxySwitchTests.UpdatePopup.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    let local = LocalBuildInfo(version: "1.0.0", buildCommit: "b729b18", buildTime: "2026-12-08T15:35:30Z")
    let updater = UpdateManager(
        startAutoCheck: false,
        localBuild: local,
        userDefaults: defaults
    )
    var callbackCount = 0
    updater.onUpdateAvailable = { _ in callbackCount += 1 }

    let rel1 = RemoteReleaseInfo(
        version: "1.0.0",
        buildCommit: "0164760",
        buildTime: "2026-12-17T16:45:28Z",
        dmgUrl: "https://github.com/FIONN191/proxy-switch/releases/latest/download/ProxySwitch-arm64.dmg",
        dmgSha256: String(repeating: "a", count: 64),
        releaseUrl: "https://github.com/FIONN191/proxy-switch/releases/latest",
        notes: "style: switch app icon to monochrome black and white"
    )

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    updater.handleFetchedRelease(rel1, manual: false, now: t0)
    expect(updater.presentedUpdateSheet == rel1, "Automatic discovery of a new release must auto-present update card")
    expect(callbackCount == 1, "onUpdateAvailable callback must fire when auto-presenting update card")

    // Dismissing the card should NOT immediately re-pop for the same release on background checks
    updater.dismissUpdateSheet()
    expect(updater.presentedUpdateSheet == nil, "dismissUpdateSheet must close the update card")
    updater.handleFetchedRelease(rel1, manual: false, now: t0.addingTimeInterval(120))
    expect(updater.presentedUpdateSheet == nil, "Same release must NOT spam-repop after user dismissed it")
    expect(callbackCount == 1, "Callback must not re-fire for already-prompted release on background check")

    // Manual check MUST re-present the card for the same available release
    updater.handleFetchedRelease(rel1, manual: true, now: t0.addingTimeInterval(130))
    expect(updater.presentedUpdateSheet == rel1, "Manual check must re-present update card when update is available")
    expect(callbackCount == 2, "Manual check should invoke callback")

    // A newer release must auto-pop again even on background check
    updater.dismissUpdateSheet()
    let rel2 = RemoteReleaseInfo(
        version: "1.0.0",
        buildCommit: "9999999",
        buildTime: "2026-12-18T00:00:00Z",
        dmgUrl: rel1.dmgUrl,
        dmgSha256: rel1.dmgSha256,
        releaseUrl: rel1.releaseUrl,
        notes: "feat: auto popup update card"
    )
    updater.handleFetchedRelease(rel2, manual: false, now: t0.addingTimeInterval(200))
    expect(updater.presentedUpdateSheet == rel2, "Newer release commit must auto-pop update card again")

    // Foreground activation throttle check (60s cooldown)
    let scheduledUpdater = UpdateManager(
        startAutoCheck: true,
        localBuild: local,
        userDefaults: defaults
    )
    expect(scheduledUpdater.shouldCheckOnActivate(now: t0), "First activation with no prior check should trigger check")
    scheduledUpdater.handleFetchedRelease(
        RemoteReleaseInfo(
            version: "1.0.0",
            buildCommit: "b729b18",
            buildTime: "2026-12-08T15:35:30Z",
            dmgUrl: rel1.dmgUrl,
            dmgSha256: rel1.dmgSha256,
            releaseUrl: rel1.releaseUrl,
            notes: nil
        ),
        manual: false,
        now: t0
    )
    expect(!scheduledUpdater.shouldCheckOnActivate(now: t0.addingTimeInterval(30)), "Activation within 60s cooldown must not re-check")
    expect(scheduledUpdater.shouldCheckOnActivate(now: t0.addingTimeInterval(65)), "Activation after 60s cooldown must trigger check")

    defaults.removePersistentDomain(forName: suiteName)
    print("PASS: testAutoPopupUpdateCardAndThrottle")
}

@MainActor
private func testClashMacNoFalseConflictWithVergeMihomo() {
    let snap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: ProxyCatalog.allApps,
        runningGuiBundleIds: ["io.github.clash-verge-rev.clash-verge-rev": [8690]],
        processRecords: [
            ProcessRecord(pid: 9706, comm: "/Library/Application Support/clash-verge-service/cores/verge-mihomo", fullCommand: "/Library/Application Support/clash-verge-service/cores/verge-mihomo -d /tmp/rt -f /tmp/rt/config.yaml"),
            ProcessRecord(pid: 310, comm: "app.clashmac.helper", fullCommand: "Contents/Library/LaunchServices/app.clashmac.helper"),
        ],
        connectedVpnServices: [],
        utunInterfaces: [UtunInterfaceInfo(name: "utun7", ipv4: "198.18.0.1", isUp: true)],
        systemProxy: SystemProxyState(httpEnabled: true, httpsEnabled: true, socksEnabled: true, pacEnabled: false, httpHost: "127.0.0.1", httpPort: 7897, socksHost: "127.0.0.1", socksPort: 7897),
        dnsServers: ["114.114.114.114"],
        anthropicSockets: [],
        protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10),
        antifyIsIdle: false,
        ignoreIdleAntify: true
    ))
    expect(snap.conflictAppIds.isEmpty, "verge-mihomo must NOT trigger false ClashMac conflict")
    expect(snap.activeAppId == "clash-verge", "Only clash-verge should be detected as active")
    expect(snap.verdict == .generalProtected, "Clash Verge without Claude should be generalProtected")
    print("PASS: testClashMacNoFalseConflictWithVergeMihomo")
}

@MainActor
private func testClashVergeLiveSplitModeAndGlobalWarning() {
    let apps = ProxyCatalog.allApps
    let makeConfigs = { (mode: String, tun: Bool) -> Data in
        """
        {"mode":"\(mode)","mixed-port":7897,"tun":{"enable":\(tun ? "true" : "false")}}
        """.data(using: .utf8)!
    }
    let proxiesSplit = """
    {"proxies":{"🔒 Claude-澳洲住宅1":{"type":"Selector","now":"🇦🇺 澳洲-住宅1 [HY2]","all":["🇦🇺 澳洲-住宅1 [HY2]"]}}}
    """.data(using: .utf8)!
    var splitRuleItems: [String] = [
        "{\"type\":\"IPCIDR\",\"payload\":\"2607:6bc0::/48\",\"proxy\":\"REJECT\"}",
        "{\"type\":\"IPCIDR\",\"payload\":\"2607:6bc0:11::/48\",\"proxy\":\"REJECT\"}",
    ]
    for i in 0..<25 {
        splitRuleItems.append("{\"type\":\"DomainSuffix\",\"payload\":\"d\(i).claude.test\",\"proxy\":\"🔒 Claude-澳洲住宅1\"}")
    }
    let rulesSplit = "{\"rules\":[\(splitRuleItems.joined(separator: ","))]}".data(using: .utf8)!

    let parsedGlobal = SystemProbe.parseClashVergeRuntime(configsData: makeConfigs("global", true), rulesData: rulesSplit, proxiesData: proxiesSplit)
    expect(parsedGlobal.isGlobalMode && !parsedGlobal.isSplitPinnedStrict, "Global mode must set isGlobalMode and disallow split green")

    let parsedSplit = SystemProbe.parseClashVergeRuntime(configsData: makeConfigs("rule", true), rulesData: rulesSplit, proxiesData: proxiesSplit)
    expect(parsedSplit.isSplitPinnedStrict && parsedSplit.liveClaudePinnedRuleCount == 25, "Strict single-node AU residential rule mode must pass")

    let proxiesLoose = """
    {"proxies":{"🔒 Claude-澳洲住宅1":{"type":"Selector","now":"🇦🇺 澳洲-住宅1 [HY2]","all":["🇦🇺 澳洲-住宅1 [HY2]","DIRECT"]}}}
    """.data(using: .utf8)!
    let parsedLoose = SystemProbe.parseClashVergeRuntime(configsData: makeConfigs("rule", true), rulesData: rulesSplit, proxiesData: proxiesLoose)
    expect(!parsedLoose.isSplitPinnedStrict, "Multi-member selector with DIRECT must NOT qualify as strict pinned split mode")

    let evalCV = { (cv: ClashVergeRuntimeStatus, nodeCheck: XingyunNodeCheckStatus) -> NetworkSnapshot in
        SnapshotEvaluator.evaluate(input: EvaluationInput(
            timestamp: Date(),
            installedApps: apps,
            runningGuiBundleIds: ["io.github.clash-verge-rev.clash-verge-rev": [8690]],
            processRecords: [ProcessRecord(pid: 9706, comm: "verge-mihomo", fullCommand: "/usr/local/bin/verge-mihomo")],
            connectedVpnServices: [],
            utunInterfaces: [UtunInterfaceInfo(name: "utun7", ipv4: "198.18.0.1", isUp: true)],
            systemProxy: SystemProxyState(httpEnabled: true, httpsEnabled: true, socksEnabled: true, pacEnabled: false, httpHost: "127.0.0.1", httpPort: 7897, socksHost: "127.0.0.1", socksPort: 7897),
            dnsServers: ["223.5.5.5"],
            anthropicSockets: [],
            protection: ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 0, flClashRejectCount: 10, clashVergeRuntime: cv),
            antifyIsIdle: false,
            ignoreIdleAntify: true,
            xingyunNodeCheck: nodeCheck
        ))
    }

    let globalSnap = evalCV(parsedGlobal, .notApplicable)
    expect(globalSnap.verdict == .attention && globalSnap.headline.contains("全局模式"), "Global mode must trigger attention warning")

    let matchedObs = XingyunExitObservation(
        ip: "203.0.113.47", countryCode: "AU", country: "Australia", city: "Sydney",
        asn: 64512, org: "Example Residential ISP", windowNodeName: nil, routeEpoch: "cv1", observedAt: Date()
    )
    let matchedCheck = XingyunNodeCheckStatus(verdict: .matched, enforceLock: true, pinnedNode: nil, observed: matchedObs, reason: "ok")
    let splitSafeSnap = evalCV(parsedSplit, matchedCheck)
    expect(splitSafeSnap.verdict == .claudeSafe && splitSafeSnap.headline.contains("澳洲-住宅1"), "Strict split mode with matched AU exit must show claudeSafe green")

    let mismatchCheck = XingyunNodeCheckStatus(verdict: .mismatch, enforceLock: true, pinnedNode: nil, observed: matchedObs, reason: "wrong exit")
    let splitMismatchSnap = evalCV(parsedSplit, mismatchCheck)
    expect(splitMismatchSnap.verdict == .attention, "Strict split mode with mismatched exit must block green light")

    print("PASS: testClashVergeLiveSplitModeAndGlobalWarning")
}

@MainActor
private func testLoginAutoStartTargetSelectionAndPersistence() {
    let apps = makeSampleApps()
    let clashVerge = apps.first { $0.id == "clash-verge" }!
    let customApp = LoginAutoStartTarget(
        id: "custom:com.example.myproxy",
        name: "MyProxy",
        appPath: "/Applications/MyProxy.app",
        bundleId: "com.example.myproxy"
    )

    // 1. defaultTarget prefers Xingyun if present, else Clash Verge
    expect(XingyunAutoConnectEvaluator.defaultTarget(installedApps: apps).id == "xingyun", "defaultTarget should prefer Xingyun when installed")
    let noXingyun = apps.filter { $0.id != "xingyun" }
    expect(XingyunAutoConnectEvaluator.defaultTarget(installedApps: noXingyun).id == "clash-verge", "defaultTarget should fall back to Clash Verge when Xingyun absent")

    // 2. availableTargets merges custom app without duplicating catalog entries
    let listWithCustom = XingyunAutoConnectEvaluator.availableTargets(installedApps: apps, selected: customApp)
    expect(listWithCustom.count == apps.count + 1 && listWithCustom.last == customApp, "Custom target should be appended to available targets")
    let listWithCatalog = XingyunAutoConnectEvaluator.availableTargets(installedApps: apps, selected: .fromProfile(clashVerge))
    expect(listWithCatalog.count == apps.count, "Catalog target must not be duplicated")

    // 3. makeCustomTarget reads bundle metadata or falls back to filename
    let fakeAppURL = FileManager.default.temporaryDirectory.appendingPathComponent("TestProxy-\(UUID().uuidString).app")
    let custom = XingyunAutoConnectEvaluator.makeCustomTarget(from: fakeAppURL)
    expect(custom != nil && custom!.name == fakeAppURL.deletingPathExtension().lastPathComponent && custom!.id.hasPrefix("custom:"), "makeCustomTarget must accept .app URL and derive fallback name")
    expect(XingyunAutoConnectEvaluator.makeCustomTarget(from: URL(fileURLWithPath: "/tmp/notanapp.txt")) == nil, "makeCustomTarget must reject non-.app paths")

    // 4. Generic auto-launch safety guards
    let cleanProxy = SystemProxyState(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, httpHost: "", httpPort: 0, socksHost: "", socksPort: 0)
    let protection = ProtectionLayerStatus(pfAnchorInstalled: true, clashVergeRejectCount: 10, flClashRejectCount: 10)
    let cvTarget = LoginAutoStartTarget.fromProfile(clashVerge)
    expect(!cvTarget.isXingyun && LoginAutoStartTarget.xingyun.isXingyun, "isXingyun must distinguish Xingyun from other proxies")

    let cleanSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["com.lester.Antify": [333]],
        processRecords: [],
        connectedVpnServices: [],
        utunInterfaces: [],
        systemProxy: cleanProxy,
        dnsServers: ["192.168.1.1"],
        anthropicSockets: [],
        protection: protection,
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(XingyunAutoConnectEvaluator.shouldTriggerGenericAutoLaunch(target: cvTarget, snapshot: cleanSnap) == .proceed, "Should proceed when only idle Antify is ignored")

    let cvRunningSnap = SnapshotEvaluator.evaluate(input: EvaluationInput(
        timestamp: Date(),
        installedApps: apps,
        runningGuiBundleIds: ["io.github.clash-verge-rev.clash-verge-rev": [200]],
        processRecords: [ProcessRecord(pid: 201, comm: "verge-mihomo", fullCommand: "verge-mihomo")],
        connectedVpnServices: [],
        utunInterfaces: [],
        systemProxy: cleanProxy,
        dnsServers: ["192.168.1.1"],
        anthropicSockets: [],
        protection: protection,
        antifyIsIdle: true,
        ignoreIdleAntify: true
    ))
    expect(XingyunAutoConnectEvaluator.shouldTriggerGenericAutoLaunch(target: cvTarget, snapshot: cvRunningSnap) == .alreadyRunning(appName: "Clash Verge"), "Must skip relaunch when target is already running")
    expect(XingyunAutoConnectEvaluator.shouldTriggerGenericAutoLaunch(target: .xingyun, snapshot: cvRunningSnap) == .skipConflict(otherAppNames: ["Clash Verge"]), "Must skip when a different proxy is active")

    // 5. Persistence & Accessibility gating across manager instances
    let suiteName = "ProxySwitchTests.AutoStartTarget.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let mgr1 = XingyunAutoStartManager(startObserving: false, userDefaults: defaults, installedApps: apps)
    mgr1.selectTarget(cvTarget)
    expect(!mgr1.targetNeedsAccessibility, "Non-Xingyun target must never require Accessibility")

    let mgr2 = XingyunAutoStartManager(startObserving: false, userDefaults: defaults, installedApps: apps)
    expect(mgr2.selectedTarget == cvTarget, "Selected target must persist across restarts")

    mgr2.selectTarget(customApp)
    let mgr3 = XingyunAutoStartManager(startObserving: false, userDefaults: defaults, installedApps: apps)
    expect(mgr3.selectedTarget == customApp, "Custom target must persist across restarts")

    print("PASS: testLoginAutoStartTargetSelectionAndPersistence")
}

@main
enum ProxySwitchTestRunner {
    @MainActor
    static func main() {
        testConflictDetection()
        testDormantHelpersAndIdleAntifyNoFalseConflict()
        testClaudeSafetyGateAndDryRun()
        testShadowrocketSplitProtectedVerdict()
        testShadowrocketGlobalProxyUnprotectedVerdict()
        testShadowrocketAutoConfigAndXingyunGuard()
        testUpdateEvaluatorComparison()
        testUpdateEvaluatorSHA256()
        testDynamicXingyunUtunDetection()
        testXingyunLaunchAgentPlistAndPath()
        testXingyunAutoConnectSafetyGuards()
        testOnDemandShadowrocketCacheAndDeferredState()
        testClaudeToggleLaunchGuardAndStop()
        testXingyunOnscreenWindowAndButtonFilter()
        testTokenMonitorClaudePollingParserAndAllowRule()
        testXingyunPinnedNodeStrictVerification()
        testAutoPopupUpdateCardAndThrottle()
        testClashMacNoFalseConflictWithVergeMihomo()
        testClashVergeLiveSplitModeAndGlobalWarning()
        testLoginAutoStartTargetSelectionAndPersistence()
        print("ALL PROXY SWITCH TESTS PASSED")
    }
}
