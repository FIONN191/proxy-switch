import AppKit
import Foundation
import SQLite3

struct EvaluationInput {
    let timestamp: Date
    let installedApps: [ProxyAppProfile]
    let runningGuiBundleIds: [String: [Int32]]
    let processRecords: [ProcessRecord]
    let connectedVpnServices: Set<String>
    let utunInterfaces: [UtunInterfaceInfo]
    let systemProxy: SystemProxyState
    let dnsServers: [String]
    let anthropicSockets: [AnthropicSocketInfo]
    let protection: ProtectionLayerStatus
    let antifyIsIdle: Bool
    let ignoreIdleAntify: Bool
    let tokenMonitorClaudePollingEnabled: Bool
    let xingyunNodeCheck: XingyunNodeCheckStatus

    init(
        timestamp: Date,
        installedApps: [ProxyAppProfile],
        runningGuiBundleIds: [String: [Int32]],
        processRecords: [ProcessRecord],
        connectedVpnServices: Set<String>,
        utunInterfaces: [UtunInterfaceInfo],
        systemProxy: SystemProxyState,
        dnsServers: [String],
        anthropicSockets: [AnthropicSocketInfo],
        protection: ProtectionLayerStatus,
        antifyIsIdle: Bool,
        ignoreIdleAntify: Bool,
        tokenMonitorClaudePollingEnabled: Bool = true,
        xingyunNodeCheck: XingyunNodeCheckStatus = .notApplicable
    ) {
        self.timestamp = timestamp
        self.installedApps = installedApps
        self.runningGuiBundleIds = runningGuiBundleIds
        self.processRecords = processRecords
        self.connectedVpnServices = connectedVpnServices
        self.utunInterfaces = utunInterfaces
        self.systemProxy = systemProxy
        self.dnsServers = dnsServers
        self.anthropicSockets = anthropicSockets
        self.protection = protection
        self.antifyIsIdle = antifyIsIdle
        self.ignoreIdleAntify = ignoreIdleAntify
        self.tokenMonitorClaudePollingEnabled = tokenMonitorClaudePollingEnabled
        self.xingyunNodeCheck = xingyunNodeCheck
    }
}

enum XingyunNodeEvaluator {
    nonisolated static func ipv4Subnet24(of ip: String) -> String? {
        let parts = ip.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count == 4 else { return nil }
        for part in parts {
            guard UInt8(part) != nil else { return nil }
        }
        return "\(parts[0]).\(parts[1]).\(parts[2])."
    }

    nonisolated static func parseGeoIPResponse(
        data: Data,
        routeEpoch: String,
        windowNodeName: String? = nil,
        now: Date = Date()
    ) -> XingyunExitObservation? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let success = obj["success"] as? Bool, !success {
            return nil
        }
        guard let rawIP = obj["ip"] as? String else { return nil }
        let ip = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else { return nil }

        let rawCC: String = {
            if let cc = obj["country_code"] as? String, !cc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return cc
            }
            if let c = obj["country"] as? String, c.trimmingCharacters(in: .whitespacesAndNewlines).count == 2 {
                return c
            }
            return ""
        }()
        let countryCode = rawCC.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !countryCode.isEmpty else { return nil }

        let country = ((obj["country"] as? String) ?? countryCode).trimmingCharacters(in: .whitespacesAndNewlines)
        let city = ((obj["city"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let connection = obj["connection"] as? [String: Any]

        var asn: Int? = (obj["asn"] as? Int) ?? (connection?["asn"] as? Int)
        if asn == nil, let asnStr = obj["asn"] as? String {
            asn = Int(asnStr.replacingOccurrences(of: "AS", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces))
        }
        if asn == nil, let orgStr = obj["org"] as? String {
            let trimmed = orgStr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.uppercased().hasPrefix("AS") {
                let token = trimmed.dropFirst(2).prefix(while: { $0.isNumber })
                asn = Int(token)
            }
        }

        var rawOrg = (obj["isp"] as? String)
            ?? (connection?["isp"] as? String)
            ?? (obj["organization"] as? String)
            ?? (obj["org"] as? String)
            ?? (connection?["org"] as? String)
            ?? ""
        rawOrg = rawOrg.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawOrg.uppercased().hasPrefix("AS"),
           let spaceIdx = rawOrg.firstIndex(of: " ") {
            let prefixDigits = rawOrg[rawOrg.index(rawOrg.startIndex, offsetBy: 2)..<spaceIdx]
            if !prefixDigits.isEmpty && prefixDigits.allSatisfy({ $0.isNumber }) {
                rawOrg = String(rawOrg[rawOrg.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespaces)
            }
        }

        let cleanNodeName = windowNodeName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return XingyunExitObservation(
            ip: ip,
            countryCode: countryCode,
            country: country,
            city: city,
            asn: asn,
            org: rawOrg,
            windowNodeName: (cleanNodeName?.isEmpty == false) ? cleanNodeName : nil,
            routeEpoch: routeEpoch,
            observedAt: now
        )
    }

    nonisolated static func extractWindowNodeName(from texts: [String]) -> String? {
        let cleaned = texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let headers = Set(["node selection", "节点选择", "选择节点", "线路选择"])
        let stopMarkers = Set(["app selection", "accelerate all apps", "smart bypass", "auto start", "应用选择", "全局加速", "智能分流"])

        for idx in cleaned.indices {
            let lower = cleaned[idx].lowercased()
            guard headers.contains(lower) else { continue }
            let upperBound = min(cleaned.count, idx + 5)
            for j in (idx + 1)..<upperBound {
                let candidate = stripLeadingFlagEmojis(cleaned[j])
                let candLower = candidate.lowercased()
                if candidate.isEmpty || headers.contains(candLower) { continue }
                if stopMarkers.contains(candLower) || candLower.hasPrefix("status:") || candLower.hasPrefix("状态") {
                    break
                }
                if candidate.count >= 2 && candidate.count <= 64 {
                    return candidate
                }
            }
        }
        return nil
    }

    nonisolated private static func stripLeadingFlagEmojis(_ text: String) -> String {
        var scalars = text.unicodeScalars[...]
        while let first = scalars.first {
            let v = first.value
            let isRegionalIndicator = (0x1F1E6...0x1F1FF).contains(v)
            let isSpaceOrControl = CharacterSet.whitespacesAndNewlines.contains(first) || v == 0xFE0F || v == 0x200D
            if isRegionalIndicator || isSpaceOrControl {
                scalars = scalars.dropFirst()
            } else {
                break
            }
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func normalizeNodeName(_ raw: String) -> String {
        stripLeadingFlagEmojis(raw)
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    nonisolated static func evaluate(
        enforceLock: Bool,
        pinned: PinnedXingyunNode?,
        observed: XingyunExitObservation?,
        isProbing: Bool,
        probeError: String?,
        windowNodeName: String? = nil
    ) -> XingyunNodeCheckStatus {
        guard enforceLock else {
            return XingyunNodeCheckStatus(
                verdict: .notApplicable,
                enforceLock: false,
                pinnedNode: pinned,
                observed: observed,
                reason: "星云节点锁定已关闭"
            )
        }
        guard let pinned = pinned else {
            return XingyunNodeCheckStatus(
                verdict: .unpinned,
                enforceLock: true,
                pinnedNode: nil,
                observed: observed,
                reason: "尚未锁定 Claude 专属星云节点"
            )
        }

        let liveNodeName = windowNodeName ?? observed?.windowNodeName
        if let expectedName = pinned.expectedWindowNodeName, !expectedName.isEmpty,
           let liveName = liveNodeName, !liveName.isEmpty {
            if normalizeNodeName(liveName) != normalizeNodeName(expectedName) {
                return XingyunNodeCheckStatus(
                    verdict: .mismatch,
                    enforceLock: true,
                    pinnedNode: pinned,
                    observed: observed,
                    reason: "星云窗口节点为「\(liveName)」，与锁定的「\(expectedName)」不一致"
                )
            }
        }

        if isProbing {
            return XingyunNodeCheckStatus(
                verdict: .verifying,
                enforceLock: true,
                pinnedNode: pinned,
                observed: observed,
                reason: "正在核验星云当前出口 IP 与运营商..."
            )
        }

        guard let observed = observed else {
            return XingyunNodeCheckStatus(
                verdict: .probeFailed,
                enforceLock: true,
                pinnedNode: pinned,
                observed: nil,
                reason: probeError ?? "无法核验星云出口 IP，请点「立即体检」重试"
            )
        }

        if observed.countryCode.uppercased() != pinned.expectedCountryCode.uppercased() {
            return XingyunNodeCheckStatus(
                verdict: .mismatch,
                enforceLock: true,
                pinnedNode: pinned,
                observed: observed,
                reason: "出口地区为 \(observed.countryCode)（\(observed.ip)），与锁定的 \(pinned.expectedCountryCode) 不一致"
            )
        }

        if let expectedASN = pinned.expectedASN, let observedASN = observed.asn {
            if expectedASN != observedASN {
                return XingyunNodeCheckStatus(
                    verdict: .mismatch,
                    enforceLock: true,
                    pinnedNode: pinned,
                    observed: observed,
                    reason: "出口运营商 AS\(observedASN)（\(observed.org)）与锁定的 AS\(expectedASN) 不一致"
                )
            }
        } else if !pinned.expectedOrg.isEmpty && !observed.org.isEmpty {
            let expFirst = pinned.expectedOrg.lowercased().split(separator: " ").first.map(String.init) ?? ""
            let obsLower = observed.org.lowercased()
            if !expFirst.isEmpty && !obsLower.contains(expFirst) {
                return XingyunNodeCheckStatus(
                    verdict: .mismatch,
                    enforceLock: true,
                    pinnedNode: pinned,
                    observed: observed,
                    reason: "出口运营商「\(observed.org)」与锁定的「\(pinned.expectedOrg)」不一致"
                )
            }
        }

        let exactIPMatch = observed.ip == pinned.expectedIP
        let subnet24Match: Bool = {
            guard let expectedSub = pinned.expectedSubnet24,
                  let observedSub = ipv4Subnet24(of: observed.ip) else {
                return false
            }
            return expectedSub == observedSub
        }()
        if !exactIPMatch && !subnet24Match {
            return XingyunNodeCheckStatus(
                verdict: .mismatch,
                enforceLock: true,
                pinnedNode: pinned,
                observed: observed,
                reason: "出口 IP \(observed.ip) 不在锁定的 \(pinned.expectedIP)（/24 网段）内"
            )
        }

        let matchNote = exactIPMatch ? "IP 精确匹配" : "同 /24 网段与同运营商匹配"
        return XingyunNodeCheckStatus(
            verdict: .matched,
            enforceLock: true,
            pinnedNode: pinned,
            observed: observed,
            reason: "已命中专属节点（\(matchNote)）"
        )
    }
}

final class XingyunNodeMonitor: @unchecked Sendable {
    static let shared = XingyunNodeMonitor()
    private static let enforceKey = "ProxySwitch.enforceXingyunNodeLock"
    private static let pinnedNodeKey = "ProxySwitch.pinnedXingyunNode"
    private static let nbappInfoRelPath = "Library/Application Support/nbapp/info"
    private static let probeEndpoints = [
        "https://api.ip.sb/geoip",
        "https://ipinfo.io/json",
        "https://ipwho.is/",
    ]
    private static let cacheTTL: TimeInterval = 300
    private static let failureRetryInterval: TimeInterval = 15

    private let lock = NSLock()
    private var cachedObservation: XingyunExitObservation?
    private var cachedEpoch: String?
    private var isProbing = false
    private var lastProbeError: String?
    private var lastFailureAt: Date?

    var onObservationUpdated: (() -> Void)?

    var enforceLock: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            if UserDefaults.standard.object(forKey: Self.enforceKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.enforceKey)
        }
        set {
            lock.lock()
            UserDefaults.standard.set(newValue, forKey: Self.enforceKey)
            lock.unlock()
        }
    }

    var pinnedNode: PinnedXingyunNode? {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let data = UserDefaults.standard.data(forKey: Self.pinnedNodeKey) else {
                return nil
            }
            return try? JSONDecoder().decode(PinnedXingyunNode.self, from: data)
        }
        set {
            lock.lock()
            if let node = newValue, let data = try? JSONEncoder().encode(node) {
                UserDefaults.standard.set(data, forKey: Self.pinnedNodeKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.pinnedNodeKey)
            }
            lock.unlock()
        }
    }

    func invalidateCache() {
        lock.lock()
        cachedEpoch = nil
        cachedObservation = nil
        lastFailureAt = nil
        lastProbeError = nil
        lock.unlock()
    }

    func resetWhenXingyunInactive() {
        lock.lock()
        if cachedEpoch != nil || cachedObservation != nil || lastProbeError != nil {
            cachedEpoch = nil
            cachedObservation = nil
            lastProbeError = nil
            lastFailureAt = nil
        }
        lock.unlock()
    }

    static func readNbappInfoStamp() -> String {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(nbappInfoRelPath)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return "missing"
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return "\(Int64(mtime * 1000)):\(size)"
    }

    func evaluateForActiveXingyun(
        routeEpoch: String,
        windowNodeName: String?,
        allowSyncProbe: Bool = false,
        proxyPort: Int? = nil,
        preferIpInfoOnly: Bool = false
    ) -> XingyunNodeCheckStatus {
        let enforce = enforceLock
        let pinned = pinnedNode
        let now = Date()

        lock.lock()
        let epochChanged = (cachedEpoch != routeEpoch)
        if epochChanged {
            cachedObservation = nil
            lastProbeError = nil
            lastFailureAt = nil
        }
        let staleCache: Bool = {
            guard let obs = cachedObservation else { return true }
            return now.timeIntervalSince(obs.observedAt) > Self.cacheTTL
        }()
        let canRetryFailure: Bool = {
            guard let failAt = lastFailureAt else { return true }
            return now.timeIntervalSince(failAt) >= Self.failureRetryInterval
        }()
        let shouldStartProbe = !isProbing && (epochChanged || (staleCache && canRetryFailure))
        if shouldStartProbe && !allowSyncProbe {
            isProbing = true
            cachedEpoch = routeEpoch
        }
        let currentObs = cachedObservation
        let currentProbing = isProbing
        let currentError = lastProbeError
        lock.unlock()

        if shouldStartProbe && allowSyncProbe {
            let (obs, err) = Self.probeExitSynchronously(
                routeEpoch: routeEpoch,
                windowNodeName: windowNodeName,
                proxyPort: proxyPort,
                preferIpInfoOnly: preferIpInfoOnly
            )
            lock.lock()
            cachedEpoch = routeEpoch
            cachedObservation = obs
            lastProbeError = err
            lastFailureAt = (obs == nil) ? Date() : nil
            isProbing = false
            lock.unlock()
            return XingyunNodeEvaluator.evaluate(
                enforceLock: enforce,
                pinned: pinned,
                observed: obs,
                isProbing: false,
                probeError: err,
                windowNodeName: windowNodeName
            )
        }

        if shouldStartProbe {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self else { return }
                let (obs, err) = Self.probeExitSynchronously(
                    routeEpoch: routeEpoch,
                    windowNodeName: windowNodeName,
                    proxyPort: proxyPort,
                    preferIpInfoOnly: preferIpInfoOnly
                )
                self.lock.lock()
                if self.cachedEpoch == routeEpoch {
                    self.cachedObservation = obs
                    self.lastProbeError = err
                    self.lastFailureAt = (obs == nil) ? Date() : nil
                }
                self.isProbing = false
                let callback = self.onObservationUpdated
                self.lock.unlock()
                callback?()
            }
        }

        return XingyunNodeEvaluator.evaluate(
            enforceLock: enforce,
            pinned: pinned,
            observed: currentObs,
            isProbing: currentProbing,
            probeError: currentError,
            windowNodeName: windowNodeName
        )
    }

    func probeAndPinCurrentNode(
        routeEpoch: String,
        windowNodeName: String?,
        proxyPort: Int? = nil,
        preferIpInfoOnly: Bool = false
    ) -> Result<PinnedXingyunNode, NSError> {
        let (obs, err) = Self.probeExitSynchronously(
            routeEpoch: routeEpoch,
            windowNodeName: windowNodeName,
            proxyPort: proxyPort,
            preferIpInfoOnly: preferIpInfoOnly
        )
        guard let obs = obs else {
            return .failure(NSError(
                domain: "XingyunNodeMonitor",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: err ?? "获取当前 Claude 出口 IP 失败"]
            ))
        }
        let label: String = {
            if let win = obs.windowNodeName, !win.isEmpty {
                return win
            }
            if !obs.city.isEmpty {
                return "\(obs.countryCode) · \(obs.city)"
            }
            return "\(obs.countryCode) · \(obs.org.isEmpty ? obs.ip : obs.org)"
        }()
        let pinned = PinnedXingyunNode(
            label: label,
            expectedIP: obs.ip,
            expectedSubnet24: XingyunNodeEvaluator.ipv4Subnet24(of: obs.ip),
            expectedCountryCode: obs.countryCode,
            expectedASN: obs.asn,
            expectedOrg: obs.org,
            expectedWindowNodeName: obs.windowNodeName,
            pinnedAt: Date()
        )
        pinnedNode = pinned
        enforceLock = true
        lock.lock()
        cachedEpoch = routeEpoch
        cachedObservation = obs
        lastProbeError = nil
        lastFailureAt = nil
        isProbing = false
        lock.unlock()
        return .success(pinned)
    }

    private static func probeExitSynchronously(
        routeEpoch: String,
        windowNodeName: String?,
        proxyPort: Int? = nil,
        preferIpInfoOnly: Bool = false
    ) -> (XingyunExitObservation?, String?) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.5
        config.timeoutIntervalForResource = 4.5
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if let port = proxyPort, port > 0 {
            config.connectionProxyDictionary = [
                "HTTPEnable": 1,
                "HTTPProxy": "127.0.0.1",
                "HTTPPort": port,
                "HTTPSEnable": 1,
                "HTTPSProxy": "127.0.0.1",
                "HTTPSPort": port,
            ]
        }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let targets = preferIpInfoOnly ? ["https://ipinfo.io/json"] : probeEndpoints
        var lastError = "GeoIP 出口核验超时"
        for endpoint in targets {
            guard let url = URL(string: endpoint) else { continue }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 3.5)
            req.setValue("ProxySwitch/1.0", forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")

            let sem = DispatchSemaphore(value: 0)
            var responseData: Data?
            var requestErr: Error?
            var statusCode = 0

            let task = session.dataTask(with: req) { data, resp, error in
                responseData = data
                requestErr = error
                statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
                sem.signal()
            }
            task.resume()
            if sem.wait(timeout: .now() + 4.0) == .timedOut {
                task.cancel()
                lastError = "出口核验超时（\(url.host ?? endpoint)）"
                continue
            }
            if let requestErr {
                lastError = "出口核验失败：\(requestErr.localizedDescription)"
                continue
            }
            guard statusCode == 200, let data = responseData else {
                lastError = "出口核验接口返回 HTTP \(statusCode)"
                continue
            }
            if let obs = XingyunNodeEvaluator.parseGeoIPResponse(
                data: data,
                routeEpoch: routeEpoch,
                windowNodeName: windowNodeName
            ) {
                return (obs, nil)
            }
            lastError = "出口核验接口返回格式无法解析"
        }
        return (nil, lastError)
    }
}

enum SnapshotEvaluator {
    static func evaluate(input: EvaluationInput) -> NetworkSnapshot {
        var appStatuses: [RuntimeAppStatus] = []
        var activeIds: [String] = []

        for app in input.installedApps {
            var guiPids = input.runningGuiBundleIds[app.bundleId] ?? []
            if guiPids.isEmpty {
                for proc in input.processRecords {
                    let base = URL(fileURLWithPath: proc.comm).lastPathComponent
                    if app.processNames.contains(base) {
                        guiPids.append(proc.pid)
                    } else if proc.fullCommand.contains(app.appPath + "/Contents/MacOS/") {
                        guiPids.append(proc.pid)
                    }
                }
            }
            guiPids = Array(Set(guiPids)).sorted()

            var corePids: [Int32] = []
            for proc in input.processRecords {
                let base = URL(fileURLWithPath: proc.comm).lastPathComponent
                for core in app.coreProcessNames {
                    if base == core || proc.fullCommand.contains(core) {
                        corePids.append(proc.pid)
                    }
                }
            }
            corePids = Array(Set(corePids)).sorted()

            let vpnConnected = app.ncServiceName.map { input.connectedVpnServices.contains($0) } ?? false
            let isIdleDirect = (app.id == "antify") ? input.antifyIsIdle : false

            let status = RuntimeAppStatus(
                profile: app,
                guiPids: guiPids,
                corePids: corePids,
                vpnConnected: vpnConnected,
                isIdleDirect: isIdleDirect
            )
            appStatuses.append(status)

            if status.isEffectiveActive(ignoreIdleAntify: input.ignoreIdleAntify) {
                activeIds.append(app.id)
            }
        }

        let dormantHelpers: [DormantHelperStatus] = ProxyCatalog.dormantHelpers.compactMap { spec in
            let pids = input.processRecords.compactMap { proc -> Int32? in
                let base = URL(fileURLWithPath: proc.comm).lastPathComponent
                if base == spec.processName || proc.fullCommand.contains(spec.processName) {
                    return proc.pid
                }
                return nil
            }
            guard !pids.isEmpty else { return nil }
            return DormantHelperStatus(
                id: spec.id,
                processName: spec.processName,
                ownerAppName: spec.ownerAppName,
                pids: Array(Set(pids)).sorted()
            )
        }

        var claudeCliPids: [Int32] = []
        var claudeDesktopPids: [Int32] = []
        var tokenMonitorPids: [Int32] = []

        if let desktopPids = input.runningGuiBundleIds["com.anthropic.claudefordesktop"] {
            claudeDesktopPids.append(contentsOf: desktopPids)
        }
        for proc in input.processRecords {
            let base = URL(fileURLWithPath: proc.comm).lastPathComponent
            if base == "claude" || proc.fullCommand.contains("/.local/share/claude/versions/") {
                claudeCliPids.append(proc.pid)
            } else if proc.fullCommand.contains("/Applications/Claude.app/Contents/MacOS/") {
                claudeDesktopPids.append(proc.pid)
            } else if proc.fullCommand.contains("/Applications/Token Monitor.app/") {
                tokenMonitorPids.append(proc.pid)
            }
        }
        claudeCliPids = Array(Set(claudeCliPids)).sorted()
        claudeDesktopPids = Array(Set(claudeDesktopPids)).sorted()
        tokenMonitorPids = Array(Set(tokenMonitorPids)).sorted()

        let directLeakCount = input.anthropicSockets.filter { $0.isDirectPhysical }.count
        let xingyunTun = input.utunInterfaces.first { $0.name.hasPrefix("utun") && $0.isUp && $0.ipv4 == "172.18.0.1" }
            ?? input.utunInterfaces.first { $0.name.hasPrefix("utun") && $0.isUp && ($0.ipv4?.hasPrefix("172.18.") == true) }
        let xingyunTunUp = xingyunTun != nil
        let xingyunTunName = xingyunTun?.name ?? "utun*"
        let xingyunTunIP = xingyunTun?.ipv4 ?? "172.18.0.1"
        let xingyunDnsReady = input.dnsServers.contains("172.18.0.2")
        let xingyunRunning = activeIds.contains("xingyun")
        let dirtyProxyWithXingyun = xingyunRunning && input.systemProxy.anyEnabled

        let activeAppId: String? = (activeIds.count == 1) ? activeIds.first : nil
        let conflictAppIds: [String] = (activeIds.count >= 2) ? activeIds : []

        let verdict: SwitchVerdict
        let headline: String
        let detail: String

        let activeTokenMonitorRiskPids = input.tokenMonitorClaudePollingEnabled ? tokenMonitorPids : []
        let tmSlashNote = input.tokenMonitorClaudePollingEnabled ? " / Token Monitor" : ""
        let tmAndNote = input.tokenMonitorClaudePollingEnabled ? "与 Token Monitor" : ""
        let tmSafeSuffix = (!tokenMonitorPids.isEmpty && !input.tokenMonitorClaudePollingEnabled)
            ? "（Token Monitor 已禁 Claude 轮询，可安全监测 Antigravity）"
            : ""

        if !conflictAppIds.isEmpty {
            let names = conflictAppIds.compactMap { id in
                appStatuses.first(where: { $0.profile.id == id })?.profile.name
            }.joined(separator: " + ")
            verdict = .conflict
            headline = "检测到多代理同时运行（\(names)）"
            detail = "多个代理客户端同时运行可能争抢 utun 路由与 DNS，请通过一键切换清理多余代理。"
        } else if directLeakCount > 0 {
            verdict = .attention
            headline = "警告：检测到 \(directLeakCount) 条物理网卡直连 Anthropic 连接"
            detail = "请先退出 Claude\(tmSlashNote)，确认星云就绪后再重开，避免旧长连接残留泄露真实 IP。"
        } else if dirtyProxyWithXingyun {
            verdict = .attention
            headline = "警告：星云运行时存在残留系统代理"
            detail = "当前系统代理处于开启状态（\(input.systemProxy.summaryText)），可能导致桌面端或浏览器绕过星云 TUN（\(xingyunTunName)）。"
        } else if activeAppId == "xingyun" {
            if xingyunTunUp && xingyunDnsReady {
                let claudeRunning = !claudeCliPids.isEmpty || !claudeDesktopPids.isEmpty || !activeTokenMonitorRiskPids.isEmpty
                if input.xingyunNodeCheck.blocksClaudeSafe {
                    verdict = .attention
                    let claudeWarn = claudeRunning
                        ? "检测到 Claude 仍在运行，请立刻退出或切回专属节点！"
                        : "请切回已锁定的星云节点并确认绿灯后再开启 Claude。"
                    switch input.xingyunNodeCheck.verdict {
                    case .unpinned:
                        headline = "星云已连接，但尚未锁定 Claude 专属节点"
                        detail = "为防星云切到其他节点误亮绿灯，请先切到「澳洲-住宅 1」后点击「锁定当前节点」。"
                    case .verifying:
                        headline = "星云已连接 · 正在核验当前出口节点..."
                        detail = "\(input.xingyunNodeCheck.reason) 核验命中锁定节点前暂不亮绿灯。"
                    case .mismatch:
                        headline = "警告：星云当前节点不匹配已锁定的专属节点！"
                        detail = "\(input.xingyunNodeCheck.reason)。\(claudeWarn)"
                    case .probeFailed:
                        headline = "星云出口核验失败 · 暂不放行绿灯"
                        detail = "\(input.xingyunNodeCheck.reason)。\(claudeWarn)"
                    case .matched, .notApplicable:
                        headline = "星云加速器已就绪 · Claude 安全可用"
                        detail = "\(xingyunTunName) (\(xingyunTunIP)) 与系统 DNS (172.18.0.2) 正常接管，系统代理已关闭。"
                    }
                } else {
                    verdict = .claudeSafe
                    headline = "星云加速器已就绪 · Claude 安全可用"
                    if let obs = input.xingyunNodeCheck.observed, input.xingyunNodeCheck.verdict == .matched {
                        let nodeTag = obs.windowNodeName ?? input.xingyunNodeCheck.pinnedNode?.label ?? obs.countryCode
                        let asnPart = obs.asn.map { " · AS\($0)" } ?? ""
                        detail = "已锁定节点「\(nodeTag)」(\(obs.countryCode) · \(obs.ip)\(asnPart)) · \(xingyunTunName) 与 DNS 正常。"
                    } else {
                        detail = "\(xingyunTunName) (\(xingyunTunIP)) 与系统 DNS (172.18.0.2) 正常接管，系统代理已关闭。"
                    }
                }
            } else {
                verdict = .attention
                headline = "星云已启动，但 TUN 尚未就绪"
                detail = "正在等待 astral-tun 拉起星云 TUN (172.18.0.1) 与系统 DNS (172.18.0.2)，请暂勿启动 Claude。"
            }
        } else if let activeId = activeAppId,
                  let activeProfile = appStatuses.first(where: { $0.profile.id == activeId })?.profile {
            let claudeRunning = !claudeCliPids.isEmpty || !claudeDesktopPids.isEmpty || !activeTokenMonitorRiskPids.isEmpty
            if activeProfile.id == "clash-verge" {
                let cv = input.protection.clashVergeRuntime
                let rejectCount = input.protection.clashVergeRejectCount
                if cv.isGlobalMode {
                    verdict = .attention
                    headline = "警告：Clash Verge 处于全局模式（分流与防封规则已失效）"
                    detail = "全局模式会跳过全部 rules（导致钉钉等国内流量绕远，且 Claude 分流/REJECT 规则均不生效），请立即切回「规则 (rule)」模式。"
                } else if cv.isSplitPinnedStrict {
                    if input.xingyunNodeCheck.blocksClaudeSafe {
                        verdict = .attention
                        let claudeWarn = claudeRunning
                            ? "检测到 Claude 仍在运行，请立刻退出或复核出口！"
                            : "核验命中锁定节点前暂不亮绿灯。"
                        switch input.xingyunNodeCheck.verdict {
                        case .unpinned:
                            headline = "Clash Verge 分流已就绪，但尚未锁定专属节点指纹"
                            detail = "已检测到 \(cv.liveClaudePinnedRuleCount) 条 Claude 分流锁向「\(cv.claudeGroupCurrent)」，请点击「锁定当前节点」完成校验。"
                        case .verifying:
                            headline = "Clash Verge 分流运行中 · 正在核验 Claude 出口..."
                            detail = "\(input.xingyunNodeCheck.reason) \(claudeWarn)"
                        case .mismatch:
                            headline = "警告：Clash Verge 的 Claude 出口与锁定节点不匹配！"
                            detail = "\(input.xingyunNodeCheck.reason)。\(claudeWarn)"
                        case .probeFailed:
                            headline = "Clash Verge Claude 出口核验失败 · 暂不放行绿灯"
                            detail = "\(input.xingyunNodeCheck.reason)。\(claudeWarn)"
                        case .matched, .notApplicable:
                            headline = "Clash Verge 分流已就绪 · Claude 锁定「澳洲-住宅1」"
                            detail = "rule 模式 · \(cv.liveClaudePinnedRuleCount) 条 Claude 分流。"
                        }
                    } else {
                        verdict = .claudeSafe
                        let tunNote = cv.tunEnabled ? "TUN 已开" : "TUN 未开（仅系统代理接管，CLI 请走 127.0.0.1:\(cv.mixedPort)）"
                        headline = "Clash Verge 分流已就绪 · Claude 锁定「澳洲-住宅1」"
                        if let obs = input.xingyunNodeCheck.observed, input.xingyunNodeCheck.verdict == .matched {
                            let asnPart = obs.asn.map { " · AS\($0)" } ?? ""
                            detail = "rule 模式 · \(cv.liveClaudePinnedRuleCount) 条分流 + \(cv.claudeIPv6RejectCount) 条 IPv6 拦截 · 出口 \(obs.countryCode) \(obs.ip)\(asnPart) · \(tunNote)。"
                        } else {
                            detail = "rule 模式 · \(cv.liveClaudePinnedRuleCount) 条分流 + \(cv.claudeIPv6RejectCount) 条 IPv6 拦截 · \(tunNote)。"
                        }
                    }
                } else if cv.isReachable && cv.isBlockedStrict && !claudeRunning {
                    verdict = .generalProtected
                    headline = "Clash Verge 运行中 · 已屏蔽 Claude (\(cv.liveRejectRuleCount) 条 REJECT)"
                    detail = "rule 模式下所有 Anthropic/Claude 流量将被本地 REJECT 拦截，可放心使用其他节点。\(tmSafeSuffix)"
                } else if !cv.isReachable && rejectCount >= 10 && !claudeRunning {
                    verdict = .generalProtected
                    headline = "Clash Verge 运行中 · 已屏蔽 Claude (\(rejectCount) 条 REJECT)"
                    detail = "所有 Anthropic/Claude 流量将在本地被 REJECT 拦截，可放心使用其他节点。\(tmSafeSuffix)"
                } else if claudeRunning {
                    verdict = .attention
                    headline = "Clash Verge 运行中，但检测到 Claude 相关进程仍在运行"
                    detail = "当前既未启用完整 REJECT 拦截也未锁定单节点「澳洲-住宅1」分流，请立即核查或退出 Claude\(tmSlashNote)！"
                } else {
                    let countLabel = cv.isReachable ? "REJECT \(cv.liveRejectRuleCount) / 分流 \(cv.liveClaudePinnedRuleCount)" : "\(rejectCount) 条"
                    verdict = .generalUnprotected
                    headline = "Clash Verge 运行中 · 未检测到完整拦截或澳洲住宅1分流（\(countLabel)）"
                    detail = "请核对 Script.js 是否为 rule 模式且完整覆盖 Claude 域名与 IPv6 拦截。"
                }
            } else if activeProfile.role == .generalBlocked {
                let rejectCount = input.protection.flClashRejectCount
                if rejectCount >= 10 && !claudeRunning {
                    verdict = .generalProtected
                    headline = "\(activeProfile.name) 运行中 · 已屏蔽 Claude (\(rejectCount) 条 REJECT)"
                    detail = "所有 Anthropic/Claude 流量将在本地被 REJECT 拦截，可放心使用其他节点。\(tmSafeSuffix)"
                } else if claudeRunning {
                    verdict = .attention
                    headline = "\(activeProfile.name) 运行中，但检测到 Claude 相关进程仍在运行"
                    detail = "建议立即退出 Claude\(tmSlashNote)；如需使用 Claude 请切回星云加速器。"
                } else {
                    verdict = .generalUnprotected
                    headline = "\(activeProfile.name) 运行中 · 拦截规则不足 10 条（当前 \(rejectCount) 条）"
                    detail = "请核对全局 REJECT 规则是否被意外覆盖。"
                }
            } else if activeProfile.id == "shadowrocket" {
                let sr = input.protection.shadowrocket
                if claudeRunning {
                    verdict = .attention
                    headline = "Shadowrocket 运行中且检测到 Claude 相关进程未退出"
                    detail = "请立刻退出 Claude\(tmAndNote)；如需使用 Claude 请切回星云加速器。"
                } else if sr.isProtected {
                    verdict = .generalProtected
                    headline = "Shadowrocket 运行中 · 国内外分流 + 已屏蔽 Claude (\(sr.claudeModuleRejectCount)/8)"
                    detail = "当前处于「配置 (Config)」分流模式且已启用防 Claude 规则，可安全走其他节点。\(tmSafeSuffix)"
                } else if !sr.isSplitRouting {
                    verdict = .generalUnprotected
                    headline = "Shadowrocket 当前为 \(sr.routingMethod) 模式（未启用国内外分流与拦截规则）"
                    detail = "请在 ProxySwitch 中点击「预设小火箭分流」或在小火箭首页将全局路由改为「配置 (Config)」。"
                } else {
                    verdict = .generalUnprotected
                    headline = "Shadowrocket 已启用分流，但防 Claude 模块未完整激活（\(sr.claudeModuleRejectCount)/8）"
                    detail = "请点击右侧「小火箭内激活模块」或在 Shadowrocket 模块页开启 Block Claude 模块。"
                }
            } else {
                if claudeRunning {
                    verdict = .attention
                    headline = "\(activeProfile.name) 运行中且 Claude 未退出"
                    detail = "该代理未单独配置 Claude REJECT 规则，请立刻退出 Claude\(tmAndNote)！"
                } else {
                    verdict = .generalUnprotected
                    headline = "\(activeProfile.name) 运行中 · 请勿开启 Claude"
                    detail = "该代理为通用线路，切回星云加速器并确认绿灯后再使用 Claude。\(tmSafeSuffix)"
                }
            }
        } else {
            verdict = .directClean
            let pfNote = input.protection.pfAnchorInstalled ? "macOS pf 物理网卡兜底已开启" : "pf 物理网卡兜底未安装"
            headline = "当前无活跃代理（纯直连状态）"
            detail = "\(pfNote)。打开任意代理前确认 Claude\(tmSlashNote) 已处于关闭状态。\(tmSafeSuffix)"
        }

        return NetworkSnapshot(
            timestamp: input.timestamp,
            appStatuses: appStatuses,
            dormantHelpers: dormantHelpers,
            utunInterfaces: input.utunInterfaces,
            systemProxy: input.systemProxy,
            dnsServers: input.dnsServers,
            claudeCliPids: claudeCliPids,
            claudeDesktopPids: claudeDesktopPids,
            tokenMonitorPids: tokenMonitorPids,
            tokenMonitorClaudePollingEnabled: input.tokenMonitorClaudePollingEnabled,
            anthropicSockets: input.anthropicSockets,
            protection: input.protection,
            antifyIsIdle: input.antifyIsIdle,
            ignoreIdleAntify: input.ignoreIdleAntify,
            conflictAppIds: conflictAppIds,
            activeAppId: activeAppId,
            dirtySystemProxyWithXingyun: dirtyProxyWithXingyun,
            directLeakCount: directLeakCount,
            xingyunNodeCheck: input.xingyunNodeCheck,
            verdict: verdict,
            headline: headline,
            detailMessage: detail
        )
    }
}

enum SystemProbe {
    static func collect(installedApps: [ProxyAppProfile], ignoreIdleAntify: Bool) -> NetworkSnapshot {
        collect(installedApps: installedApps, ignoreIdleAntify: ignoreIdleAntify, allowSyncNodeProbe: false)
    }

    static func collect(
        installedApps: [ProxyAppProfile],
        ignoreIdleAntify: Bool,
        allowSyncNodeProbe: Bool
    ) -> NetworkSnapshot {
        let runningApps = NSWorkspace.shared.runningApplications
        var bundlePids: [String: [Int32]] = [:]
        for app in runningApps {
            if let bid = app.bundleIdentifier {
                bundlePids[bid, default: []].append(app.processIdentifier)
            }
        }

        let psOut = runCommand("/bin/ps", ["-axo", "pid=,comm="])
        let processRecords = parseProcessRecords(psOut)

        let proxyOut = runCommand("/usr/sbin/scutil", ["--proxy"])
        let systemProxy = parseScutilProxy(proxyOut)

        let dnsOut = runCommand("/usr/sbin/scutil", ["--dns"])
        let dnsServers = parseScutilDns(dnsOut)

        let ncOut = runCommand("/usr/sbin/scutil", ["--nc", "list"])
        let connectedVpn = parseConnectedNcServices(ncOut)

        let ifOut = runCommand("/sbin/ifconfig", [])
        let utuns = parseUtunInterfaces(ifOut)

        let netstatOut = runCommand("/usr/sbin/netstat", ["-anv", "-p", "tcp"])
        let sockets = parseAnthropicSockets(netstatOut)

        let antifyGuiRunning = !(bundlePids["com.lester.Antify"] ?? []).isEmpty
        let antifyCoreRunning = processRecords.contains { $0.comm.lowercased().contains("antifycore") }
        let antifyIdle = antifyGuiRunning && !antifyCoreRunning && !systemProxy.anyEnabled

        let clashVergeRunning = !(bundlePids["io.github.clash-verge-rev.clash-verge-rev"] ?? []).isEmpty
            || processRecords.contains { $0.comm.contains("verge-mihomo") || $0.fullCommand.contains("verge-mihomo") }
        let clashVergeRuntime: ClashVergeRuntimeStatus = clashVergeRunning ? readClashVergeRuntimeStatus() : .empty

        let shadowrocketRunning = !(bundlePids["com.liguangming.Shadowrocket"] ?? []).isEmpty
            || connectedVpn.contains("Shadowrocket")
        let protection = readProtectionLayerStatus(
            probeShadowrocketContainer: shadowrocketRunning,
            clashVergeRuntime: clashVergeRuntime
        )
        let tmClaudePollingEnabled = readTokenMonitorClaudePollingEnabled()

        let xingyunGuiPids = bundlePids["com.locklayertech.astral-win"] ?? []
        let xingyunCorePids = processRecords
            .filter { $0.comm.contains("astral-tun") || $0.fullCommand.contains("astral-tun") }
            .map(\.pid)
            .sorted()
        let xingyunTun = utuns.first { $0.name.hasPrefix("utun") && $0.isUp && $0.ipv4 == "172.18.0.1" }
            ?? utuns.first { $0.name.hasPrefix("utun") && $0.isUp && ($0.ipv4?.hasPrefix("172.18.") == true) }
        let xingyunReady = (!xingyunGuiPids.isEmpty || !xingyunCorePids.isEmpty)
            && xingyunTun != nil
            && dnsServers.contains("172.18.0.2")

        let xingyunNodeCheck: XingyunNodeCheckStatus
        if xingyunReady, let tun = xingyunTun {
            let coreKey = xingyunCorePids.map(String.init).joined(separator: ",")
            let infoStamp = XingyunNodeMonitor.readNbappInfoStamp()
            let routeEpoch = "\(tun.name)|\(tun.ipv4 ?? "")|\(coreKey)|\(infoStamp)"
            let windowNodeName = XingyunAutoStartManager.readVisibleXingyunNodeName(guiPids: xingyunGuiPids)
            xingyunNodeCheck = XingyunNodeMonitor.shared.evaluateForActiveXingyun(
                routeEpoch: routeEpoch,
                windowNodeName: windowNodeName,
                allowSyncProbe: allowSyncNodeProbe
            )
        } else if clashVergeRunning && !xingyunReady && clashVergeRuntime.isSplitPinnedStrict {
            let routeEpoch = "cv|\(clashVergeRuntime.mode)|\(clashVergeRuntime.tunEnabled)|\(clashVergeRuntime.claudeGroupCurrent)|\(clashVergeRuntime.liveClaudePinnedRuleCount)"
            let proxyPort = clashVergeRuntime.mixedPort > 0 ? clashVergeRuntime.mixedPort : 7897
            xingyunNodeCheck = XingyunNodeMonitor.shared.evaluateForActiveXingyun(
                routeEpoch: routeEpoch,
                windowNodeName: nil,
                allowSyncProbe: allowSyncNodeProbe,
                proxyPort: proxyPort,
                preferIpInfoOnly: true
            )
        } else {
            XingyunNodeMonitor.shared.resetWhenXingyunInactive()
            xingyunNodeCheck = .notApplicable
        }

        let input = EvaluationInput(
            timestamp: Date(),
            installedApps: installedApps,
            runningGuiBundleIds: bundlePids,
            processRecords: processRecords,
            connectedVpnServices: connectedVpn,
            utunInterfaces: utuns,
            systemProxy: systemProxy,
            dnsServers: dnsServers,
            anthropicSockets: sockets,
            protection: protection,
            antifyIsIdle: antifyIdle,
            ignoreIdleAntify: ignoreIdleAntify,
            tokenMonitorClaudePollingEnabled: tmClaudePollingEnabled,
            xingyunNodeCheck: xingyunNodeCheck
        )
        return SnapshotEvaluator.evaluate(input: input)
    }

    static func runCommand(_ launchPath: String, _ arguments: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    static func parseProcessRecords(_ output: String) -> [ProcessRecord] {
        var result: [ProcessRecord] = []
        for raw in output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            let cmd = String(parts[1]).trimmingCharacters(in: .whitespaces)
            result.append(ProcessRecord(pid: pid, comm: cmd, fullCommand: cmd))
        }
        return result
    }

    static func parseScutilProxy(_ output: String) -> SystemProxyState {
        var map: [String: String] = [:]
        for raw in output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let sep = line.range(of: " : ") else { continue }
            let k = String(line[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
            let v = String(line[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
            map[k] = v
        }
        return SystemProxyState(
            httpEnabled: map["HTTPEnable"] == "1",
            httpsEnabled: map["HTTPSEnable"] == "1",
            socksEnabled: map["SOCKSEnable"] == "1",
            pacEnabled: map["ProxyAutoConfigEnable"] == "1",
            httpHost: map["HTTPProxy"] ?? "",
            httpPort: Int(map["HTTPPort"] ?? "") ?? 0,
            socksHost: map["SOCKSProxy"] ?? "",
            socksPort: Int(map["SOCKSPort"] ?? "") ?? 0
        )
    }

    static func parseScutilDns(_ output: String) -> [String] {
        var seen: [String] = []
        for raw in output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("nameserver[") else { continue }
            if let colon = line.range(of: " : ") {
                let ip = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !ip.isEmpty && !seen.contains(ip) {
                    seen.append(ip)
                }
            }
        }
        return seen
    }

    static func parseConnectedNcServices(_ output: String) -> Set<String> {
        var connected: Set<String> = []
        for raw in output.split(separator: "\n") {
            let line = String(raw)
            guard line.contains("(Connected)") else { continue }
            if let firstQuote = line.firstIndex(of: "\""),
               let secondQuote = line[line.index(after: firstQuote)...].firstIndex(of: "\"") {
                let name = String(line[line.index(after: firstQuote)..<secondQuote])
                connected.insert(name)
            }
        }
        return connected
    }

    static func parseUtunInterfaces(_ output: String) -> [UtunInterfaceInfo] {
        var interfaces: [UtunInterfaceInfo] = []
        var currentName: String?
        var currentUp = false
        var currentIPv4: String?

        func flush() {
            if let name = currentName {
                interfaces.append(UtunInterfaceInfo(name: name, ipv4: currentIPv4, isUp: currentUp))
            }
        }

        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if !line.hasPrefix("\t") && !line.hasPrefix(" ") && !line.isEmpty {
                flush()
                currentName = nil
                currentUp = false
                currentIPv4 = nil
                if let colon = line.firstIndex(of: ":") {
                    let iface = String(line[..<colon])
                    if iface.hasPrefix("utun") {
                        currentName = iface
                        currentUp = line.contains("<UP,") || line.contains(",UP,") || line.contains(",UP>")
                    }
                }
            } else if currentName != nil {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("inet ") {
                    let comps = trimmed.split(separator: " ")
                    if comps.count >= 2 {
                        currentIPv4 = String(comps[1])
                    }
                }
            }
        }
        flush()
        return interfaces
    }

    static func parseAnthropicSockets(_ output: String) -> [AnthropicSocketInfo] {
        var result: [AnthropicSocketInfo] = []
        for raw in output.split(separator: "\n") {
            let line = String(raw)
            guard line.contains("ESTABLISHED") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 12 else { continue }
            let local = parts[3]
            let remote = parts[4]
            guard isAnthropicEndpoint(remote) else { continue }
            let localIp = stripPort(local)
            let isDirect = localIp.hasPrefix("192.168.") || localIp.hasPrefix("10.")
            let pid = Int32(parts[10]) ?? 0
            result.append(AnthropicSocketInfo(
                localAddress: local,
                remoteAddress: remote,
                pid: pid,
                isDirectPhysical: isDirect
            ))
        }
        return result
    }

    static func stripPort(_ addr: String) -> String {
        guard let dot = addr.lastIndex(of: ".") else { return addr }
        return String(addr[..<dot])
    }

    static func isAnthropicEndpoint(_ endpoint: String) -> Bool {
        let ip = stripPort(endpoint)
        let octets = ip.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        if octets[0] == 160 && octets[1] == 79 && (104...111).contains(octets[2]) {
            return true
        }
        if octets[0] == 153 && octets[1] == 61 && (224...227).contains(octets[2]) {
            return true
        }
        return false
    }

    static let tokenMonitorSettingsRelPath = "Library/Application Support/Token Monitor/settings.json"

    static func parseTokenMonitorClaudePollingEnabled(from data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return true
        }
        if let limitsEnabled = obj["limitsEnabled"] as? Bool, !limitsEnabled {
            return false
        }
        guard let rawProviders = obj["limitProviders"] as? String else {
            return true
        }
        let providers = Set(
            rawProviders
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let claudeInProviders = providers.contains("claude")
        let cliFallback = (obj["claudeCliFallbackEnabled"] as? Bool) ?? true
        let prepaidBalance = (obj["claudePrepaidBalanceEnabled"] as? Bool) ?? true
        return claudeInProviders || cliFallback || prepaidBalance
    }

    static func readTokenMonitorClaudePollingEnabled() -> Bool {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(tokenMonitorSettingsRelPath)
        guard let data = try? Data(contentsOf: url) else {
            return true
        }
        return parseTokenMonitorClaudePollingEnabled(from: data)
    }

    static func parseClashVergeRuntime(
        configsData: Data,
        rulesData: Data,
        proxiesData: Data
    ) -> ClashVergeRuntimeStatus {
        guard let configsObj = try? JSONSerialization.jsonObject(with: configsData) as? [String: Any],
              let rulesObj = try? JSONSerialization.jsonObject(with: rulesData) as? [String: Any],
              let proxiesObj = try? JSONSerialization.jsonObject(with: proxiesData) as? [String: Any] else {
            return .empty
        }

        let mode = ((configsObj["mode"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let mixedPort = (configsObj["mixed-port"] as? Int) ?? 7897
        let tunEnabled = ((configsObj["tun"] as? [String: Any])?["enable"] as? Bool) ?? false

        let proxiesMap = (proxiesObj["proxies"] as? [String: Any]) ?? [:]
        var claudeGroupName = ""
        var claudeGroupType = ""
        var claudeGroupMembers: [String] = []
        var claudeGroupCurrent = ""
        for (name, raw) in proxiesMap {
            guard name.contains("Claude"), let info = raw as? [String: Any] else { continue }
            claudeGroupName = name
            claudeGroupType = (info["type"] as? String) ?? ""
            claudeGroupMembers = (info["all"] as? [String]) ?? []
            claudeGroupCurrent = (info["now"] as? String) ?? ""
            break
        }

        let rejectKeywords: Set<String> = [
            "anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com",
            "clau.de", "160.79.104.0/21", "153.61.224.0/22", "2607:6bc0::/48",
            "claude", "Claude",
        ]
        let ipv6RejectTargets: Set<String> = ["2607:6bc0::/48", "2607:6bc0:11::/48"]
        var rejectCount = 0
        var pinnedRuleCount = 0
        var ipv6RejectCount = 0

        if let rules = rulesObj["rules"] as? [[String: Any]] {
            for r in rules {
                let payload = ((r["payload"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let proxy = ((r["proxy"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if proxy == "REJECT" {
                    if rejectKeywords.contains(payload) {
                        rejectCount += 1
                    }
                    if ipv6RejectTargets.contains(payload) {
                        ipv6RejectCount += 1
                    }
                } else if !claudeGroupName.isEmpty && proxy == claudeGroupName {
                    pinnedRuleCount += 1
                }
            }
        }

        return ClashVergeRuntimeStatus(
            isReachable: true,
            mode: mode,
            mixedPort: mixedPort,
            tunEnabled: tunEnabled,
            liveRejectRuleCount: rejectCount,
            liveClaudePinnedRuleCount: pinnedRuleCount,
            claudeIPv6RejectCount: ipv6RejectCount,
            claudeGroupName: claudeGroupName,
            claudeGroupType: claudeGroupType,
            claudeGroupMembers: claudeGroupMembers,
            claudeGroupCurrent: claudeGroupCurrent
        )
    }

    static func readClashVergeRuntimeStatus() -> ClashVergeRuntimeStatus {
        let uid = getuid()
        let candidates = [
            "/var/run/clash-verge-service/users/\(uid)/verge-mihomo.sock",
            "/tmp/verge-mihomo.sock",
        ]
        let fm = FileManager.default
        guard let sockPath = candidates.first(where: { fm.fileExists(atPath: $0) }) else {
            return .empty
        }
        func fetch(_ path: String) -> Data? {
            let text = runCommand("/usr/bin/curl", ["-sS", "--max-time", "1.2", "--unix-socket", sockPath, "http://localhost\(path)"])
            guard !text.isEmpty else { return nil }
            return text.data(using: .utf8)
        }
        guard let cfgData = fetch("/configs"),
              let rulesData = fetch("/rules"),
              let proxiesData = fetch("/proxies") else {
            return .empty
        }
        return parseClashVergeRuntime(configsData: cfgData, rulesData: rulesData, proxiesData: proxiesData)
    }

    static func readProtectionLayerStatus(
        probeShadowrocketContainer: Bool = false,
        clashVergeRuntime: ClashVergeRuntimeStatus = .empty
    ) -> ProtectionLayerStatus {
        let fm = FileManager.default
        let pfPath = "/etc/pf.anchors/com.local.anthropic-killswitch"
        var pfInstalled = false
        if let attrs = try? fm.attributesOfItem(atPath: pfPath),
           let size = attrs[.size] as? NSNumber {
            pfInstalled = size.intValue > 0
        }

        let home = fm.homeDirectoryForCurrentUser.path
        let cvProfilesDir = "\(home)/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/profiles"
        let cvScript = "\(cvProfilesDir)/Script.js"
        var cvCount = 0
        if let txt = try? String(contentsOfFile: cvScript, encoding: .utf8) {
            cvCount = max(cvCount, countRejectRules(in: txt))
        }
        if let entries = try? fm.contentsOfDirectory(atPath: cvProfilesDir) {
            for entry in entries where entry.hasSuffix(".yaml") && !entry.contains(".bak.") {
                let path = "\(cvProfilesDir)/\(entry)"
                if let txt = try? String(contentsOfFile: path, encoding: .utf8) {
                    cvCount = max(cvCount, countRejectRules(in: txt))
                }
            }
        }

        let flDb = "\(home)/Library/Application Support/com.follow.clash/database.sqlite"
        let flCount = queryFlClashRejectCount(dbPath: flDb)
        let srStatus: ShadowrocketStatus
        if probeShadowrocketContainer {
            let liveSr = readShadowrocketStatus()
            ShadowrocketStatus.saveCached(liveSr)
            srStatus = liveSr
        } else {
            srStatus = ShadowrocketStatus.loadCached() ?? .deferred
        }

        return ProtectionLayerStatus(
            pfAnchorInstalled: pfInstalled,
            clashVergeRejectCount: cvCount,
            flClashRejectCount: flCount,
            shadowrocket: srStatus,
            clashVergeRuntime: clashVergeRuntime
        )
    }

    static func readShadowrocketStatus() -> ShadowrocketStatus {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let groupPlist = "\(home)/Library/Group Containers/group.com.liguangming.Shadowrocket/Library/Preferences/group.com.liguangming.Shadowrocket.plist"
        var routing = "Unknown"
        var ruleFile = ""
        if let data = fm.contents(atPath: groupPlist),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if let r = plist["group.com.liguangming.GlobalRoutingMethod"] as? String {
                routing = r
            }
            if let raw = plist["group.com.liguangming.CurrentRuleFileName"] as? String {
                ruleFile = raw.replacingOccurrences(of: #"--?\d+\.db$"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"\.db$"#, with: "", options: .regularExpression)
            }
        }

        let modulesDir = "\(home)/Library/Containers/com.liguangming.Shadowrocket/Data/Documents/Modules"
        var maxModuleCount = 0
        if let entries = try? fm.contentsOfDirectory(atPath: modulesDir) {
            for entry in entries where entry.hasSuffix(".sgmodule") || entry.hasSuffix(".module") {
                let path = "\(modulesDir)/\(entry)"
                if let txt = try? String(contentsOfFile: path, encoding: .utf8) {
                    maxModuleCount = max(maxModuleCount, countShadowrocketRejectRules(in: txt))
                }
            }
        }

        return ShadowrocketStatus(
            routingMethod: routing,
            currentRuleFile: ruleFile,
            claudeModuleRejectCount: maxModuleCount
        )
    }

    private static func countShadowrocketRejectRules(in text: String) -> Int {
        let keywords = [
            "anthropic.com,REJECT",
            "claude.ai,REJECT",
            "claude.com,REJECT",
            "claudeusercontent.com,REJECT",
            "clau.de,REJECT",
            "160.79.104.0/21,REJECT",
            "153.61.224.0/22,REJECT",
            "2607:6bc0::/48,REJECT",
        ]
        return keywords.filter { text.contains($0) }.count
    }

    private static func countRejectRules(in text: String) -> Int {
        let keywords = [
            "anthropic.com,REJECT",
            "claude.ai,REJECT",
            "claude.com,REJECT",
            "claudeusercontent.com,REJECT",
            "clau.de,REJECT",
            "160.79.104.0/21,REJECT",
            "153.61.224.0/22,REJECT",
            "2607:6bc0::/48,REJECT",
            "PROCESS-NAME,claude,REJECT",
            "PROCESS-NAME,Claude,REJECT",
        ]
        return keywords.filter { text.contains($0) }.count
    }

    private static func queryFlClashRejectCount(dbPath: String) -> Int {
        guard FileManager.default.fileExists(atPath: dbPath) else { return 0 }
        var db: OpaquePointer?
        let uri = "file:\(dbPath)?mode=ro&immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let db = db else {
            if let db = db { sqlite3_close(db) }
            return 0
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT COUNT(*) FROM rules
        WHERE profile_id IS NULL
          AND rule_target = 'REJECT'
          AND (
            content LIKE '%anthropic%'
            OR content LIKE '%claude%'
            OR content LIKE '%clau.de%'
            OR content LIKE '160.79%'
            OR content LIKE '153.61%'
            OR content LIKE '2607:6bc0%'
          );
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return 0
    }
}
