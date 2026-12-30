import Foundation
import CryptoKit

/// A published iPadn release on GitHub.
struct AppRelease: Codable, Equatable {
    enum Variant: String, CaseIterable, Codable, Identifiable {
        case standard
        case lite
        var id: String { rawValue }
    }

    var version: String
    var notes: String
    var page: URL
    /// Standard unsigned IPA (includes Live Activity / widget extension).
    var package: URL?
    var packageSize: Int64
    var packageSHA256: String?
    /// Lite unsigned IPA (extension stripped, needs only 1 App ID).
    var litePackage: URL?
    var litePackageSize: Int64
    var litePackageSHA256: String?
    /// Optional manually configured mirror maintained in 訫云软件源.
    var backupPackage: URL?
    var backupLitePackage: URL?
    var published: Date?

    init(
        version: String,
        notes: String,
        page: URL,
        package: URL?,
        packageSize: Int64,
        litePackage: URL? = nil,
        litePackageSize: Int64 = 0,
        packageSHA256: String? = nil,
        litePackageSHA256: String? = nil,
        published: Date?,
        backupPackage: URL? = nil,
        backupLitePackage: URL? = nil
    ) {
        self.version = version
        self.notes = notes
        self.page = page
        self.package = package
        self.packageSize = packageSize
        self.packageSHA256 = packageSHA256
        self.litePackage = litePackage
        self.litePackageSize = litePackageSize
        self.litePackageSHA256 = litePackageSHA256
        self.backupPackage = backupPackage
        self.backupLitePackage = backupLitePackage
        self.published = published
    }

    private enum CodingKeys: String, CodingKey {
        case version, notes, page, package, packageSize, packageSHA256, litePackage, litePackageSize, litePackageSHA256, backupPackage, backupLitePackage, published
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        notes = try c.decode(String.self, forKey: .notes)
        page = try c.decode(URL.self, forKey: .page)
        package = try c.decodeIfPresent(URL.self, forKey: .package)
        packageSize = try c.decodeIfPresent(Int64.self, forKey: .packageSize) ?? 0
        packageSHA256 = try c.decodeIfPresent(String.self, forKey: .packageSHA256)
        litePackage = try c.decodeIfPresent(URL.self, forKey: .litePackage)
        litePackageSize = try c.decodeIfPresent(Int64.self, forKey: .litePackageSize) ?? 0
        litePackageSHA256 = try c.decodeIfPresent(String.self, forKey: .litePackageSHA256)
        backupPackage = try c.decodeIfPresent(URL.self, forKey: .backupPackage)
        backupLitePackage = try c.decodeIfPresent(URL.self, forKey: .backupLitePackage)
        published = try c.decodeIfPresent(Date.self, forKey: .published)
    }

    var hasBothVariants: Bool { package != nil && litePackage != nil }
    var hasAnyPackage: Bool { package != nil || litePackage != nil }

    func url(for variant: Variant) -> URL? {
        switch variant {
        case .standard: return package ?? litePackage
        case .lite: return litePackage ?? package
        }
    }

    func backupURL(for variant: Variant) -> URL? {
        switch variant {
        case .standard: return backupPackage
        case .lite: return backupLitePackage
        }
    }

    func sha256(for variant: Variant) -> String? {
        switch variant {
        case .standard: return package != nil ? packageSHA256 : litePackageSHA256
        case .lite: return litePackage != nil ? litePackageSHA256 : packageSHA256
        }
    }

    func size(for variant: Variant) -> Int64 {
        switch variant {
        case .standard: return package != nil ? packageSize : litePackageSize
        case .lite: return litePackage != nil ? litePackageSize : packageSize
        }
    }
}

enum AppUpdateService {
    static let repository = "xiaoyun1995314/ipazs"
    static var currentVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        _ = cleanupPendingInstallIfInstalled(installedVersion: version)
        return version
    }

    /// Detects whether the currently running iPadn bundle embeds the Live Activity extension.
    static var installedVariant: AppRelease.Variant {
        if let plugIns = Bundle.main.builtInPlugInsURL,
           FileManager.default.fileExists(atPath: plugIns.appendingPathComponent("iPadnLiveActivity.appex").path) {
            return .standard
        }
        return .lite
    }

    /// Preferred default variant for `release` based on the running installation.
    static func defaultVariant(for release: AppRelease, preferred: AppRelease.Variant = installedVariant) -> AppRelease.Variant {
        switch preferred {
        case .standard:
            return release.package != nil ? .standard : .lite
        case .lite:
            return release.litePackage != nil ? .lite : .standard
        }
    }

    /// API first, then the public release feed. Diagnostics contain metadata only.
    @MainActor
    static func latest(session: URLSession = .shared, report: (String) -> Void = { _ in }) async -> AppRelease? {
        let sources = [
            ("api", "https://api.github.com/repos/\(repository)/releases/latest", "application/vnd.github+json"),
            ("feed", "https://github.com/\(repository)/releases.atom", "application/atom+xml")
        ]
        var diagnostics: [String] = []
        for (source, address, accept) in sources {
            guard let url = URL(string: address) else { continue }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue(accept, forHTTPHeaderField: "Accept")
            request.setValue("ipazs/" + currentVersion, forHTTPHeaderField: "User-Agent")
            do {
                let (data, rawResponse) = try await session.data(for: request)
                guard let response = rawResponse as? HTTPURLResponse else {
                    diagnostics.append("source=\(source); error=non-http"); report(diagnostics.joined(separator: "\n")); continue
                }
                var metadata = "source=\(source); http=\(response.statusCode); format=\(ApplePropertyList.format(data)); bytes=\(data.count)"
                if response.statusCode == 429 || response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
                    metadata += "; rate-limited=true"
                }
                if response.statusCode == 200, var release = source == "api" ? parse(data) : AppReleaseFeed.parse(data) {
                    let backups = await configuredBackupLinks(for: release.version, session: session)
                    release.backupPackage = backups.standard
                    release.backupLitePackage = backups.lite
                    diagnostics.append(metadata + "; result=valid")
                    report(diagnostics.joined(separator: "\n"))
                    return release
                }
                diagnostics.append(metadata + "; result=unusable")
            } catch is CancellationError {
                diagnostics.append("source=\(source); cancelled"); report(diagnostics.joined(separator: "\n")); return nil
            } catch {
                diagnostics.append("source=\(source); " + AppleAuthentication.errorCode(error))
                if (error as? URLError)?.code == .cancelled { report(diagnostics.joined(separator: "\n")); return nil }
            }
            report(diagnostics.joined(separator: "\n"))
        }
        return nil
    }

    /// Reads optional per-version backup IPA links from the software-source admin data.
    /// If the source is unavailable or the version does not match, the normal GitHub update remains usable.
    private static func configuredBackupLinks(for version: String, session: URLSession) async -> (standard: URL?, lite: URL?) {
        guard let url = URL(string: "https://raw.githubusercontent.com/xiaoyun1995314/my-source/main/ipazs-update.json") else { return (nil, nil) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (config["version"] as? String) == version else { return (nil, nil) }
            func safeHTTPSURL(_ key: String) -> URL? {
                guard let raw = config[key] as? String,
                      let candidate = URL(string: raw),
                      candidate.scheme?.lowercased() == "https",
                      candidate.host != nil, candidate.user == nil, candidate.password == nil else { return nil }
                return candidate
            }
            return (safeHTTPSURL("backupDownloadURL"), safeHTTPSURL("backupLiteDownloadURL"))
        } catch {
            return (nil, nil)
        }
    }

    private static func isLiteAssetName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("-lite.") || lower.contains("-lite-")
    }

    static func parse(_ data: Data) -> AppRelease? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard version.first?.isNumber == true else { return nil }
        let assets = json["assets"] as? [[String: Any]] ?? []
        let ipas = assets.filter { ($0["name"] as? String)?.lowercased().hasSuffix(".ipa") == true }
        let standard = ipas.first { !isLiteAssetName($0["name"] as? String ?? "") }
        let lite = ipas.first { isLiteAssetName($0["name"] as? String ?? "") }
        let standardDigest = (standard?["digest"] as? String).flatMap { $0.lowercased().hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        let liteDigest = (lite?["digest"] as? String).flatMap { $0.lowercased().hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        let published = (json["published_at"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
        return AppRelease(
            version: version,
            notes: notes(json["body"] as? String ?? ""),
            page: page,
            package: (standard?["browser_download_url"] as? String).flatMap(URL.init(string:)),
            packageSize: (standard?["size"] as? NSNumber)?.int64Value ?? 0,
            litePackage: (lite?["browser_download_url"] as? String).flatMap(URL.init(string:)),
            litePackageSize: (lite?["size"] as? NSNumber)?.int64Value ?? 0,
            packageSHA256: standardDigest,
            litePackageSHA256: liteDigest,
            published: published
        )
    }

    /// The release notes for people: without the build's verification line.
    static func notes(_ body: String) -> String {
        body.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("验证：") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A release newer than the running app, if `release` is one.
    static func newer(_ release: AppRelease?, than current: String = currentVersion) -> AppRelease? {
        guard let release, VersionOrder.isNewer(release.version, than: current) else { return nil }
        return release
    }

    /// Where a downloaded package is kept until the update is installed: not
    /// Caches, which iOS may empty when storage runs low.
    static var packageFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AppUpdate", isDirectory: true)
    }
    /// Signed update IPAs stay outside SigningStore.signedOutputDirectory, so they
    /// never appear in the user's Signed list. The folder is removed with packageFolder
    /// after a later launch confirms that the requested update version is installed.
    static var signedInstallDirectory: URL {
        packageFolder.appendingPathComponent("InstallSigned", isDirectory: true)
    }
    static func packageFile(for release: AppRelease, variant: AppRelease.Variant = .standard) -> URL {
        let suffix = variant == .lite ? "-lite" : ""
        return packageFolder.appendingPathComponent("ipazs-\(release.version)\(suffix).ipa")
    }
    /// Compare the version embedded in an IPA with the release being displayed.
    private static func isExpectedReleasePackage(_ file: URL, release: AppRelease) -> Bool {
        guard let app = try? PackageService.inspect(file),
              !app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let expected = release.version.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
        let actual = app.version.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
        return !expected.isEmpty && !actual.isEmpty &&
            actual.compare(expected, options: [.numeric, .caseInsensitive]) == .orderedSame
    }

    /// The release's package if it was downloaded completely before. Re-check
    /// its digest (when published) and its embedded app identity/version every time.
    static func downloadedPackage(for release: AppRelease, variant: AppRelease.Variant = .standard) -> URL? {
        let file = packageFile(for: release, variant: variant)
        let expected = release.size(for: variant)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber,
              size.int64Value > 0, expected <= 0 || size.int64Value == expected,
              isExpectedReleasePackage(file, release: release) else { return nil }
        if let digest = release.sha256(for: variant),
           (try? matchesSHA256(file, expected: digest)) != true { return nil }
        return file
    }
    /// Removes kept packages, for example once the update is installed.
    static func removeDownloads() {
        try? FileManager.default.removeItem(at: packageFolder)
    }

    private static let pendingInstallVersionKey = "app_update_pending_install_version"

    /// Records the target version; files are retained until a later launch confirms it is installed.
    static func markPendingInstall(version: String) {
        UserDefaults.standard.set(version, forKey: pendingInstallVersionKey)
    }

    static func clearPendingInstall() {
        UserDefaults.standard.removeObject(forKey: pendingInstallVersionKey)
    }

    /// Called when the update page appears. Opening an OTA/TrollStore URL is not proof
    /// that installation finished, so only remove temporary packages after version changes.
    @discardableResult
    static func cleanupPendingInstallIfInstalled() -> Bool {
        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return cleanupPendingInstallIfInstalled(installedVersion: installed)
    }

    @discardableResult
    private static func cleanupPendingInstallIfInstalled(installedVersion: String) -> Bool {
        guard let target = UserDefaults.standard.string(forKey: pendingInstallVersionKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty else { return false }
        let installed = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTarget = target.hasPrefix("v") || target.hasPrefix("V") ? String(target.dropFirst()) : target
        let normalizedInstalled = installed.hasPrefix("v") || installed.hasPrefix("V") ? String(installed.dropFirst()) : installed
        guard normalizedInstalled.compare(normalizedTarget, options: .numeric) != .orderedAscending else { return false }
        removeDownloads()
        clearPendingInstall()
        return true
    }

    /// The main download always uses the exact GitHub Release URL.
    /// A manually configured backup URL is exposed separately in the update screen.
    static func downloadCandidates(for original: URL, expectedSHA256 _: String? = nil) -> [URL] {
        [original]
    }

    /// Stream the file through CryptoKit so large IPA files are never loaded into memory.
    private static func matchesSHA256(_ file: URL, expected: String) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return actual == expected.lowercased()
    }

    /// Downloads the release's IPA and keeps it in `packageFolder`, pruning older release files.
    static func download(
        _ release: AppRelease,
        variant: AppRelease.Variant = .standard,
        usingBackup: Bool = false,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let selectedURL = usingBackup ? release.backupURL(for: variant) : release.url(for: variant)
        guard let url = selectedURL else { throw ToolError.message(AppText.text(usingBackup ? "这个版本没有配置备用下载地址" : "这个版本没有可下载的安装包")) }
        try Task.checkCancellation()
        // Its own folder while downloading; moved into place once complete.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var downloaded: URL?
        var lastError: Error = URLError(.badServerResponse)
        var failures: [String] = []
        let expectedDigest = release.sha256(for: variant)
        let candidates = downloadCandidates(for: url, expectedSHA256: expectedDigest)
        // Try each independent route twice. A short pause helps with transient
        // CDN/network resets without making the user restart the download.
        for candidate in candidates {
            for attempt in 1...2 {
                try Task.checkCancellation()
                let downloader = Downloader(target: folder.appendingPathComponent("ipazs.ipa"), progress: progress)
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 30
                configuration.timeoutIntervalForResource = 15 * 60
                configuration.waitsForConnectivity = false
                let session = URLSession(configuration: configuration, delegate: downloader, delegateQueue: nil)
                do {
                    let file = try await withTaskCancellationHandler {
                        try await withCheckedThrowingContinuation { continuation in
                            downloader.start(session: session, url: candidate, continuation: continuation)
                        }
                    } onCancel: {
                        downloader.cancel(session: session)
                    }
                    session.finishTasksAndInvalidate()
                    if let expectedDigest, try !Self.matchesSHA256(file, expected: expectedDigest) {
                        try? FileManager.default.removeItem(at: file)
                        lastError = ToolError.message(AppText.text("安装包完整性校验失败"))
                        failures.append("\(candidate.host ?? "download"): SHA-256 mismatch")
                        continue
                    }
                    guard Self.isExpectedReleasePackage(file, release: release) else {
                        try? FileManager.default.removeItem(at: file)
                        lastError = ToolError.message(AppText.text("下载的 IPA 版本或应用标识与当前发布版本不一致"))
                        failures.append("\(candidate.host ?? "download"): IPA version or bundle ID mismatch")
                        continue
                    }
                    downloaded = file
                    break
                } catch {
                    session.invalidateAndCancel()
                    lastError = error
                    failures.append("\(candidate.host ?? "download") #\(attempt): \(AppleAuthentication.errorCode(error))")
                    if Task.isCancelled { throw CancellationError() }
                    if attempt == 1 { try await Task.sleep(nanoseconds: 700_000_000) }
                }
            }
            if downloaded != nil { break }
            // Keep progress from a failed route from appearing as progress on the next.
            progress(0)
        }
        guard let downloaded else {
            let detail = failures.suffix(6).joined(separator: "；")
            throw ToolError.message(AppText.text("所有下载线路均失败。\(detail.isEmpty ? lastError.localizedDescription : detail)"))
        }
        var kept = packageFolder
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        // Remove stale packages from earlier versions while keeping sibling variant of current release.
        let versionPrefix = "ipazs-\(release.version)"
        if let existing = try? FileManager.default.contentsOfDirectory(at: kept, includingPropertiesForKeys: nil) {
            for item in existing where !item.lastPathComponent.hasPrefix(versionPrefix) {
                try? FileManager.default.removeItem(at: item)
            }
        }
        // A package that can be downloaded again does not belong in device backups.
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? kept.setResourceValues(values)
        let target = packageFile(for: release, variant: variant)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: downloaded, to: target)
        return target
    }

    private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let target: URL
        let progress: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var pending: CheckedContinuation<URL, Error>?
        private var cancelled = false
        private var reported = -1
        func start(session: URLSession, url: URL, continuation: CheckedContinuation<URL, Error>) {
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            pending = continuation
            let task = session.downloadTask(with: url)
            lock.unlock()
            task.resume()
        }
        func cancel(session: URLSession) {
            lock.lock()
            cancelled = true
            let waiting = pending
            pending = nil
            lock.unlock()
            session.invalidateAndCancel()
            waiting?.resume(throwing: CancellationError())
        }
        init(target: URL, progress: @escaping @Sendable (Double) -> Void) { self.target = target; self.progress = progress }
        private func finish(_ result: Result<URL, Error>) {
            let waiting: CheckedContinuation<URL, Error>? = lock.withLock { defer { pending = nil }; return pending }
            waiting?.resume(with: result)
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else {
                // Some GitHub mirrors omit Content-Length. Keep the UI alive with
                // an indeterminate progress state instead of leaving it at 0%.
                let shouldReport = lock.withLock { () -> Bool in
                    guard reported != -2 else { return false }
                    reported = -2
                    return true
                }
                if shouldReport { progress(-1) }
                return
            }
            let fraction = min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            // Whole percents only: the screen doesn't need thousands of updates.
            let percent = Int(fraction * 100)
            guard lock.withLock({ () -> Bool in
                guard percent != reported else { return false }
                reported = percent; return true
            }) else { return }
            progress(fraction)
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard let response = downloadTask.response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                finish(.failure(ToolError.message(AppText.text("下载失败，请稍后重试")))); return
            }
            // The file is gone once this returns: move it now.
            do {
                try FileManager.default.moveItem(at: location, to: target)
                finish(.success(target))
            } catch { finish(.failure(error)) }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { finish(.failure(error)) }
        }
    }

    /// TrollStore installs an IPA from a link through this URL scheme. Without
    /// TrollStore the system Magnifier app answers it, so offer it only when
    /// TrollStore installed iPadn.
    /// Installs the exact IPA already downloaded into this app's update folder.
    /// A file URL avoids TrollStore silently fetching the primary release URL when
    /// the user actually downloaded the backup package.
    static func trollStoreURL(for package: URL) -> URL? {
        guard package.isFileURL,
              FileManager.default.fileExists(atPath: package.path),
              let encoded = package.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "apple-magnifier://install?url=" + encoded)
    }
    /// TrollStore leaves a marker file next to the bundles it installs.
    static var installedByTrollStore: Bool {
        let container = Bundle.main.bundleURL.deletingLastPathComponent()
        return ["_TrollStore", "_TrollStoreLite"].contains {
            FileManager.default.fileExists(atPath: container.appendingPathComponent($0).path)
        }
    }

    /// A piece of the release notes as the update page shows it.
    enum NoteBlock: Equatable {
        case heading(String), bullet(String), paragraph(String)
    }
    /// The Markdown release notes as headings, bullets and paragraphs. The
    /// title naming the version is left out: the page already shows it.
    static func blocks(_ notes: String, version: String) -> [NoteBlock] {
        var blocks: [NoteBlock] = []
        for raw in notes.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") {
                let text = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if text.isEmpty || (blocks.isEmpty && text.hasSuffix(version)) { continue }
                blocks.append(.heading(text))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                blocks.append(.bullet(String(line.dropFirst(2))))
            } else {
                blocks.append(.paragraph(line))
            }
        }
        return blocks
    }
}
