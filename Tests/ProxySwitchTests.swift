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

@main
enum ProxySwitchTestRunner {
    @MainActor
    static func main() {
        testConflictDetection()
        testDormantHelpersAndIdleAntifyNoFalseConflict()
        testClaudeSafetyGateAndDryRun()
        print("ALL PROXY SWITCH TESTS PASSED")
    }
}
