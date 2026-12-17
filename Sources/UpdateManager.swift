import AppKit
import CryptoKit
import Foundation

struct RemoteReleaseInfo: Codable, Equatable, Sendable, Identifiable {
    let version: String
    let buildCommit: String
    let buildTime: String
    let dmgUrl: String
    let dmgSha256: String
    let releaseUrl: String?
    let notes: String?

    var id: String {
        "\(version)-\(buildCommit.lowercased())"
    }
}

struct LocalBuildInfo: Equatable, Sendable {
    let version: String
    let buildCommit: String
    let buildTime: String

    static func current(bundle: Bundle = .main) -> LocalBuildInfo {
        let info = bundle.infoDictionary ?? [:]
        let version = (info["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let commit = (info["ProxySwitchBuildCommit"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let time = (info["ProxySwitchBuildTime"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return LocalBuildInfo(
            version: (version?.isEmpty == false ? version! : "1.0.0"),
            buildCommit: (commit?.isEmpty == false ? commit! : "unknown"),
            buildTime: (time?.isEmpty == false ? time! : "")
        )
    }
}

enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case available(RemoteReleaseInfo)
    case downloading(progress: Double, versionLabel: String)
    case installing(versionLabel: String)
    case error(String)
}

enum UpdateEvaluator {
    static func normalizedCommit(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isUnknownCommit(_ commit: String) -> Bool {
        let normalized = normalizedCommit(commit)
        return normalized.isEmpty || normalized == "unknown" || normalized == "dev"
    }

    static func commitsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalizedCommit(lhs)
        let b = normalizedCommit(rhs)
        if isUnknownCommit(a) || isUnknownCommit(b) {
            return false
        }
        if a == b {
            return true
        }
        if min(a.count, b.count) >= 7 {
            return a.hasPrefix(b) || b.hasPrefix(a)
        }
        return false
    }

    static func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = iso.date(from: trimmed) {
            return parsed
        }
        iso.formatOptions = [.withInternetDateTime]
        if let parsed = iso.date(from: trimmed) {
            return parsed
        }

        for format in ["yyyy-MM-dd HH:mm 'UTC'", "yyyy-MM-dd HH:mm:ss 'UTC'", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let parsed = formatter.date(from: trimmed) {
                return parsed
            }
        }
        return nil
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func numericParts(_ version: String) -> [Int] {
            let cleaned = version
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            return cleaned.split(separator: ".").map { segment in
                let digits = segment.prefix { $0.isNumber }
                return Int(digits) ?? 0
            }
        }

        let left = numericParts(lhs)
        let right = numericParts(rhs)
        let count = max(left.count, right.count)
        for idx in 0..<count {
            let l = idx < left.count ? left[idx] : 0
            let r = idx < right.count ? right[idx] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    static func isUpdateAvailable(local: LocalBuildInfo, remote: RemoteReleaseInfo) -> Bool {
        let versionOrder = compareVersions(remote.version, local.version)
        if versionOrder == .orderedDescending {
            return true
        }
        if versionOrder == .orderedAscending {
            return false
        }

        if commitsMatch(local.buildCommit, remote.buildCommit) {
            return false
        }

        let localDate = parseDate(local.buildTime)
        let remoteDate = parseDate(remote.buildTime)

        if let localDate, let remoteDate {
            return remoteDate > localDate
        }

        if localDate == nil, remoteDate != nil, isUnknownCommit(local.buildCommit), !isUnknownCommit(remote.buildCommit) {
            return true
        }

        return false
    }

    static func sha256Hex(data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func verifySHA256(data: Data, expectedHex: String) -> Bool {
        guard let normalizedExpected = normalizeSHA256Hex(expectedHex) else {
            return false
        }
        return sha256Hex(data: data) == normalizedExpected
    }

    static func verifySHA256(fileURL: URL, expectedHex: String) throws -> Bool {
        guard let normalizedExpected = normalizeSHA256Hex(expectedHex) else {
            return false
        }
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digestHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return digestHex == normalizedExpected
    }

    private static func normalizeSHA256Hex(_ expectedHex: String) -> String? {
        let normalized = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.count == 64,
              normalized.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return nil
        }
        return normalized
    }
}

enum UpdateInstallerError: LocalizedError {
    case invalidManifest(String)
    case sha256Mismatch
    case mountFailed(String)
    case missingAppInDmg
    case codeSignatureInvalid(String)
    case installDestinationUnavailable(String)
    case relaunchSetupFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidManifest(let detail):
            return "更新清单无效：\(detail)"
        case .sha256Mismatch:
            return "安装包 SHA-256 校验失败，已自动丢弃"
        case .mountFailed(let detail):
            return "挂载 DMG 失败：\(detail)"
        case .missingAppInDmg:
            return "DMG 镜像中未找到 ProxySwitch.app"
        case .codeSignatureInvalid(let detail):
            return "新版本签名完整性校验失败：\(detail)"
        case .installDestinationUnavailable(let detail):
            return "无法写入当前应用位置：\(detail)"
        case .relaunchSetupFailed(let detail):
            return "启动热替换脚本失败：\(detail)"
        }
    }
}

@MainActor
final class UpdateManager: ObservableObject {
    nonisolated static let manifestURL = URL(string: "https://github.com/FIONN191/proxy-switch/releases/latest/download/version.json")!
    nonisolated static let defaultReleasePageURL = URL(string: "https://github.com/FIONN191/proxy-switch/releases/latest")!
    nonisolated static let autoCheckKey = "ProxySwitchAutoCheckUpdates"
    nonisolated static let checkInterval: TimeInterval = 15 * 60
    nonisolated static let foregroundCheckCooldown: TimeInterval = 60

    @Published var autoCheckEnabled: Bool {
        didSet {
            userDefaults.set(autoCheckEnabled, forKey: Self.autoCheckKey)
            reconfigureSchedule()
        }
    }
    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var lastCheckedAt: Date?
    @Published var bannerDismissed: Bool = false
    @Published var presentedUpdateSheet: RemoteReleaseInfo?

    let localBuild: LocalBuildInfo
    var onLog: ((SwitchLogEntry.Level, String) -> Void)?
    var onUpdateAvailable: ((RemoteReleaseInfo) -> Void)?

    private let allowsAutoCheckScheduling: Bool
    private let userDefaults: UserDefaults
    private let manifestURL: URL
    private let bundleURL: URL
    private var timer: Timer?
    private var startupTask: Task<Void, Never>?
    private var lastAutoPromptedReleaseId: String?

    init(
        startAutoCheck: Bool = true,
        localBuild: LocalBuildInfo = .current(),
        userDefaults: UserDefaults = .standard,
        manifestURL: URL = UpdateManager.manifestURL,
        bundleURL: URL = Bundle.main.bundleURL
    ) {
        self.allowsAutoCheckScheduling = startAutoCheck
        self.localBuild = localBuild
        self.userDefaults = userDefaults
        self.manifestURL = manifestURL
        self.bundleURL = bundleURL

        if let stored = userDefaults.object(forKey: Self.autoCheckKey) as? Bool {
            self.autoCheckEnabled = stored
        } else {
            self.autoCheckEnabled = true
        }

        reconfigureSchedule()
    }

    deinit {
        timer?.invalidate()
        startupTask?.cancel()
    }

    var availableRelease: RemoteReleaseInfo? {
        if case .available(let release) = state {
            return release
        }
        return nil
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing:
            return true
        case .idle, .upToDate, .available, .error:
            return false
        }
    }

    var hasMenuBarIndicator: Bool {
        availableRelease != nil
    }

    var localVersionLabel: String {
        if UpdateEvaluator.isUnknownCommit(localBuild.buildCommit) {
            return "v\(localBuild.version) (本地构建)"
        }
        return "v\(localBuild.version) (\(localBuild.buildCommit))"
    }

    var statusSummaryText: String {
        switch state {
        case .idle:
            return "当前版本 \(localVersionLabel) · \(autoCheckEnabled ? "激活窗口及每 15 分钟自动检查" : "自动检查已关闭")"
        case .checking:
            return "正在连接 GitHub Releases 检查更新…"
        case .upToDate(let date):
            return "已是最新版 \(localVersionLabel) · 上次检查 \(Self.shortTimeString(date))"
        case .available(let release):
            return "发现新版本 v\(release.version) (\(release.buildCommit))，可一键校验并更新"
        case .downloading(let progress, let label):
            let pct = Int((min(max(progress, 0), 1) * 100).rounded())
            return "正在下载 \(label)… \(pct)%"
        case .installing(let label):
            return "正在校验 SHA-256 与签名并替换 \(label)…"
        case .error(let msg):
            return msg
        }
    }

    func dismissAvailableBanner() {
        bannerDismissed = true
    }

    func dismissUpdateSheet() {
        presentedUpdateSheet = nil
    }

    func presentUpdateSheetIfAvailable() {
        if let release = availableRelease {
            presentedUpdateSheet = release
        }
    }

    func shouldCheckOnActivate(now: Date = Date()) -> Bool {
        guard allowsAutoCheckScheduling, autoCheckEnabled, !isBusy else { return false }
        guard let last = lastCheckedAt else { return true }
        return now.timeIntervalSince(last) >= Self.foregroundCheckCooldown
    }

    func checkIfStaleOnActivate(now: Date = Date()) {
        guard shouldCheckOnActivate(now: now) else { return }
        checkForUpdates(manual: false)
    }

    func handleFetchedRelease(_ release: RemoteReleaseInfo, manual: Bool, now: Date = Date()) {
        lastCheckedAt = now
        if UpdateEvaluator.isUpdateAvailable(local: localBuild, remote: release) {
            bannerDismissed = false
            state = .available(release)
            onLog?(.info, "发现新版本 v\(release.version) (\(release.buildCommit))，来自 GitHub Releases")
            if manual || lastAutoPromptedReleaseId != release.id {
                lastAutoPromptedReleaseId = release.id
                presentedUpdateSheet = release
                onUpdateAvailable?(release)
            }
        } else {
            state = .upToDate(checkedAt: now)
            if manual {
                onLog?(.info, "检查完成：当前已是最新版 \(localVersionLabel)")
            }
        }
    }

    func openReleasePage() {
        let targetURL: URL
        if let raw = availableRelease?.releaseUrl, let parsed = URL(string: raw), parsed.scheme == "https" {
            targetURL = parsed
        } else {
            targetURL = Self.defaultReleasePageURL
        }
        NSWorkspace.shared.open(targetURL)
    }

    func checkForUpdates(manual: Bool = true) {
        guard !isBusy else { return }
        if manual {
            bannerDismissed = false
        }
        let previousState = state
        state = .checking

        Task { [weak self] in
            guard let self else { return }
            do {
                let release = try await fetchRemoteManifest()
                handleFetchedRelease(release, manual: manual)
            } catch {
                let msg = "检查更新失败：\(error.localizedDescription)"
                if manual {
                    state = .error(msg)
                    onLog?(.warn, msg)
                } else {
                    if case .checking = state {
                        state = previousState
                    }
                    onLog?(.warn, "自动\(msg)")
                }
            }
        }
    }

    func downloadAndInstall(dryRun: Bool) {
        guard case .available(let release) = state else { return }

        if dryRun {
            let shortHash = String(release.dmgSha256.prefix(12))
            onLog?(.info, "[演练模式 1/3] 将下载 GitHub Release 镜像：\(release.dmgUrl)")
            onLog?(.info, "[演练模式 2/3] 将校验 SHA-256 (\(shortHash)…) 与 codesign 完整性")
            onLog?(.info, "[演练模式 3/3] 将卸载隔离属性并原子替换 \(bundleURL.path) 后重启（演练已跳过写入）")
            return
        }

        let versionLabel = "v\(release.version) (\(release.buildCommit))"
        guard let downloadURL = URL(string: release.dmgUrl),
              downloadURL.scheme == "https",
              downloadURL.host == "github.com",
              downloadURL.path.hasPrefix("/FIONN191/proxy-switch/releases/") else {
            let msg = UpdateInstallerError.invalidManifest("下载地址不受信任").localizedDescription
            state = .error(msg)
            onLog?(.error, msg)
            return
        }

        guard !release.dmgSha256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let msg = UpdateInstallerError.invalidManifest("缺少 SHA-256 摘要").localizedDescription
            state = .error(msg)
            onLog?(.error, msg)
            return
        }

        state = .downloading(progress: 0, versionLabel: versionLabel)
        onLog?(.info, "开始下载更新包 \(versionLabel)…")

        Task { [weak self] in
            guard let self else { return }
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("ProxySwitch-update-\(UUID().uuidString)", isDirectory: true)

            do {
                try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
                let dmgURL = tempRoot.appendingPathComponent("ProxySwitch-arm64.dmg")

                try await downloadDMG(from: downloadURL, to: dmgURL) { [weak self] fraction in
                    guard let self else { return }
                    if case .downloading = self.state {
                        self.state = .downloading(progress: fraction, versionLabel: versionLabel)
                    }
                }

                state = .installing(versionLabel: versionLabel)
                onLog?(.info, "下载完成，正在校验 SHA-256 与代码签名…")

                let currentBundleURL = self.bundleURL
                let currentPID = ProcessInfo.processInfo.processIdentifier
                let expectedSHA = release.dmgSha256

                try await Task.detached(priority: .userInitiated) {
                    try Self.stageAndLaunchSwap(
                        dmgURL: dmgURL,
                        expectedSHA256: expectedSHA,
                        tempRoot: tempRoot,
                        runningBundleURL: currentBundleURL,
                        currentPID: currentPID
                    )
                }.value

                onLog?(.info, "新版本校验通过，正在重启并完成替换…")
                NSApp.terminate(nil)
            } catch {
                try? FileManager.default.removeItem(at: tempRoot)
                let msg = error.localizedDescription
                state = .error(msg)
                onLog?(.error, "更新失败：\(msg)")
            }
        }
    }

    private func reconfigureSchedule() {
        timer?.invalidate()
        timer = nil
        startupTask?.cancel()
        startupTask = nil

        guard allowsAutoCheckScheduling, autoCheckEnabled else { return }

        startupTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self, self.autoCheckEnabled else { return }
            self.checkForUpdates(manual: false)
        }

        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.autoCheckEnabled else { return }
                self.checkForUpdates(manual: false)
            }
        }
    }

    private func fetchRemoteManifest() async throws -> RemoteReleaseInfo {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: manifestURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateInstallerError.invalidManifest("无 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateInstallerError.invalidManifest("HTTP \(http.statusCode)")
        }
        let decoder = JSONDecoder()
        return try decoder.decode(RemoteReleaseInfo.self, from: data)
    }

    private func downloadDMG(
        from remoteURL: URL,
        to destinationURL: URL,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let delegate = DMGDownloadDelegate(destinationURL: destinationURL, onProgress: onProgress)
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: remoteURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData

        try await delegate.start(with: session, request: request)
    }

    nonisolated private static func stageAndLaunchSwap(
        dmgURL: URL,
        expectedSHA256: String,
        tempRoot: URL,
        runningBundleURL: URL,
        currentPID: Int32
    ) throws {
        guard try UpdateEvaluator.verifySHA256(fileURL: dmgURL, expectedHex: expectedSHA256) else {
            throw UpdateInstallerError.sha256Mismatch
        }

        let mountPoint = tempRoot.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let attach = runHelperProcess(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountPoint.path]
        )
        guard attach.exitCode == 0 else {
            throw UpdateInstallerError.mountFailed(attach.stderr.isEmpty ? attach.stdout : attach.stderr)
        }
        defer {
            _ = runHelperProcess(executable: "/usr/bin/hdiutil", arguments: ["detach", mountPoint.path, "-force"])
        }

        let mountedApp = mountPoint.appendingPathComponent("ProxySwitch.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: mountedApp.path) else {
            throw UpdateInstallerError.missingAppInDmg
        }

        let stagedDir = tempRoot.appendingPathComponent("staged", isDirectory: true)
        let stagedApp = stagedDir.appendingPathComponent("ProxySwitch.app", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedDir, withIntermediateDirectories: true)

        let copyRes = runHelperProcess(executable: "/usr/bin/ditto", arguments: [mountedApp.path, stagedApp.path])
        guard copyRes.exitCode == 0 else {
            throw UpdateInstallerError.mountFailed(copyRes.stderr)
        }

        _ = runHelperProcess(executable: "/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedApp.path])

        let signRes = runHelperProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", stagedApp.path]
        )
        guard signRes.exitCode == 0 else {
            throw UpdateInstallerError.codeSignatureInvalid(signRes.stderr.isEmpty ? signRes.stdout : signRes.stderr)
        }

        let targetApp = resolveInstallTarget(runningBundleURL: runningBundleURL)
        let parentDir = targetApp.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw UpdateInstallerError.installDestinationUnavailable(parentDir.path)
        }

        let scriptURL = tempRoot.appendingPathComponent("apply-update.sh")
        let scriptBody = """
        #!/bin/sh
        trap '' HUP
        TARGET_PID="$1"
        STAGED_APP="$2"
        TARGET_APP="$3"
        TMP_ROOT="$4"
        i=0
        while kill -0 "$TARGET_PID" 2>/dev/null && [ "$i" -lt 100 ]; do
          sleep 0.1
          i=$((i + 1))
        done
        BACKUP_APP="${TARGET_APP}.old.$$"
        rm -rf "$BACKUP_APP"
        if [ -e "$TARGET_APP" ]; then
          mv "$TARGET_APP" "$BACKUP_APP" || exit 1
        fi
        if /usr/bin/ditto "$STAGED_APP" "$TARGET_APP"; then
          /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" >/dev/null 2>&1 || true
          rm -rf "$BACKUP_APP" "$TMP_ROOT"
          sleep 0.3
          /usr/bin/open "$TARGET_APP"
        else
          if [ -e "$BACKUP_APP" ]; then
            mv "$BACKUP_APP" "$TARGET_APP" || true
          fi
          exit 1
        fi
        """
        try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [scriptURL.path, "\(currentPID)", stagedApp.path, targetApp.path, tempRoot.path]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        do {
            try launcher.run()
        } catch {
            throw UpdateInstallerError.relaunchSetupFailed(error.localizedDescription)
        }
    }

    nonisolated private static func resolveInstallTarget(runningBundleURL: URL) -> URL {
        if runningBundleURL.pathExtension == "app", !runningBundleURL.path.hasPrefix("/Volumes/") {
            return runningBundleURL
        }
        return URL(fileURLWithPath: "/Applications/ProxySwitch.app", isDirectory: true)
    }

    nonisolated private static func runHelperProcess(executable: String, arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (
                process.terminationStatus,
                String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            )
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }

    private static func shortTimeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

private final class DMGDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @MainActor (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false

    init(destinationURL: URL, onProgress: @escaping @MainActor (Double) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func start(with session: URLSession, request: URLRequest) async throws {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            self.continuation = cont
            lock.unlock()
            let task = session.downloadTask(with: request)
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        let callback = onProgress
        Task { @MainActor in
            callback(fraction)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            complete(with: .failure(UpdateInstallerError.invalidManifest("DMG 下载 HTTP \(http.statusCode)")))
            return
        }
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: location, to: destinationURL)
            complete(with: .success(()))
        } catch {
            complete(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            complete(with: .failure(error))
        }
    }

    private func complete(with result: Result<Void, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }
}
