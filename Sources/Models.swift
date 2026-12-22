import Foundation

enum ProxyRole: String, Codable, Equatable {
    case claudeDedicated = "Claude 专属"
    case generalBlocked = "其他 IP（已屏蔽 Claude）"
    case general = "其他 IP（通用代理）"
}

struct ProxyAppProfile: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let name: String
    let appPath: String
    let bundleId: String
    let processNames: [String]
    let coreProcessNames: [String]
    let tunHint: String?
    let ncServiceName: String?
    let role: ProxyRole
    let defaultPinned: Bool
    let supportsIdleCheck: Bool

    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: appPath)
    }
}

struct DormantHelperSpec: Identifiable, Equatable {
    let id: String
    let processName: String
    let ownerAppName: String
}

enum SwitchVerdict: String, Codable, Equatable {
    case claudeSafe
    case generalProtected
    case generalUnprotected
    case directClean
    case conflict
    case attention

    var title: String {
        switch self {
        case .claudeSafe: return "绿灯 · 星云护航中"
        case .generalProtected: return "蓝灯 · Clash 已锁 Claude"
        case .generalUnprotected: return "黄灯 · 通用代理无拦截"
        case .directClean: return "灰灯 · 纯直连（无代理）"
        case .conflict: return "红灯 · 多代理冲突"
        case .attention: return "警告 · 存在隐患"
        }
    }

    var shortBadge: String {
        switch self {
        case .claudeSafe: return "星云安全"
        case .generalProtected: return "Clash安全"
        case .generalUnprotected: return "通用代理"
        case .directClean: return "纯直连"
        case .conflict: return "代理冲突"
        case .attention: return "有隐患"
        }
    }
}

struct ProcessRecord: Equatable {
    let pid: Int32
    let comm: String
    let fullCommand: String
}

struct SystemProxyState: Codable, Equatable {
    let httpEnabled: Bool
    let httpsEnabled: Bool
    let socksEnabled: Bool
    let pacEnabled: Bool
    let httpHost: String
    let httpPort: Int
    let socksHost: String
    let socksPort: Int

    var anyEnabled: Bool {
        httpEnabled || httpsEnabled || socksEnabled || pacEnabled
    }

    var summaryText: String {
        var parts: [String] = []
        if httpEnabled { parts.append("HTTP(\(httpHost):\(httpPort))") }
        if httpsEnabled { parts.append("HTTPS") }
        if socksEnabled { parts.append("SOCKS(\(socksHost):\(socksPort))") }
        if pacEnabled { parts.append("PAC") }
        return parts.isEmpty ? "全关闭 (0)" : parts.joined(separator: " + ")
    }
}

struct UtunInterfaceInfo: Codable, Equatable {
    let name: String
    let ipv4: String?
    let isUp: Bool
}

struct AnthropicSocketInfo: Codable, Equatable, Identifiable {
    var id: String { "\(localAddress)->\(remoteAddress):\(pid)" }
    let localAddress: String
    let remoteAddress: String
    let pid: Int32
    let isDirectPhysical: Bool
}

struct ShadowrocketStatus: Codable, Equatable {
    let routingMethod: String
    let currentRuleFile: String
    let claudeModuleRejectCount: Int
    let isDeferred: Bool

    init(
        routingMethod: String,
        currentRuleFile: String,
        claudeModuleRejectCount: Int,
        isDeferred: Bool = false
    ) {
        self.routingMethod = routingMethod
        self.currentRuleFile = currentRuleFile
        self.claudeModuleRejectCount = claudeModuleRejectCount
        self.isDeferred = isDeferred
    }

    private enum CodingKeys: String, CodingKey {
        case routingMethod
        case currentRuleFile
        case claudeModuleRejectCount
        case isDeferred
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.routingMethod = try container.decode(String.self, forKey: .routingMethod)
        self.currentRuleFile = try container.decode(String.self, forKey: .currentRuleFile)
        self.claudeModuleRejectCount = try container.decode(Int.self, forKey: .claudeModuleRejectCount)
        self.isDeferred = try container.decodeIfPresent(Bool.self, forKey: .isDeferred) ?? false
    }

    var isSplitRouting: Bool {
        routingMethod.lowercased() == "config"
    }

    var isProtected: Bool {
        !isDeferred && isSplitRouting && claudeModuleRejectCount >= 8
    }

    static let empty = ShadowrocketStatus(routingMethod: "Unknown", currentRuleFile: "", claudeModuleRejectCount: 0, isDeferred: false)
    static let deferred = ShadowrocketStatus(routingMethod: "待按需核验", currentRuleFile: "", claudeModuleRejectCount: 0, isDeferred: true)

    nonisolated static let cacheKey = "ProxySwitch.cachedShadowrocketStatus"

    static func loadCached(userDefaults: UserDefaults = .standard) -> ShadowrocketStatus? {
        guard let data = userDefaults.data(forKey: cacheKey),
              let decoded = try? JSONDecoder().decode(ShadowrocketStatus.self, from: data) else {
            return nil
        }
        return ShadowrocketStatus(
            routingMethod: decoded.routingMethod,
            currentRuleFile: decoded.currentRuleFile,
            claudeModuleRejectCount: decoded.claudeModuleRejectCount,
            isDeferred: false
        )
    }

    static func saveCached(_ status: ShadowrocketStatus, userDefaults: UserDefaults = .standard) {
        guard !status.isDeferred,
              (status.routingMethod != "Unknown" || status.claudeModuleRejectCount > 0) else {
            return
        }
        let concrete = ShadowrocketStatus(
            routingMethod: status.routingMethod,
            currentRuleFile: status.currentRuleFile,
            claudeModuleRejectCount: status.claudeModuleRejectCount,
            isDeferred: false
        )
        if let data = try? JSONEncoder().encode(concrete) {
            userDefaults.set(data, forKey: cacheKey)
        }
    }
}

enum ShadowrocketAssets {
    static let moduleRemoteURL = "https://raw.githubusercontent.com/FIONN191/proxy-switch/main/shadowrocket/block-claude-anthropic.sgmodule"
    static let moduleFileName = "block-claude-anthropic.sgmodule"
    static let moduleContent = """
    #!name=Block Claude & Anthropic (Anti-Ban)
    #!desc=使用 Shadowrocket 走其他 IP 时，本地 REJECT 拦截全部 Anthropic / Claude 流量，防止串 IP 封号。需在 Shadowrocket 首页将「全局路由」设为「配置 (Config)」。

    [Rule]
    DOMAIN-SUFFIX,anthropic.com,REJECT
    DOMAIN-SUFFIX,claude.ai,REJECT
    DOMAIN-SUFFIX,claude.com,REJECT
    DOMAIN-SUFFIX,claudeusercontent.com,REJECT
    DOMAIN-SUFFIX,clau.de,REJECT
    IP-CIDR,160.79.104.0/21,REJECT,no-resolve
    IP-CIDR,153.61.224.0/22,REJECT,no-resolve
    IP-CIDR6,2607:6bc0::/48,REJECT,no-resolve
    """
}

struct ClashVergeRuntimeStatus: Codable, Equatable {
    let isReachable: Bool
    let mode: String
    let mixedPort: Int
    let tunEnabled: Bool
    let liveRejectRuleCount: Int
    let liveClaudePinnedRuleCount: Int
    let claudeIPv6RejectCount: Int
    let claudeGroupName: String
    let claudeGroupType: String
    let claudeGroupMembers: [String]
    let claudeGroupCurrent: String

    static let empty = ClashVergeRuntimeStatus(
        isReachable: false,
        mode: "",
        mixedPort: 7897,
        tunEnabled: false,
        liveRejectRuleCount: 0,
        liveClaudePinnedRuleCount: 0,
        claudeIPv6RejectCount: 0,
        claudeGroupName: "",
        claudeGroupType: "",
        claudeGroupMembers: [],
        claudeGroupCurrent: ""
    )

    var isGlobalMode: Bool {
        isReachable && mode.lowercased() == "global"
    }

    var isRuleMode: Bool {
        isReachable && mode.lowercased() == "rule"
    }

    var isSingleResidentialNodeLocked: Bool {
        claudeGroupType.lowercased() == "selector"
            && claudeGroupMembers.count == 1
            && claudeGroupCurrent == claudeGroupMembers[0]
            && claudeGroupCurrent.contains("澳洲-住宅1")
    }

    var isSplitPinnedStrict: Bool {
        isRuleMode
            && isSingleResidentialNodeLocked
            && liveClaudePinnedRuleCount >= 20
            && claudeIPv6RejectCount >= 1
    }

    var isBlockedStrict: Bool {
        isRuleMode && liveRejectRuleCount >= 10
    }
}

struct ProtectionLayerStatus: Codable, Equatable {
    let pfAnchorInstalled: Bool
    let clashVergeRejectCount: Int
    let flClashRejectCount: Int
    let shadowrocket: ShadowrocketStatus
    let clashVergeRuntime: ClashVergeRuntimeStatus

    init(
        pfAnchorInstalled: Bool,
        clashVergeRejectCount: Int,
        flClashRejectCount: Int,
        shadowrocket: ShadowrocketStatus = .empty,
        clashVergeRuntime: ClashVergeRuntimeStatus = .empty
    ) {
        self.pfAnchorInstalled = pfAnchorInstalled
        self.clashVergeRejectCount = clashVergeRejectCount
        self.flClashRejectCount = flClashRejectCount
        self.shadowrocket = shadowrocket
        self.clashVergeRuntime = clashVergeRuntime
    }
}

struct RuntimeAppStatus: Codable, Equatable, Identifiable {
    var id: String { profile.id }
    let profile: ProxyAppProfile
    let guiPids: [Int32]
    let corePids: [Int32]
    let vpnConnected: Bool
    let isIdleDirect: Bool

    var isRunningAny: Bool {
        !guiPids.isEmpty || !corePids.isEmpty || vpnConnected
    }

    /// True if this app is actively taking over or expected to take over traffic (excludes idle direct Antify if ignored).
    func isEffectiveActive(ignoreIdleAntify: Bool) -> Bool {
        if profile.id == "antify" && isIdleDirect && ignoreIdleAntify && corePids.isEmpty && !vpnConnected {
            return false
        }
        return isRunningAny
    }
}

struct DormantHelperStatus: Codable, Equatable, Identifiable {
    let id: String
    let processName: String
    let ownerAppName: String
    let pids: [Int32]
}

struct PinnedXingyunNode: Codable, Equatable {
    let label: String
    let expectedIP: String
    let expectedSubnet24: String?
    let expectedCountryCode: String
    let expectedASN: Int?
    let expectedOrg: String
    let expectedWindowNodeName: String?
    let pinnedAt: Date

    var shortSummary: String {
        let asnPart = expectedASN.map { " · AS\($0)" } ?? ""
        return "\(label) (\(expectedCountryCode) · \(expectedIP)\(asnPart))"
    }
}

struct XingyunExitObservation: Codable, Equatable {
    let ip: String
    let countryCode: String
    let country: String
    let city: String
    let asn: Int?
    let org: String
    let windowNodeName: String?
    let routeEpoch: String
    let observedAt: Date

    var shortSummary: String {
        let asnPart = asn.map { " · AS\($0)" } ?? ""
        if let node = windowNodeName, !node.isEmpty {
            return "\(node) (\(countryCode) · \(ip)\(asnPart))"
        }
        return "\(countryCode) · \(ip)\(asnPart)"
    }
}

enum XingyunNodeVerdict: String, Codable, Equatable {
    case notApplicable
    case unpinned
    case verifying
    case matched
    case mismatch
    case probeFailed
}

struct XingyunNodeCheckStatus: Codable, Equatable {
    let verdict: XingyunNodeVerdict
    let enforceLock: Bool
    let pinnedNode: PinnedXingyunNode?
    let observed: XingyunExitObservation?
    let reason: String

    static let notApplicable = XingyunNodeCheckStatus(
        verdict: .notApplicable,
        enforceLock: false,
        pinnedNode: nil,
        observed: nil,
        reason: ""
    )

    var blocksClaudeSafe: Bool {
        enforceLock && verdict != .matched && verdict != .notApplicable
    }
}

struct NetworkSnapshot: Codable, Equatable {
    let timestamp: Date
    let appStatuses: [RuntimeAppStatus]
    let dormantHelpers: [DormantHelperStatus]
    let utunInterfaces: [UtunInterfaceInfo]
    let systemProxy: SystemProxyState
    let dnsServers: [String]
    let claudeCliPids: [Int32]
    let claudeDesktopPids: [Int32]
    let tokenMonitorPids: [Int32]
    let tokenMonitorClaudePollingEnabled: Bool
    let anthropicSockets: [AnthropicSocketInfo]
    let protection: ProtectionLayerStatus
    let antifyIsIdle: Bool
    let ignoreIdleAntify: Bool
    let conflictAppIds: [String]
    let activeAppId: String?
    let dirtySystemProxyWithXingyun: Bool
    let directLeakCount: Int
    let xingyunNodeCheck: XingyunNodeCheckStatus
    let verdict: SwitchVerdict
    let headline: String
    let detailMessage: String

    var xingyunTunInterface: UtunInterfaceInfo? {
        utunInterfaces.first { $0.name.hasPrefix("utun") && $0.isUp && $0.ipv4 == "172.18.0.1" }
            ?? utunInterfaces.first { $0.name.hasPrefix("utun") && $0.isUp && ($0.ipv4?.hasPrefix("172.18.") == true) }
    }

    var xingyunTunUp: Bool {
        xingyunTunInterface != nil
    }

    var activeIPv4UtunInterfaces: [UtunInterfaceInfo] {
        utunInterfaces.filter { $0.isUp && ($0.ipv4?.isEmpty == false) }
    }

    var xingyunDnsReady: Bool {
        dnsServers.contains("172.18.0.2")
    }

    var activeTokenMonitorRiskPids: [Int32] {
        tokenMonitorClaudePollingEnabled ? tokenMonitorPids : []
    }

    var hasClaudeProcessRunning: Bool {
        !claudeCliPids.isEmpty || !claudeDesktopPids.isEmpty || !activeTokenMonitorRiskPids.isEmpty
    }

    var isClaudeDesktopRunning: Bool {
        !claudeDesktopPids.isEmpty
    }

    var isClaudeCodeRunning: Bool {
        !claudeCliPids.isEmpty
    }

    var claudeProcessSummary: String {
        var items: [String] = []
        if !claudeCliPids.isEmpty { items.append("claude CLI (\(claudeCliPids.count))") }
        if !claudeDesktopPids.isEmpty { items.append("Claude Desktop (\(claudeDesktopPids.count))") }
        if !tokenMonitorPids.isEmpty {
            let tmLabel = tokenMonitorClaudePollingEnabled
                ? "Token Monitor (\(tokenMonitorPids.count))"
                : "Token Monitor (仅本地/无Claude)"
            items.append(tmLabel)
        }
        return items.isEmpty ? "全部未运行" : items.joined(separator: "、")
    }
}

enum ClaudeTargetApp: String, Equatable, Identifiable, Sendable {
    case claudeDesktop
    case claudeCode

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeDesktop: return "Claude Desktop"
        case .claudeCode: return "Claude Code CLI"
        }
    }

    var desktopAppPath: String {
        "/Applications/Claude.app"
    }

    var desktopBundleId: String {
        "com.anthropic.claudefordesktop"
    }
}

struct ClaudeLaunchGuardPrompt: Identifiable, Equatable {
    let id = UUID()
    let target: ClaudeTargetApp
    let currentVerdict: SwitchVerdict
    let currentHeadline: String
}

struct ClaudeGatePrompt: Identifiable, Equatable {
    let id = UUID()
    let targetApp: ProxyAppProfile?
    let claudeCliPids: [Int32]
    let claudeDesktopPids: [Int32]
    let tokenMonitorPids: [Int32]

    var targetDisplayName: String {
        targetApp?.name ?? "纯直连（断开所有代理）"
    }
}

struct SwitchLogEntry: Identifiable, Equatable {
    enum Level: String {
        case info = "INFO"
        case ok = "OK"
        case warn = "WARN"
        case error = "ERR"
    }
    let id = UUID()
    let time: Date
    let level: Level
    let message: String
}

enum ProxyCatalog {
    static let allApps: [ProxyAppProfile] = [
        ProxyAppProfile(
            id: "xingyun",
            name: "星云加速器",
            appPath: "/Applications/星云加速器.app",
            bundleId: "com.locklayertech.astral-win",
            processNames: ["星云加速器"],
            coreProcessNames: ["astral-tun"],
            tunHint: "星云 TUN",
            ncServiceName: nil,
            role: .claudeDedicated,
            defaultPinned: true,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "clash-verge",
            name: "Clash Verge",
            appPath: "/Applications/Clash Verge.app",
            bundleId: "io.github.clash-verge-rev.clash-verge-rev",
            processNames: ["clash-verge", "Clash Verge"],
            coreProcessNames: ["verge-mihomo"],
            tunHint: nil,
            ncServiceName: nil,
            role: .generalBlocked,
            defaultPinned: true,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "flclash",
            name: "FlClash",
            appPath: "/Applications/FlClash.app",
            bundleId: "com.follow.clash",
            processNames: ["FlClash"],
            coreProcessNames: ["FlClashCore"],
            tunHint: "FlClash",
            ncServiceName: nil,
            role: .generalBlocked,
            defaultPinned: true,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "shadowrocket",
            name: "Shadowrocket",
            appPath: "/Applications/Shadowrocket.app",
            bundleId: "com.liguangming.Shadowrocket",
            processNames: ["Shadowrocket"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: "Shadowrocket",
            role: .general,
            defaultPinned: true,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "antify",
            name: "Antify",
            appPath: "/Applications/Antify.app",
            bundleId: "com.lester.Antify",
            processNames: ["Antify"],
            coreProcessNames: ["com.lester.Antify.AntifyCore"],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: true
        ),
        ProxyAppProfile(
            id: "pangeavpn",
            name: "PangeaVPN",
            appPath: "/Applications/PangeaVPN.app",
            bundleId: "com.pangea.pangeavpn",
            processNames: ["PangeaVPN"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "topsap",
            name: "TopSAP",
            appPath: "/Applications/TopSAP.app",
            bundleId: "com.electron.topsap",
            processNames: ["TopSAP"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "zodaccess",
            name: "ZodAccess",
            appPath: "/Applications/ZodAccess.app",
            bundleId: "com.zacctech.zodaccess",
            processNames: ["ZodAccess"],
            coreProcessNames: ["com.zacctech.zodaccess.sysext"],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "clashmac",
            name: "ClashMac",
            appPath: "/Applications/ClashMac.app",
            bundleId: "app.clashmac",
            processNames: ["ClashMac"],
            coreProcessNames: ["ClashMacCore"],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "clash-hako",
            name: "Clash",
            appPath: "/Applications/Clash.app",
            bundleId: "com.hako.network",
            processNames: ["Clash"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "stash",
            name: "Stash",
            appPath: "/Applications/Stash.app",
            bundleId: "ws.stash.app.mac",
            processNames: ["Stash"],
            coreProcessNames: ["StashCore"],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "v2rayn",
            name: "v2rayN",
            appPath: "/Applications/v2rayN.app",
            bundleId: "2dust.v2rayN",
            processNames: ["v2rayN"],
            coreProcessNames: ["xray", "sing-box"],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "hzvpn",
            name: "HZVPN",
            appPath: "/Applications/HZVPN.app",
            bundleId: "com.idtkl.huozhongvpn.macos",
            processNames: ["HZVPN"],
            coreProcessNames: ["com.idtkl.huozhongvpn.macextension"],
            tunHint: nil,
            ncServiceName: "HZVPN",
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "ppvpn",
            name: "PPVPN",
            appPath: "/Applications/PPVPN.app",
            bundleId: "com.peakpassvpn.ppvpn.desktop",
            processNames: ["PPVPN"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "quickq",
            name: "QuickQ For Mac",
            appPath: "/Applications/QuickQ For Mac.app",
            bundleId: "io.quickqmacos",
            processNames: ["QuickQ For Mac"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "singlink",
            name: "星连VPN",
            appPath: "/Applications/SingLinkVPN.app",
            bundleId: "com.singlink.vpn",
            processNames: ["SingLinkVPN"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "awcloud",
            name: "阿伟云",
            appPath: "/Applications/阿伟云.app",
            bundleId: "com.awcloud.client",
            processNames: ["阿伟云"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "luoyun",
            name: "Luoyun",
            appPath: "/Applications/Luoyun.app",
            bundleId: "com.luoyun.app",
            processNames: ["Luoyun"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "yzcloud",
            name: "影子",
            appPath: "/Applications/影子.app",
            bundleId: "com.yzcloud.client",
            processNames: ["影子"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "jumeng",
            name: "聚盟云",
            appPath: "/Applications/聚盟云.app",
            bundleId: "com.jumengcloud",
            processNames: ["聚盟云"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
        ProxyAppProfile(
            id: "jgjs",
            name: "JGJS",
            appPath: "/Applications/JGJS.app",
            bundleId: "JGJS",
            processNames: ["jgjs", "JGJS"],
            coreProcessNames: [],
            tunHint: nil,
            ncServiceName: nil,
            role: .general,
            defaultPinned: false,
            supportsIdleCheck: false
        ),
    ]

    static let dormantHelpers: [DormantHelperSpec] = [
        DormantHelperSpec(id: "clash-verge-service", processName: "clash-verge-service", ownerAppName: "Clash Verge 服务"),
        DormantHelperSpec(id: "clashmac-helper", processName: "app.clashmac.helper", ownerAppName: "ClashMac Helper"),
        DormantHelperSpec(id: "pangea-daemon", processName: "PangeaDaemon", ownerAppName: "PangeaVPN 守护进程"),
        DormantHelperSpec(id: "local-topserv", processName: "LocalTopserv", ownerAppName: "TopSAP 后台服务"),
        DormantHelperSpec(id: "singlink-helper", processName: "network.singlink.core.helper", ownerAppName: "星连VPN Helper"),
        DormantHelperSpec(id: "ppvpn-agent", processName: "PPVPN Agent", ownerAppName: "PPVPN 登录项"),
    ]

    static func installedApps() -> [ProxyAppProfile] {
        allApps.filter { $0.isInstalled }
    }
}
