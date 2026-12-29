// 阶段二：精简签名引擎。
// 在 SigningGateway（zsign 通路）与 SigningStore（证书/描述文件库）之上，
// 实现闭环：解包 IPA → 定位 Payload/*.app → 复制并注入 dylib/framework →
// Zsign.sign → 重打包为 signed.ipa。
//
// 当前已接入：主应用及嵌套 App/Extension/Watch App 逐项签名、顺序批量签名、插件注入、
// 描述文件授权预检、签名结果校验与 IPA 重打包。

import Foundation
import ZIPFoundation
import SWCompression
import ImageIO
import CoreGraphics

/// 一条待注入插件：文件 URL + 是否 framework 包 + 是否 weak 链接。
struct SigningInjection: Identifiable, Hashable, Sendable {
    let id = UUID()
    let fileURL: URL
    let isFramework: Bool
    let weak: Bool
    let isResourceBundle: Bool

    /// 单文件 dylib、Framework 或 Deb 解包后的资源 bundle。
    init(fileURL: URL, isFramework: Bool = false, weak: Bool = true, isResourceBundle: Bool = false) {
        self.fileURL = fileURL
        self.isFramework = isFramework
        self.weak = weak
        self.isResourceBundle = isResourceBundle
    }
}

/// 可供当前证书使用的描述文件候选；签名时按每个 Bundle ID 独立匹配。
struct SigningProfileReference: Sendable {
    let bundleIDPattern: String
    let url: URL
}

/// 一次签名任务的输入。
struct SigningRequest: Sendable {
    let ipaURL: URL
    let certificateURL: URL
    let profileURL: URL
    /// 当前证书可用的全部描述文件；主 App 与每个嵌套组件按 Bundle ID 独立匹配。
    var profileURLsByBundleIDPattern: [SigningProfileReference] = []
    /// 主描述文件对应的 Bundle ID 规则；空值表示沿用旧版统一描述文件行为。
    var primaryProfileBundleIDPattern: String = ""
    let password: String
    /// 原始应用名（签名前），用于给输出文件命名；可空。
    var sourceName: String = ""
    /// 自定义主应用 bundleID；空串表示不改。
    var bundleIdentifier: String = ""
    /// 自定义显示名；空串表示不改。
    var displayName: String = ""
    /// 自定义版本号；空串表示不改。
    var version: String = ""
    /// 自定义 App 图标（选中的 PNG）；nil 表示不改图标。
    var appIconURL: URL?
    /// 是否移除描述文件（false = zsign 内嵌描述文件，设备可直接装）。
    var embedProvision: Bool = true
    var injections: [SigningInjection] = []
    /// 用户在本次操作中明确选择移除的原包插件相对路径。
    var embeddedPluginsToRemove: Set<String> = []
    /// 经描述文件授权范围校验后的自定义 Entitlements；nil 使用默认描述文件权限。
    var entitlementsData: Data? = nil
    let outputDirectory: URL
}

enum SigningEngineError: LocalizedError {
    case missingInput(String)
    case noPayload
    case unpackFailed(String)
    case packFailed(String)
    case injectionFailed(String)
    case signFailed(String)
    case outputMissing

    var errorDescription: String? {
        switch self {
        case .missingInput(let name): return "缺少输入文件：\(name)"
        case .noPayload: return "安装包内未找到 Payload/*.app"
        case .unpackFailed(let msg): return "解包失败：\(msg)"
        case .packFailed(let msg): return "打包失败：\(msg)"
        case .injectionFailed(let msg): return "注入失败：\(msg)"
        case .signFailed(let msg): return "签名失败：\(msg)"
        case .outputMissing: return "签名产物缺失"
        }
    }
}

/// 进度回调（任意队列）。phase 为中文阶段名，progress 0~1。
struct SigningProgress: Sendable {
    let phase: String
    let progress: Double
    let detail: String
}

enum SigningEngine {

    /// 同步执行签名（阻塞调用方线程，建议放后台队列）。返回签名后的 IPA URL。
    static func sign(request: SigningRequest,
                     onUpdate: @escaping @Sendable (SigningProgress) -> Void = { _ in }) throws -> URL {
        let fm = FileManager.default

        for url in [request.ipaURL, request.certificateURL, request.profileURL]
        where !fm.fileExists(atPath: url.path) {
            throw SigningEngineError.missingInput(url.lastPathComponent)
        }
        try fm.createDirectory(at: request.outputDirectory, withIntermediateDirectories: true)

        // 已明确识别为 FairPlay 加密时才阻止签名。
        // 检测器无法判断（unknown）不等于 IPA 一定加密，避免误判直接拦截正常 IPA。
        let encryptionCheck = IPAInspector.inspect(url: request.ipaURL)
        switch encryptionCheck.state {
        case .plain, .unknown:
            break
        case .encrypted:
            let encryptedDetails = encryptionCheck.binaries
                .filter { $0.state == .encrypted }
                .prefix(5)
                .map { binary in
                    let ids = binary.cryptids.map(String.init).joined(separator: ",")
                    return "\(binary.path) [cryptid: \(ids)]"
                }
                .joined(separator: "；")
            throw SigningEngineError.signFailed(
                "IPA 仍有 \(encryptionCheck.encryptedCount) 个 Mach-O 文件处于 FairPlay 加密状态，请先完成解密后再签名。\n识别位置：\(encryptedDetails)"
            )
        }

        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("Signing-\(UUID().uuidString)", isDirectory: true)
        let workRoot = tempRoot.appendingPathComponent("work", isDirectory: true)
        let outputTemp = tempRoot.appendingPathComponent("signed.ipa")
        try fm.createDirectory(at: workRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        onUpdate(SigningProgress(phase: "解包", progress: 0.10, detail: request.ipaURL.lastPathComponent))
        do {
            try fm.unzipItem(at: request.ipaURL, to: workRoot)
        } catch {
            throw SigningEngineError.unpackFailed(error.localizedDescription)
        }

        let payload = workRoot.appendingPathComponent("Payload", isDirectory: true)
        let entries = (try? fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)) ?? []
        guard let appURL = entries.first(where: { $0.pathExtension == "app" }) else {
            throw SigningEngineError.noPayload
        }
        onUpdate(SigningProgress(phase: "定位", progress: 0.30, detail: appURL.lastPathComponent))

        let sourceBundleID = try readBundleIdentifier(at: appURL)
        let effectiveBundleID = request.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? sourceBundleID
            : request.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bundleID(effectiveBundleID, matches: request.primaryProfileBundleIDPattern) else {
            throw SigningEngineError.signFailed(
                "所选描述文件不适用于当前 APP。\nAPP Bundle ID：\(effectiveBundleID)\n描述文件授权：\(request.primaryProfileBundleIDPattern.isEmpty ? "未提供授权规则" : request.primaryProfileBundleIDPattern)\n请更换覆盖该 Bundle ID 的描述文件后重新签名。"
            )
        }

        // 两种处理模式统一顺序：先移除用户勾选的原包插件，再准备并注入新插件。
        try removeEmbeddedPlugins(request.embeddedPluginsToRemove, from: appURL)
        let preparedInjections = try prepareInjections(request.injections,
                                                       workRoot: tempRoot,
                                                       appURL: appURL,
                                                       targetBundleID: request.bundleIdentifier)
        if !preparedInjections.isEmpty {
            try applyInjections(preparedInjections, to: appURL, onUpdate: onUpdate)
        }

        // 每个独立 App/Extension（包括 Watch App）都需要自己的 embedded.mobileprovision。
        if request.embedProvision {
            try embedProvisionInNestedTargets(appURL: appURL, request: request,
                                              sourceBundleID: sourceBundleID, effectiveBundleID: effectiveBundleID)
        }

        // 自定义图标：把选中 PNG 缩放覆盖 AppIcon.appiconset 内所有尺寸。
        if let iconURL = request.appIconURL {
            onUpdate(SigningProgress(phase: "替换图标", progress: 0.40, detail: iconURL.lastPathComponent))
            try replaceAppIcon(iconURL, in: appURL)
        }

        onUpdate(SigningProgress(phase: "签名", progress: 0.45, detail: request.certificateURL.lastPathComponent))
        try signAppAndNestedTargets(appURL: appURL, request: request, sourceBundleID: sourceBundleID, effectiveBundleID: effectiveBundleID, onUpdate: onUpdate)
        try verifySignedApp(appURL: appURL, request: request, sourceBundleID: sourceBundleID, effectiveBundleID: effectiveBundleID, requireProvision: request.embedProvision)
        onUpdate(SigningProgress(phase: "签名完成", progress: 0.72, detail: request.bundleIdentifier.isEmpty ? appURL.lastPathComponent : request.bundleIdentifier))

        onUpdate(SigningProgress(phase: "打包", progress: 0.82, detail: "IPA"))
        do {
            try pack(workRoot, to: outputTemp)
        } catch {
            throw SigningEngineError.packFailed(error.localizedDescription)
        }
        guard fm.fileExists(atPath: outputTemp.path) else {
            throw SigningEngineError.outputMissing
        }

        let stem = request.ipaURL.deletingPathExtension().lastPathComponent
        // 输出文件名优先用用户改的显示名，其次原始应用名，最后回退原文件名；
        // 避免下载落盘的 UUID 乱码名直接成为签名包名。
        let preferredName = [request.displayName, request.sourceName]
            .map { PackageService.safeName($0) }
            .first { !$0.isEmpty && $0 != "App" } ?? stem
        var outputURL = request.outputDirectory.appendingPathComponent("\(preferredName)-signed.ipa")
        if fm.fileExists(atPath: outputURL.path) {
            outputURL = request.outputDirectory
                .appendingPathComponent("\(preferredName)-signed-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).ipa")
        }
        try? fm.removeItem(at: outputURL)
        try fm.moveItem(at: outputTemp, to: outputURL)

        onUpdate(SigningProgress(phase: "完成", progress: 1.0, detail: outputURL.lastPathComponent))
        return outputURL
    }

    /// 顺序批量签名。每个 IPA 独立解包、签名、验证和打包；单项失败会记录并继续后续任务。
    static func signBatch(requests: [SigningRequest],
                          onUpdate: @escaping @Sendable (SigningProgress) -> Void = { _ in }) throws -> [URL] {
        guard !requests.isEmpty else {
            throw SigningEngineError.missingInput("批量签名任务")
        }
        var outputs: [URL] = []
        outputs.reserveCapacity(requests.count)
        let total = Double(requests.count)
        for (index, request) in requests.enumerated() {
            let prefix = "批量 \(index + 1)/\(requests.count)"
            onUpdate(SigningProgress(phase: prefix, progress: Double(index) / total,
                                     detail: request.sourceName.isEmpty ? request.ipaURL.lastPathComponent : request.sourceName))
            do {
                let output = try sign(request: request) { update in
                    let overall = (Double(index) + min(max(update.progress, 0), 1)) / total
                    onUpdate(SigningProgress(phase: "\(prefix) · \(update.phase)",
                                             progress: overall,
                                             detail: [request.sourceName, update.detail].filter { !$0.isEmpty }.joined(separator: " · ")))
                }
                outputs.append(output)
            } catch {
                // 单个 IPA 失败不终止整个批次；记录失败项并继续处理后续任务。
                onUpdate(SigningProgress(phase: "\(prefix) · 失败",
                                         progress: Double(index + 1) / total,
                                         detail: "\(request.ipaURL.lastPathComponent)：\(error.localizedDescription)"))
            }
        }
        onUpdate(SigningProgress(phase: "批量签名完成", progress: 1,
                                 detail: "已完成 \(outputs.count) 个 IPA"))
        return outputs
    }

    /// 仅修改 IPA：不读取证书/描述文件、不调用签名器、不执行安装。
    /// 修改 Info.plist 和可选图标后重新打包，原始 IPA 保持不变。
    static func modifyOnly(ipaURL: URL,
                           bundleIdentifier: String,
                           displayName: String,
                           version: String,
                           appIconURL: URL?,
                           injections: [SigningInjection] = [],
                           embeddedPluginsToRemove: Set<String> = [],
                           outputDirectory: URL,
                           onUpdate: @escaping @Sendable (SigningProgress) -> Void = { _ in }) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: ipaURL.path) else { throw SigningEngineError.missingInput(ipaURL.lastPathComponent) }
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("IPAModify-\(UUID().uuidString)", isDirectory: true)
        let workRoot = tempRoot.appendingPathComponent("work", isDirectory: true)
        let outputTemp = tempRoot.appendingPathComponent("modified.ipa")
        try fm.createDirectory(at: workRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }
        onUpdate(SigningProgress(phase: "解包", progress: 0.12, detail: ipaURL.lastPathComponent))
        do { try fm.unzipItem(at: ipaURL, to: workRoot) }
        catch { throw SigningEngineError.unpackFailed(error.localizedDescription) }
        let payload = workRoot.appendingPathComponent("Payload", isDirectory: true)
        let apps = (try? fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)) ?? []
        guard let appURL = apps.first(where: { $0.pathExtension == "app" }) else { throw SigningEngineError.noPayload }
        // 仅修改模式同样应用用户明确选择的原包插件移除，不调用签名器。
        try removeEmbeddedPlugins(embeddedPluginsToRemove, from: appURL)
        // 仅修改模式复用同一套插件准备与注入逻辑，但不会调用签名器。
        let preparedInjections = try prepareInjections(injections,
                                                       workRoot: tempRoot,
                                                       appURL: appURL,
                                                       targetBundleID: bundleIdentifier)
        if !preparedInjections.isEmpty {
            try applyInjections(preparedInjections, to: appURL, onUpdate: onUpdate)
        }
        let infoURL = appURL.appendingPathComponent("Info.plist")
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format),
              var info = plist as? [String: Any] else {
            throw SigningEngineError.unpackFailed("无法读取应用 Info.plist")
        }
        if !bundleIdentifier.isEmpty { info["CFBundleIdentifier"] = bundleIdentifier }
        if !displayName.isEmpty { info["CFBundleDisplayName"] = displayName; info["CFBundleName"] = displayName }
        if !version.isEmpty { info["CFBundleShortVersionString"] = version }
        let updated = try PropertyListSerialization.data(fromPropertyList: info, format: format, options: 0)
        try updated.write(to: infoURL, options: .atomic)
        if let iconURL = appIconURL {
            onUpdate(SigningProgress(phase: "替换图标", progress: 0.48, detail: iconURL.lastPathComponent))
            try replaceAppIcon(iconURL, in: appURL)
        }
        onUpdate(SigningProgress(phase: "重新打包", progress: 0.78, detail: "未签名 IPA"))
        do { try pack(workRoot, to: outputTemp) }
        catch { throw SigningEngineError.packFailed(error.localizedDescription) }
        guard fm.fileExists(atPath: outputTemp.path) else { throw SigningEngineError.outputMissing }
        let stem = PackageService.safeName(displayName.isEmpty ? ipaURL.deletingPathExtension().lastPathComponent : displayName)
        var outputURL = outputDirectory.appendingPathComponent("\(stem)-modified.ipa")
        if fm.fileExists(atPath: outputURL.path) {
            outputURL = outputDirectory.appendingPathComponent("\(stem)-modified-\(Int(Date().timeIntervalSince1970)).ipa")
        }
        try fm.moveItem(at: outputTemp, to: outputURL)
        onUpdate(SigningProgress(phase: "修改完成（未签名）", progress: 1, detail: outputURL.lastPathComponent))
        return outputURL
    }


    // MARK: - IPA 内部文件管理

    struct AppArchiveFile: Identifiable, Hashable, Sendable {
        let relativePath: String
        let byteCount: Int64
        var id: String { relativePath }
        var name: String { URL(fileURLWithPath: relativePath).lastPathComponent }
    }

    /// 仅读取 ZIP 中央目录定位主 App，不解压整个 IPA。
    private static func appArchivePrefix(in archive: ZIPFoundation.Archive) throws -> String {
        for entry in archive {
            let parts = entry.path.split(separator: "/")
            guard parts.count >= 3,
                  parts[0] == "Payload",
                  parts[1].lowercased().hasSuffix(".app") else { continue }
            return "Payload/\(parts[1])/"
        }
        throw SigningEngineError.noPayload
    }

    /// 独立读取主 App 的目录清单。目录只来自 ZIP 目录项或普通文件的父级路径。
    /// 普通文件自身绝不作为目录；遇到同一路径类型冲突或不合法路径时直接报错。
    static func listAppDirectories(in ipaURL: URL) throws -> [String] {
        guard ipaURL.isFileURL, FileManager.default.fileExists(atPath: ipaURL.path),
              let archive = ZIPFoundation.Archive(url: ipaURL, accessMode: .read) else {
            throw SigningEngineError.missingInput(ipaURL.lastPathComponent)
        }
        let prefix = try appArchivePrefix(in: archive)
        var explicitDirectories = Set<String>()
        var filePaths = Set<String>()

        for entry in archive {
            guard entry.path.hasPrefix(prefix) else { continue }
            let rawRelative = String(entry.path.dropFirst(prefix.count))
            let relative: String
            switch entry.type {
            case .directory:
                // ZIP 目录项允许且通常以一个 "/" 结尾，只移除这一个目录标记。
                relative = rawRelative.hasSuffix("/") ? String(rawRelative.dropLast()) : rawRelative
                // 主 .app 根目录本身不作为列表中的子目录显示。
                if relative.isEmpty { continue }
                guard isSafeArchivePath(relative) else {
                    throw SigningEngineError.unpackFailed("IPA 中存在无效目录路径：\(rawRelative)")
                }
                explicitDirectories.insert(relative)
            case .file:
                // 普通文件路径不做首尾斜杠修剪，避免把异常文件路径伪装成目录。
                relative = rawRelative
                guard isSafeArchivePath(relative) else {
                    throw SigningEngineError.unpackFailed("IPA 中存在无效文件路径：\(rawRelative)")
                }
                filePaths.insert(relative)
            default:
                continue
            }
        }

        // 同一路径同时被 ZIP 标记为文件和目录，属于冲突归档，不猜测其类型。
        guard explicitDirectories.isDisjoint(with: filePaths) else {
            throw SigningEngineError.unpackFailed("IPA 目录清单存在文件与目录同名冲突")
        }

        var inferredDirectories = explicitDirectories
        for filePath in filePaths {
            let components = filePath.split(separator: "/").map(String.init)
            if components.count > 1 {
                for depth in 1..<components.count {
                    let parent = components.prefix(depth).joined(separator: "/")
                    // 普通文件不能充当另一个文件的父目录。
                    guard !filePaths.contains(parent) else {
                        throw SigningEngineError.unpackFailed("IPA 路径层级冲突：文件“\(parent)”同时被用作目录")
                    }
                    inferredDirectories.insert(parent)
                }
            }
        }

        return inferredDirectories.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// 从 IPA 主 App 的 Info.plist 读取桌面显示名称，只提取这一个小文件。
    static func appDisplayName(in ipaURL: URL) throws -> String {
        guard ipaURL.isFileURL, FileManager.default.fileExists(atPath: ipaURL.path),
              let archive = ZIPFoundation.Archive(url: ipaURL, accessMode: .read) else {
            throw SigningEngineError.missingInput(ipaURL.lastPathComponent)
        }
        let prefix = try appArchivePrefix(in: archive)
        guard let entry = archive.first(where: { $0.path == prefix + "Info.plist" && $0.type == .file }) else {
            throw SigningEngineError.unpackFailed("无法读取主 App 的 Info.plist")
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("IPAInfo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try archive.extract(entry, to: temp)
        guard let data = try? Data(contentsOf: temp),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            throw SigningEngineError.unpackFailed("无法解析主 App 的 Info.plist")
        }
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = info[key] as? String {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return URL(fileURLWithPath: String(prefix.dropLast())).lastPathComponent
    }

    /// 直接读取 ZIP 中央目录，返回主 .app 内的文件清单；不解压文件内容。
    static func listAppFiles(in ipaURL: URL) throws -> [AppArchiveFile] {
        guard ipaURL.isFileURL, FileManager.default.fileExists(atPath: ipaURL.path),
              let archive = ZIPFoundation.Archive(url: ipaURL, accessMode: .read) else {
            throw SigningEngineError.missingInput(ipaURL.lastPathComponent)
        }
        let prefix = try appArchivePrefix(in: archive)
        var result: [AppArchiveFile] = []
        for entry in archive {
            guard entry.type == .file,
                  entry.path.hasPrefix(prefix) else { continue }
            let relative = String(entry.path.dropFirst(prefix.count))
            guard isSafeArchivePath(relative) else { continue }
            result.append(AppArchiveFile(relativePath: relative, byteCount: Int64(entry.uncompressedSize)))
        }
        guard !result.isEmpty else {
            throw SigningEngineError.unpackFailed("已找到 Payload/主 App，但其中没有可读取的普通文件")
        }
        return result.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    /// 从 ZIP 中只提取用户点击的单个文件；不再完整解压 IPA。
    static func readAppFile(in ipaURL: URL,
                            relativePath: String,
                            maximumByteCount: Int64 = 4 * 1024 * 1024) throws -> Data {
        guard isSafeArchivePath(relativePath) else { throw SigningEngineError.unpackFailed("文件路径无效") }
        guard ipaURL.isFileURL, FileManager.default.fileExists(atPath: ipaURL.path),
              let archive = ZIPFoundation.Archive(url: ipaURL, accessMode: .read) else {
            throw SigningEngineError.missingInput(ipaURL.lastPathComponent)
        }
        let prefix = try appArchivePrefix(in: archive)
        guard let entry = archive.first(where: { $0.path == prefix + relativePath && $0.type == .file }) else {
            throw SigningEngineError.unpackFailed("文件不存在或不是普通文件")
        }
        guard entry.uncompressedSize <= UInt64(max(0, maximumByteCount)) else {
            let limitMB = max(1, maximumByteCount / (1024 * 1024))
            throw SigningEngineError.unpackFailed("文件超过 \(limitMB) MB 读取上限")
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("IPAFileRead-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try archive.extract(entry, to: temp)
        return try Data(contentsOf: temp)
    }

    /// 单文件增删改均在工作副本上完成，重新打包后返回新 IPA；原包不覆盖。
    static func updateAppFile(in ipaURL: URL,
                              relativePath: String,
                              replacementData: Data? = nil,
                              replacementSourceURL: URL? = nil,
                              remove: Bool = false,
                              outputDirectory: URL) throws -> URL {
        guard isSafeArchivePath(relativePath),
              !(replacementData != nil && replacementSourceURL != nil),
              !(remove && (replacementData != nil || replacementSourceURL != nil)) else {
            throw SigningEngineError.unpackFailed("文件修改参数或路径无效")
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("IPAFileEdit-\(UUID().uuidString)", isDirectory: true)
        let outputTemp = root.appendingPathComponent("modified.ipa")
        let work = root.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        do { try fm.unzipItem(at: ipaURL, to: work) }
        catch { throw SigningEngineError.unpackFailed(error.localizedDescription) }
        let app = try mainAppURL(in: work)
        let target = app.appendingPathComponent(relativePath).standardizedFileURL
        let resolvedApp = app.resolvingSymlinksInPath()
        let resolvedTarget = target.resolvingSymlinksInPath()
        guard resolvedTarget.path.hasPrefix(resolvedApp.path + "/") else {
            throw SigningEngineError.unpackFailed("禁止访问 App 目录以外的路径")
        }
        if remove {
            guard fm.fileExists(atPath: target.path) else { throw SigningEngineError.unpackFailed("要删除的文件不存在") }
            try fm.removeItem(at: target)
        } else if let data = replacementData {
            guard data.count <= 32 * 1024 * 1024 else { throw SigningEngineError.unpackFailed("单个导入文件不能超过 32 MB") }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        } else if let source = replacementSourceURL {
            let values = try source.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            guard values.isDirectory != true, (values.fileSize ?? 0) <= 32 * 1024 * 1024 else {
                throw SigningEngineError.unpackFailed("目前只支持添加或替换 32 MB 以内的普通文件")
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: source, to: target)
        } else {
            throw SigningEngineError.unpackFailed("没有提供文件修改内容")
        }
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        do { try pack(work, to: outputTemp) }
        catch { throw SigningEngineError.packFailed(error.localizedDescription) }
        let name = PackageService.safeName(ipaURL.deletingPathExtension().lastPathComponent)
        let output = outputDirectory.appendingPathComponent("\(name)-files-\(UUID().uuidString.prefix(8)).ipa")
        try fm.moveItem(at: outputTemp, to: output)
        return output
    }

    /// 校验 IPA 内部相对路径，拒绝绝对路径、空组件与目录穿越。
    private static func isSafeArchivePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains("\\"),
              !path.unicodeScalars.contains(where: { $0.value == 0 }) else {
            return false
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty && components.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    private static func mainAppURL(in root: URL) throws -> URL {
        let payload = root.appendingPathComponent("Payload", isDirectory: true)
        let apps = (try? FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)) ?? []
        guard let app = apps.first(where: { $0.pathExtension.lowercased() == "app" }) else { throw SigningEngineError.noPayload }
        return app
    }

    // MARK: - IPA 内嵌插件扫描与提取

    /// 只删除本次任务中由用户明确选择、且路径安全的内嵌插件。
    /// 操作对象是临时解包目录，不会修改用户导入的原始 IPA。
    private static func removeEmbeddedPlugins(_ relativePaths: Set<String>, from appURL: URL) throws {
        guard !relativePaths.isEmpty else { return }
        let fm = FileManager.default
        let appRoot = appURL.standardizedFileURL
        let appPrefix = appRoot.path + "/"
        for relativePath in relativePaths.sorted() {
            guard isSafeArchivePath(relativePath) else {
                throw SigningEngineError.injectionFailed("内嵌插件路径无效：\(relativePath)")
            }
            let target = appRoot.appendingPathComponent(relativePath).standardizedFileURL
            guard target.path.hasPrefix(appPrefix) else {
                throw SigningEngineError.injectionFailed("内嵌插件路径超出应用目录")
            }
            let ext = target.pathExtension.lowercased()
            guard ["dylib", "framework", "deb"].contains(ext) else {
                throw SigningEngineError.injectionFailed("不支持移除此类型：\(target.lastPathComponent)")
            }
            var cursor = appRoot
            for component in relativePath.split(separator: "/").map(String.init) {
                cursor.appendPathComponent(component)
                let values = try cursor.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard values.isSymbolicLink != true else {
                    throw SigningEngineError.injectionFailed("拒绝移除包含符号链接的路径：\(relativePath)")
                }
            }
            guard fm.fileExists(atPath: target.path) else { continue }
            try fm.removeItem(at: target)
        }
    }

    /// IPA 内已存在的动态库/Framework。路径相对于 Payload/*.app。
    struct EmbeddedPlugin: Identifiable, Hashable, Sendable {
        let relativePath: String
        let displayName: String
        let kind: String
        var id: String { relativePath }
    }

    /// 扫描 IPA 内可提取插件：Dylib、iOS Mach-O SO、Framework、资源 Bundle 和 Deb。
    /// 普通 Dylib 若没有 tweak 配置或已知插件目录佐证，会标记“待识别”，避免误把 App 自身组件当插件。
    static func inspectEmbeddedPlugins(in ipaURL: URL) throws -> [EmbeddedPlugin] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: ipaURL.path) else {
            throw SigningEngineError.missingInput(ipaURL.lastPathComponent)
        }
        let root = fm.temporaryDirectory.appendingPathComponent("IPAPluginScan-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        do { try fm.unzipItem(at: ipaURL, to: root) }
        catch { throw SigningEngineError.unpackFailed(error.localizedDescription) }

        let app = try mainAppURL(in: root)
        let appPrefix = app.standardizedFileURL.path + "/"
        let appInfo = (try? Data(contentsOf: app.appendingPathComponent("Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let mainExecutable = appInfo?["CFBundleExecutable"] as? String ?? ""
        // 只扫描用户需要的三类：Framework、dylib、Deb。
        // 全 App 递归扫描；进入 Framework 后跳过其内部，避免重复列出框架内容。
        var candidates: [URL] = []
        if let enumerator = fm.enumerator(at: app,
                                          includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                          options: [.skipsHiddenFiles]) {
            for case let item as URL in enumerator {
                let ext = item.pathExtension.lowercased()
                guard ["dylib", "framework", "deb"].contains(ext) else { continue }
                candidates.append(item)
                if ext == "framework" { enumerator.skipDescendants() }
            }
        }

        var found: [EmbeddedPlugin] = []
        var seen = Set<String>()
        for item in candidates {
            let ext = item.pathExtension.lowercased()
            let standardized = item.standardizedFileURL.path
            guard standardized.hasPrefix(appPrefix),
                  let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true else { continue }

            var kind: String
            switch ext {
            case "dylib":
                guard values.isDirectory != true,
                      item.lastPathComponent != mainExecutable,
                      hasMachOMagic(at: item) else { continue }
                let companion = item.deletingPathExtension().appendingPathExtension("plist")
                let config = (try? Data(contentsOf: companion))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                let knownPluginPath = standardized.contains("/Library/MobileSubstrate/DynamicLibraries/")
                    || standardized.contains("/var/jb/Library/MobileSubstrate/DynamicLibraries/")
                let hasPluginFilter = config?["Filter"] != nil || config?["Bundles"] != nil
                    || config?["ExcludedBundles"] != nil
                if ext == "so" {
                    kind = "iOS Mach-O SO"
                } else {
                    kind = (knownPluginPath || hasPluginFilter) ? "Dylib 插件" : "待识别 Dylib"
                }
            case "framework":
                guard values.isDirectory == true else { continue }
                let frameworkInfo = (try? Data(contentsOf: item.appendingPathComponent("Info.plist")))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                let executable = (frameworkInfo?["CFBundleExecutable"] as? String)
                    ?? item.deletingPathExtension().lastPathComponent
                guard !executable.contains("/"), !executable.contains("..") else { continue }
                var binaries = [item.appendingPathComponent(executable)]
                let versions = item.appendingPathComponent("Versions", isDirectory: true)
                if let versionItems = try? fm.contentsOfDirectory(at: versions, includingPropertiesForKeys: [.isDirectoryKey]) {
                    binaries.append(contentsOf: versionItems.map { $0.appendingPathComponent(executable) })
                }
                guard binaries.contains(where: { hasMachOMagic(at: $0) }) else { continue }
                kind = "Framework"
            case "deb":
                guard values.isDirectory != true else { continue }
                // 实际解析白名单目录，确认包内确有可提取插件；不执行 maintainer scripts。
                let targetID = appInfo?["CFBundleIdentifier"] as? String ?? ""
                guard let artifacts = try? extractDebArtifacts(at: item,
                                                                workRoot: root,
                                                                targetBundleID: targetID,
                                                                includeResourceBundles: false),
                      !artifacts.isEmpty else { continue }
                kind = "Deb 插件包（含 \(artifacts.count) 项）"
            default:
                continue
            }

            let relative = String(standardized.dropFirst(appPrefix.count))
            guard isSafeArchivePath(relative), seen.insert(relative).inserted else { continue }
            found.append(EmbeddedPlugin(relativePath: relative,
                                        displayName: item.lastPathComponent,
                                        kind: kind))
        }
        return found.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    /// 提取勾选项。Deb 会安全解包为其中的 dylib / Framework / bundle；原 IPA 不会修改。
    static func extractEmbeddedPlugins(from ipaURL: URL,
                                       relativePaths: Set<String>,
                                       outputDirectory: URL) throws -> [URL] {
        guard !relativePaths.isEmpty else { return [] }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("IPAPluginExtract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        do { try fm.unzipItem(at: ipaURL, to: root) }
        catch { throw SigningEngineError.unpackFailed(error.localizedDescription) }
        let app = try mainAppURL(in: root)
        let appInfo = (try? Data(contentsOf: app.appendingPathComponent("Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let bundleID = appInfo?["CFBundleIdentifier"] as? String ?? ""
        let appRoot = app.standardizedFileURL
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        func uniqueDestination(_ name: String, isDirectory: Bool) -> URL {
            var target = outputDirectory.appendingPathComponent(name, isDirectory: isDirectory)
            if fm.fileExists(atPath: target.path) {
                let source = URL(fileURLWithPath: name)
                let ext = source.pathExtension
                let stem = source.deletingPathExtension().lastPathComponent
                let suffix = UUID().uuidString.prefix(6)
                target = outputDirectory.appendingPathComponent(ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)",
                                                                 isDirectory: isDirectory)
            }
            return target
        }

        var outputs: [URL] = []
        for relative in relativePaths.sorted() {
            guard isSafeArchivePath(relative) else {
                throw SigningEngineError.injectionFailed("插件路径无效：\(relative)")
            }
            let source = app.appendingPathComponent(relative).standardizedFileURL
            guard source.path.hasPrefix(appRoot.path + "/"),
                  source.resolvingSymlinksInPath().path.hasPrefix(app.resolvingSymlinksInPath().path + "/"),
                  fm.fileExists(atPath: source.path) else {
                throw SigningEngineError.injectionFailed("IPA 中找不到插件：\(relative)")
            }
            let ext = source.pathExtension.lowercased()
            guard ["framework", "dylib", "deb"].contains(ext) else {
                throw SigningEngineError.injectionFailed("插件提取仅支持 Framework、dylib 和 Deb：\(source.lastPathComponent)")
            }
            if ext == "deb" {
                let artifacts = try extractDebArtifacts(at: source,
                                                        workRoot: root,
                                                        targetBundleID: bundleID,
                                                        includeResourceBundles: false)
                for artifact in artifacts {
                    let destination = uniqueDestination(artifact.fileURL.lastPathComponent,
                                                        isDirectory: artifact.isFramework)
                    try fm.copyItem(at: artifact.fileURL, to: destination)
                    outputs.append(destination)
                }
                continue
            }

            let isDirectory = ext == "framework"
            if ext == "dylib" {
                guard !isDirectory, hasMachOMagic(at: source) else {
                    throw SigningEngineError.injectionFailed("不是有效的 iOS Mach-O 动态库：\(source.lastPathComponent)")
                }
            } else if ext == "framework" {
                guard isDirectory else { throw SigningEngineError.injectionFailed("Framework 目录无效：\(source.lastPathComponent)") }
                let info = (try? Data(contentsOf: source.appendingPathComponent("Info.plist")))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                let executable = (info?["CFBundleExecutable"] as? String) ?? source.deletingPathExtension().lastPathComponent
                guard !executable.contains("/"), !executable.contains(".."),
                      hasMachOMagic(at: source.appendingPathComponent(executable)) else {
                    throw SigningEngineError.injectionFailed("Framework 主程序不是有效的 iOS Mach-O：\(source.lastPathComponent)")
                }
            }
            let destination = uniqueDestination(source.lastPathComponent, isDirectory: isDirectory)
            try fm.copyItem(at: source, to: destination)
            outputs.append(destination)
        }
        // 一个 APP 一次提取统一生成一个 ZIP；ZIP 内每个插件保留独立文件/目录结构。
        guard !outputs.isEmpty else { return [] }
        let appName = PackageService.safeName(app.deletingPathExtension().lastPathComponent)
        let zipURL = outputDirectory.deletingLastPathComponent()
            .appendingPathComponent("\(appName)-plugins.zip")
        try pack(outputDirectory, to: zipURL)
        return [zipURL]
    }

    /// 扫描独立 DEB 文件，返回其中可提取的 dylib / Framework 清单。
    /// 复用签名注入使用的同一解析器，且不执行 DEB 安装脚本。
    static func inspectDebPlugins(at debURL: URL) throws -> [EmbeddedPlugin] {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DEBPluginScan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let artifacts = try extractDebArtifacts(at: debURL,
                                                workRoot: root,
                                                targetBundleID: "",
                                                includeResourceBundles: false,
                                                filterForTargetBundleID: false)
        return artifacts.map { artifact in
            let name = artifact.fileURL.lastPathComponent
            return EmbeddedPlugin(relativePath: name,
                                  displayName: name,
                                  kind: artifact.isFramework ? "Framework" : "Dylib 插件")
        }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// 提取独立 DEB 中用户勾选的动态库，并统一打包为一个 ZIP。
    static func extractDebPlugins(from debURL: URL,
                                  relativePaths: Set<String>,
                                  outputDirectory: URL) throws -> [URL] {
        guard !relativePaths.isEmpty else { return [] }
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("DEBPluginExtract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let artifacts = try extractDebArtifacts(at: debURL,
                                                workRoot: root,
                                                targetBundleID: "",
                                                includeResourceBundles: false,
                                                filterForTargetBundleID: false)
        let selected = artifacts.filter { relativePaths.contains($0.fileURL.lastPathComponent) }
        guard selected.count == relativePaths.count else {
            throw SigningEngineError.injectionFailed("部分勾选的 DEB 插件在重新解析时未找到，请重新扫描。")
        }
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        for artifact in selected {
            let destination = outputDirectory.appendingPathComponent(artifact.fileURL.lastPathComponent,
                                                                       isDirectory: artifact.isFramework)
            guard !fm.fileExists(atPath: destination.path) else {
                throw SigningEngineError.injectionFailed("DEB 中存在同名插件：\(artifact.fileURL.lastPathComponent)")
            }
            try fm.copyItem(at: artifact.fileURL, to: destination)
        }
        let baseName = PackageService.safeName(debURL.deletingPathExtension().lastPathComponent)
        let zipURL = outputDirectory.deletingLastPathComponent()
            .appendingPathComponent("\(baseName)-plugins-\(UUID().uuidString.prefix(6)).zip")
        try pack(outputDirectory, to: zipURL)
        return [zipURL]
    }

    // MARK: - Deb 插件解析

    /// 将用户选中的 dylib / Framework / Deb 统一展开为可注入文件。
    /// Deb 只提取已知越狱插件目录，不执行 maintainer scripts，也不提取符号链接或特殊文件。
    private static func prepareInjections(_ injections: [SigningInjection],
                                          workRoot: URL,
                                          appURL: URL,
                                          targetBundleID requestedBundleID: String) throws -> [SigningInjection] {
        // DEB 是提取来源，不作为普通插件直接注入；必须先在「插件提取」中提取并归档。
        _ = workRoot
        _ = appURL
        _ = requestedBundleID
        guard !injections.contains(where: { $0.fileURL.pathExtension.lowercased() == "deb" }) else {
            throw SigningEngineError.injectionFailed("DEB 不能直接注入，请先到「插件提取」中提取插件。")
        }
        return injections
    }

    private static func extractDebArtifacts(at debURL: URL,
                                             workRoot: URL,
                                             targetBundleID: String,
                                             includeResourceBundles: Bool = true,
                                             filterForTargetBundleID: Bool = true) throws -> [SigningInjection] {
        let debData: Data
        do {
            debData = try Data(contentsOf: debURL, options: [.mappedIfSafe])
        } catch {
            throw SigningEngineError.injectionFailed("读取 Deb 失败：\(error.localizedDescription)")
        }
        guard debData.count >= 8, debData.count <= 128 * 1024 * 1024 else {
            throw SigningEngineError.injectionFailed("Deb 文件为空或超过 128 MB 安全处理上限")
        }

        let (memberName, compressedTar) = try dataTarMember(from: debData)
        let lowerName = memberName.lowercased()
        let tarData: Data
        do {
            if lowerName == "data.tar" {
                tarData = compressedTar
            } else if lowerName.hasSuffix(".tar.gz") {
                tarData = try GzipArchive.unarchive(archive: compressedTar)
            } else if lowerName.hasSuffix(".tar.xz") {
                tarData = try XZArchive.unarchive(archive: compressedTar)
            } else if lowerName.hasSuffix(".tar.bz2") {
                tarData = try BZip2.decompress(data: compressedTar)
            } else if lowerName.hasSuffix(".tar.lzma") {
                tarData = try LZMA.decompress(data: compressedTar)
            } else {
                throw SigningEngineError.injectionFailed("暂不支持 Deb 数据归档格式：\(memberName)")
            }
        } catch let error as SigningEngineError {
            throw error
        } catch {
            throw SigningEngineError.injectionFailed("解压 \(memberName) 失败：\(error.localizedDescription)")
        }
        guard !tarData.isEmpty, tarData.count <= 256 * 1024 * 1024 else {
            throw SigningEngineError.injectionFailed("Deb 解压后数据为空或超过 256 MB 安全处理上限")
        }

        let entries: [TarEntry]
        do {
            entries = try TarContainer.open(container: tarData)
        } catch {
            throw SigningEngineError.injectionFailed("TAR 目录损坏：\(error.localizedDescription)")
        }
        guard entries.count <= 50_000 else {
            throw SigningEngineError.injectionFailed("Deb 文件条目过多，已停止提取")
        }

        let extractionRoot = workRoot.appendingPathComponent("Deb-\(UUID().uuidString)", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: extractionRoot, withIntermediateDirectories: true)
        let allowedRoots = [
            "Library/Frameworks",
            "var/jb/Library/Frameworks",
            "Library/MobileSubstrate/DynamicLibraries",
            "var/jb/Library/MobileSubstrate/DynamicLibraries",
            "usr/lib/TweakInject",
            "var/jb/usr/lib/TweakInject",
            "Library/TweakInject",
            "var/jb/Library/TweakInject",
            "Library/Application Support",
            "var/jb/Library/Application Support"
        ]
        var totalExtracted = 0

        for entry in entries {
            // Debian TAR entries commonly prefix paths with "./" (for example,
            // "./Library/MobileSubstrate/DynamicLibraries/plugin.dylib").
            // Strip only leading "./" components; reject traversal and interior dot components.
            let rawComponents = entry.info.name
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
            let components = Array(rawComponents.drop(while: { $0 == "." }))
            guard !components.isEmpty,
                  !components.contains(".."),
                  !components.contains(".") else { continue }
            let relativePath = components.joined(separator: "/")
            guard allowedRoots.contains(where: { relativePath == $0 || relativePath.hasPrefix($0 + "/") }) else {
                continue
            }
            let destination = extractionRoot.appendingPathComponent(relativePath)
            switch entry.info.type {
            case .directory:
                try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            case .regular:
                guard let content = entry.data else { continue }
                guard content.count <= 64 * 1024 * 1024,
                      totalExtracted <= 256 * 1024 * 1024 - content.count else {
                    throw SigningEngineError.injectionFailed("Deb 插件文件超过安全提取大小限制")
                }
                totalExtracted += content.count
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
                try content.write(to: destination, options: .atomic)
            default:
                // 不解包 symlink、hardlink、设备节点、FIFO 或未知类型。
                continue
            }
        }

        var artifacts: [SigningInjection] = []
        var seenNames = Set<String>()

        let frameworkRoots = allowedRoots.filter { $0.hasSuffix("/Frameworks") }
        for relativeRoot in frameworkRoots {
            let directory = extractionRoot.appendingPathComponent(relativeRoot, isDirectory: true)
            guard let children = try? fileManager.contentsOfDirectory(at: directory,
                                                                      includingPropertiesForKeys: [.isDirectoryKey],
                                                                      options: [.skipsHiddenFiles]) else { continue }
            for framework in children where framework.pathExtension.lowercased() == "framework" {
                let attributes = try? fileManager.attributesOfItem(atPath: framework.path)
                let directoryValues = try? framework.resourceValues(forKeys: [.isDirectoryKey])
                guard attributes?[.type] as? FileAttributeType != .typeSymbolicLink,
                      directoryValues?.isDirectory == true,
                      seenNames.insert(framework.lastPathComponent.lowercased()).inserted else { continue }
                let infoURL = framework.appendingPathComponent("Info.plist")
                let info = (try? Data(contentsOf: infoURL))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                let executableName = (info?["CFBundleExecutable"] as? String)
                    ?? framework.deletingPathExtension().lastPathComponent
                guard !executableName.contains("/"), !executableName.contains("..") else { continue }
                let binary = framework.appendingPathComponent(executableName)
                guard fileManager.fileExists(atPath: binary.path), hasMachOMagic(at: binary) else { continue }
                try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
                artifacts.append(SigningInjection(fileURL: framework, isFramework: true, weak: false))
            }
        }

        let dylibRoots = allowedRoots.filter {
            $0.hasSuffix("MobileSubstrate/DynamicLibraries") || $0.hasSuffix("TweakInject")
        }
        for relativeRoot in dylibRoots {
            let directory = extractionRoot.appendingPathComponent(relativeRoot, isDirectory: true)
            guard let children = try? fileManager.contentsOfDirectory(at: directory,
                                                                      includingPropertiesForKeys: nil,
                                                                      options: [.skipsHiddenFiles]) else { continue }
            for dylib in children where dylib.pathExtension.lowercased() == "dylib" {
                let attributes = try? fileManager.attributesOfItem(atPath: dylib.path)
                guard attributes?[.type] as? FileAttributeType != .typeSymbolicLink,
                      hasMachOMagic(at: dylib),
                      seenNames.insert(dylib.lastPathComponent.lowercased()).inserted,
                      (!filterForTargetBundleID || shouldInjectDebDylib(dylib, targetBundleID: targetBundleID)) else { continue }
                try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dylib.path)
                artifacts.append(SigningInjection(fileURL: dylib, isFramework: false, weak: false))
            }
        }

        if includeResourceBundles {
            let supportRoots = allowedRoots.filter { $0.hasSuffix("Application Support") }
            for relativeRoot in supportRoots {
                let directory = extractionRoot.appendingPathComponent(relativeRoot, isDirectory: true)
                guard let enumerator = fileManager.enumerator(at: directory,
                                                              includingPropertiesForKeys: [.isDirectoryKey],
                                                              options: [.skipsHiddenFiles]) else { continue }
                for case let bundle as URL in enumerator where bundle.pathExtension.lowercased() == "bundle" {
                    let attributes = try? fileManager.attributesOfItem(atPath: bundle.path)
                    let directoryValues = try? bundle.resourceValues(forKeys: [.isDirectoryKey])
                    guard attributes?[.type] as? FileAttributeType != .typeSymbolicLink,
                          directoryValues?.isDirectory == true,
                          seenNames.insert(bundle.lastPathComponent.lowercased()).inserted else { continue }
                    artifacts.append(SigningInjection(fileURL: bundle, isResourceBundle: true))
                }
            }
        }

        guard !artifacts.isEmpty else {
            throw SigningEngineError.injectionFailed("Deb 中没有找到适用于应用的 Mach-O dylib 或 Framework")
        }
        return artifacts
    }

    /// 解析 Debian ar 外层容器，支持普通成员名、GNU 长文件名表和 BSD #1/ 扩展名。
    private static func dataTarMember(from data: Data) throws -> (String, Data) {
        let magic = Data("!<arch>\n".utf8)
        guard data.count >= 8, data.prefix(8) == magic else {
            throw SigningEngineError.injectionFailed("文件不是有效的 Debian ar 归档")
        }
        var offset = 8
        var longNameTable = Data()
        var found: (String, Data)?

        while offset < data.count {
            guard data.count - offset >= 60 else {
                throw SigningEngineError.injectionFailed("Deb ar 成员头被截断")
            }
            let header = data.subdata(in: offset..<(offset + 60))
            guard header[58] == 0x60, header[59] == 0x0A else {
                throw SigningEngineError.injectionFailed("Deb ar 成员头标记无效")
            }
            let sizeText = String(data: header[48..<58], encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let memberSize = Int(sizeText), memberSize >= 0 else {
                throw SigningEngineError.injectionFailed("Deb ar 成员大小无效")
            }
            let contentStart = offset + 60
            guard memberSize <= data.count - contentStart else {
                throw SigningEngineError.injectionFailed("Deb ar 成员内容超出文件范围")
            }
            var memberData = data.subdata(in: contentStart..<(contentStart + memberSize))
            let rawName = String(data: header[0..<16], encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if rawName == "//" {
                longNameTable = memberData
            } else if rawName != "/", !rawName.hasPrefix("__.SYMDEF") {
                let resolvedName: String
                if rawName.hasPrefix("#1/"), let nameLength = Int(rawName.dropFirst(3)),
                   nameLength >= 0, nameLength <= memberData.count {
                    resolvedName = String(data: memberData.prefix(nameLength), encoding: .utf8) ?? ""
                    memberData = Data(memberData.dropFirst(nameLength))
                } else if rawName.hasPrefix("/"), let nameOffset = Int(rawName.dropFirst()) {
                    guard nameOffset >= 0, nameOffset < longNameTable.count else {
                        throw SigningEngineError.injectionFailed("Deb GNU 长文件名偏移无效")
                    }
                    let tail = longNameTable.subdata(in: nameOffset..<longNameTable.count)
                    let end = tail.firstIndex(where: { $0 == 0x2F || $0 == 0x0A || $0 == 0x00 }) ?? tail.endIndex
                    resolvedName = String(data: tail[..<end], encoding: .utf8) ?? ""
                } else {
                    resolvedName = rawName.hasSuffix("/") ? String(rawName.dropLast()) : rawName
                }
                if resolvedName.lowercased().hasPrefix("data.tar") {
                    guard found == nil else {
                        throw SigningEngineError.injectionFailed("Deb 中存在多个 data.tar 数据成员")
                    }
                    found = (resolvedName, memberData)
                }
            }

            offset = contentStart + memberSize
            if memberSize % 2 == 1 { offset += 1 }
        }
        guard let found else {
            throw SigningEngineError.injectionFailed("Deb 中没有找到 data.tar 数据成员")
        }
        return found
    }

    private static func shouldInjectDebDylib(_ dylibURL: URL, targetBundleID: String) -> Bool {
        let filterURL = dylibURL.deletingPathExtension().appendingPathExtension("plist")
        guard let data = try? Data(contentsOf: filterURL),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return true
        }
        let filter = plist["Filter"] as? [String: Any] ?? plist
        if let bundles = filter["Bundles"] as? [String], !bundles.isEmpty,
           !bundles.contains("*"), !bundles.contains(targetBundleID) {
            return false
        }
        if let excluded = filter["ExcludedBundles"] as? [String],
           excluded.contains(targetBundleID) {
            return false
        }
        return true
    }

    // MARK: - 注入

    private static func applyInjections(_ injections: [SigningInjection],
                                        to appURL: URL,
                                        onUpdate: @escaping @Sendable (SigningProgress) -> Void) throws {
        let fm = FileManager.default

        let infoURL = appURL.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
              let executableName = info["CFBundleExecutable"] as? String,
              !executableName.isEmpty else {
            throw SigningEngineError.injectionFailed("CFBundleExecutable")
        }
        let executable = appURL.appendingPathComponent(executableName)

        let frameworks = appURL.appendingPathComponent("Frameworks", isDirectory: true)
        try? fm.createDirectory(at: frameworks, withIntermediateDirectories: true)

        // 与 zsign 内置注入对齐：单文件 dylib 放 .app 根目录，用普通 LC_LOAD_DYLIB，
        // loadPath 为 @executable_path/<短名>；文件名改用固定短 ASCII 名，避免本地
        // UUID 前缀 / 中文长名进入 load command。framework 仍放 Frameworks 子目录。
        var bareIndex = 0
        for injection in injections {
            if injection.isResourceBundle {
                let destination = appURL.appendingPathComponent(injection.fileURL.lastPathComponent, isDirectory: true)
                try? fm.removeItem(at: destination)
                do {
                    try fm.copyItem(at: injection.fileURL, to: destination)
                } catch {
                    throw SigningEngineError.injectionFailed("资源 bundle \(injection.fileURL.lastPathComponent) · \(error.localizedDescription)")
                }
                onUpdate(SigningProgress(phase: "注入资源", progress: 0.39, detail: destination.lastPathComponent))
                continue
            }
            let loadPath: String
            let destination: URL
            if injection.isFramework {
                let destinationName = injection.fileURL.lastPathComponent
                destination = frameworks.appendingPathComponent(destinationName)
                try? fm.removeItem(at: destination)
                do {
                    try fm.copyItem(at: injection.fileURL, to: destination)
                } catch {
                    throw SigningEngineError.injectionFailed("\(destinationName) · \(error.localizedDescription)")
                }
                let frameworkInfo = (try? Data(contentsOf: destination.appendingPathComponent("Info.plist")))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                let binaryName = (frameworkInfo?["CFBundleExecutable"] as? String)
                    ?? destination.deletingPathExtension().lastPathComponent
                let frameworkBinary = destination.appendingPathComponent(binaryName)
                guard fm.fileExists(atPath: frameworkBinary.path), hasMachOMagic(at: frameworkBinary) else {
                    throw SigningEngineError.injectionFailed("Framework 主程序不是有效的 iOS Mach-O：\(destinationName)")
                }
                loadPath = "@executable_path/Frameworks/\(destinationName)/\(binaryName)"
            } else {
                let shortName = "inject\(bareIndex).dylib"
                bareIndex += 1
                destination = appURL.appendingPathComponent(shortName)
                try? fm.removeItem(at: destination)
                do {
                    try fm.copyItem(at: injection.fileURL, to: destination)
                } catch {
                    throw SigningEngineError.injectionFailed("\(shortName) · \(error.localizedDescription)")
                }
                guard hasMachOMagic(at: destination) else {
                    throw SigningEngineError.injectionFailed("插件不是有效的 iOS Mach-O 动态库：\(injection.fileURL.lastPathComponent)")
                }
                loadPath = "@executable_path/\(shortName)"
            }

            let injected = SigningGateway.injectDyLib(executablePath: executable.path,
                                                     loadPath: loadPath,
                                                     weak: injection.weak)
            guard injected else {
                throw SigningEngineError.injectionFailed(loadPath)
            }
            onUpdate(SigningProgress(phase: "注入", progress: 0.38, detail: loadPath))
        }
    }

    /// 仅允许 iOS Mach-O 动态库进入注入流程，避免把 Android/Linux ELF .so 当作 dylib。
    private static func hasMachOMagic(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4), data.count == 4 else { return false }
        let littleEndian = UInt32(data[0])
            | (UInt32(data[1]) << 8)
            | (UInt32(data[2]) << 16)
            | (UInt32(data[3]) << 24)
        let bigEndian = (UInt32(data[0]) << 24)
            | (UInt32(data[1]) << 16)
            | (UInt32(data[2]) << 8)
            | UInt32(data[3])
        let knownMagics: Set<UInt32> = [0xFEEDFACE, 0xFEEDFACF, 0xCAFEBABE, 0xCAFEBABF]
        return knownMagics.contains(littleEndian) || knownMagics.contains(bigEndian)
    }

    // MARK: - 描述文件授权预检

    // MARK: - 主签名与结果验证

    /// 签名后重新读取主程序，并确认 Mach-O 已带签名；需要安装时同时确认描述文件已嵌入。
    private static func verifySignedApp(appURL: URL, request: SigningRequest, sourceBundleID: String,
                                        effectiveBundleID: String, requireProvision: Bool) throws {
        let infoURL = appURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let executableName = info["CFBundleExecutable"] as? String,
              !executableName.isEmpty else {
            throw SigningEngineError.signFailed("签名后无法读取主程序信息")
        }
        let actualMainID = try readBundleIdentifier(at: appURL)
        guard actualMainID == effectiveBundleID else {
            throw SigningEngineError.signFailed("签名后主应用 Bundle ID 不一致：预期 \(effectiveBundleID)，实际 \(actualMainID)")
        }
        guard bundleID(actualMainID, matches: request.primaryProfileBundleIDPattern) else {
            throw SigningEngineError.signFailed("主应用 Bundle ID 未被所选描述文件授权：\(actualMainID)")
        }
        let executableURL = appURL.appendingPathComponent(executableName)
        guard FileManager.default.fileExists(atPath: executableURL.path),
              SigningGateway.isSigned(executablePath: executableURL.path) else {
            throw SigningEngineError.signFailed("签名后校验失败：主程序未检测到代码签名")
        }
        if requireProvision {
            let provisionURL = appURL.appendingPathComponent("embedded.mobileprovision")
            guard FileManager.default.fileExists(atPath: provisionURL.path) else {
                throw SigningEngineError.signFailed("签名后校验失败：缺少内嵌描述文件")
            }
        }

        // zsign 会递归签名嵌套的 .app / .appex / .framework / .xctest；
        // 这里逐个检查可执行文件，并检查注入后的独立 dylib。
        guard let enumerator = FileManager.default.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw SigningEngineError.signFailed("无法扫描签名后的组件，校验已中止")
        }
        let bundleExtensions: Set<String> = ["app", "appex", "framework", "xctest"]
        for case let itemURL as URL in enumerator {
            let ext = itemURL.pathExtension.lowercased()
            if bundleExtensions.contains(ext) {
                let nestedInfoURL = itemURL.appendingPathComponent("Info.plist")
                guard let nestedData = try? Data(contentsOf: nestedInfoURL),
                      let nestedInfo = (try? PropertyListSerialization.propertyList(from: nestedData, format: nil)) as? [String: Any],
                      let nestedExecutable = nestedInfo["CFBundleExecutable"] as? String,
                      !nestedExecutable.isEmpty,
                      !nestedExecutable.contains("/"),
                      !nestedExecutable.contains("..") else {
                    // Watch App containers may have no executable; other code bundles may not.
                    if ext == "app" { continue }
                    throw SigningEngineError.signFailed("嵌套组件缺少有效的 Info.plist 或可执行文件：\(itemURL.lastPathComponent)")
                }
                if ["app", "appex"].contains(ext) {
                    let actualID = try readBundleIdentifier(at: itemURL)
                    // Validate against the same remapped Bundle ID used when embedding
                    // the component profile and signing this nested target.
                    let signingID = mappedBundleID(
                        actualID,
                        sourceBundleID: sourceBundleID,
                        targetBundleID: effectiveBundleID
                    )
                    _ = try profileURL(for: signingID, request: request)
                }
                let nestedExecutableURL = itemURL.appendingPathComponent(nestedExecutable)
                guard FileManager.default.fileExists(atPath: nestedExecutableURL.path),
                      hasMachOMagic(at: nestedExecutableURL),
                      SigningGateway.isSigned(executablePath: nestedExecutableURL.path) else {
                    throw SigningEngineError.signFailed("嵌套组件签名校验失败：\(itemURL.lastPathComponent)")
                }
                if ["app", "appex"].contains(ext), requireProvision {
                    let nestedProfile = itemURL.appendingPathComponent("embedded.mobileprovision")
                    guard FileManager.default.fileExists(atPath: nestedProfile.path) else {
                        throw SigningEngineError.signFailed("嵌套应用或扩展缺少内嵌描述文件：\(itemURL.lastPathComponent)")
                    }
                }
            } else if ext == "dylib" {
                guard hasMachOMagic(at: itemURL),
                      SigningGateway.isSigned(executablePath: itemURL.path) else {
                    throw SigningEngineError.signFailed("动态库签名校验失败：\(itemURL.lastPathComponent)")
                }
            }
        }
    }

    /// 将当前描述文件复制到每个独立嵌套 App/Extension，包括 Watch App 及其 WatchKit Extension。
    /// 每个目标的 Bundle ID 已在签名前统一完成授权范围检查。
    private static func embedProvisionInNestedTargets(appURL: URL, request: SigningRequest,
                                                       sourceBundleID: String, effectiveBundleID: String) throws {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw SigningEngineError.signFailed("无法扫描 App Extension")
        }
        for case let extensionURL as URL in enumerator
        where ["app", "appex"].contains(extensionURL.pathExtension.lowercased())
            && bundleExecutableURL(at: extensionURL) != nil {
            let originalIdentifier = try readBundleIdentifier(at: extensionURL)
            let identifier = mappedBundleID(originalIdentifier, sourceBundleID: sourceBundleID, targetBundleID: effectiveBundleID)
            let selectedProfileURL = try profileURL(for: identifier, request: request)
            let profileData: Data
            do {
                profileData = try Data(contentsOf: selectedProfileURL)
            } catch {
                throw SigningEngineError.signFailed("读取组件描述文件失败（\(identifier)）：\(error.localizedDescription)")
            }
            guard !profileData.isEmpty else {
                throw SigningEngineError.signFailed("组件描述文件内容为空：\(identifier)")
            }
            let destination = extensionURL.appendingPathComponent("embedded.mobileprovision")
            do {
                try profileData.write(to: destination, options: .atomic)
            } catch {
                throw SigningEngineError.signFailed("无法为嵌套目标 \(identifier) 写入描述文件：\(error.localizedDescription)")
            }
        }
    }

    /// 为嵌套 App/Extension 选择能覆盖其 Bundle ID 的描述文件。
    /// 主应用描述文件也参与匹配，但不会被强行套用到不匹配的扩展。
    /// 只映射属于原主 App 命名空间的子组件；独立 Bundle ID 保持原样。
    private static func mappedBundleID(_ bundleID: String, sourceBundleID: String, targetBundleID: String) -> String {
        guard !sourceBundleID.isEmpty, !targetBundleID.isEmpty, sourceBundleID != targetBundleID else { return bundleID }
        let prefix = sourceBundleID + "."
        guard bundleID.hasPrefix(prefix) else { return bundleID }
        return targetBundleID + String(bundleID.dropFirst(sourceBundleID.count))
    }

    private static func bundleID(_ bundleID: String, matches pattern: String) -> Bool {
        let normalized = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }
        if normalized == "*" { return true }
        if normalized.hasSuffix("*") {
            return bundleID.hasPrefix(String(normalized.dropLast()))
        }
        return normalized == bundleID
    }

    private static func profileURL(for bundleID: String, request: SigningRequest) throws -> URL {
        var candidates: [(pattern: String, url: URL)] = []
        if !request.primaryProfileBundleIDPattern.isEmpty {
            candidates.append((request.primaryProfileBundleIDPattern, request.profileURL))
        }
        for profile in request.profileURLsByBundleIDPattern {
            candidates.append((profile.bundleIDPattern, profile.url))
        }
        let matching = candidates.filter { candidate in
            let normalized = candidate.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches: Bool
            if normalized.isEmpty {
                matches = false
            } else if normalized == "*" {
                matches = true
            } else if normalized.hasSuffix("*") {
                matches = bundleID.hasPrefix(String(normalized.dropLast()))
            } else {
                matches = normalized == bundleID
            }
            return matches && FileManager.default.fileExists(atPath: candidate.url.path)
        }.sorted {
            let leftExact = $0.pattern == bundleID
            let rightExact = $1.pattern == bundleID
            if leftExact != rightExact { return leftExact }
            return $0.pattern.count > $1.pattern.count
        }
        guard let selected = matching.first else {
            throw SigningEngineError.signFailed("找不到适用于组件 Bundle ID「\(bundleID)」的描述文件。请导入覆盖该 App ID 的描述文件，并确认其已授权当前签名证书。")
        }
        return selected.url
    }
    /// 先签主 App，再按由内到外的顺序独立签署每个嵌套 .app/.appex。
    /// 主包签名时跳过这些目标，避免 zsign 用主 App 的签名上下文覆盖子目标；
    /// 每个子目标签名时也跳过自己的子目标，确保每个 Bundle 独立完成签名。
    private static func signAppAndNestedTargets(
        appURL: URL,
        request: SigningRequest,
        sourceBundleID: String,
        effectiveBundleID: String,
        onUpdate: @escaping @Sendable (SigningProgress) -> Void
    ) throws {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw SigningEngineError.signFailed("无法扫描嵌套应用和扩展")
        }

        var targets: [URL] = []
        for case let candidate as URL in enumerator
        where ["app", "appex"].contains(candidate.pathExtension.lowercased()) {
            guard let executableURL = bundleExecutableURL(at: candidate) else {
                if candidate.pathExtension.lowercased() == "appex" {
                    throw SigningEngineError.signFailed("扩展缺少有效的可执行文件：\(candidate.lastPathComponent)")
                }
                // 某些 Watch App 只是容器壳，没有独立可执行文件；由其中的 WatchKit Extension 承担签名。
                continue
            }
            guard hasMachOMagic(at: executableURL) else {
                throw SigningEngineError.signFailed("组件主程序不是有效的 Mach-O：\(candidate.lastPathComponent)")
            }
            targets.append(candidate)
        }
        targets.sort {
            let leftDepth = $0.pathComponents.count
            let rightDepth = $1.pathComponents.count
            return leftDepth == rightDepth ? $0.path < $1.path : leftDepth > rightDepth
        }

        let rootPath = appURL.standardizedFileURL.path
        func relativePath(_ url: URL) -> String {
            String(url.standardizedFileURL.path.dropFirst(rootPath.count + 1))
        }
        func descendants(of target: URL) -> [String] {
            let base = target.standardizedFileURL.path + "/"
            return targets.compactMap { candidate in
                let path = candidate.standardizedFileURL.path
                guard path.hasPrefix(base) else { return nil }
                return String(path.dropFirst(base.count))
            }
        }

        // 迁移 APP SigningService 的 Bundle ID 引用映射：
        // Watch companion / extension plist 中引用的旧 Bundle ID 必须同步更新。
        var referenceMappings: [String: String] = [:]
        if !sourceBundleID.isEmpty, !effectiveBundleID.isEmpty {
            referenceMappings[sourceBundleID] = effectiveBundleID
        }
        for target in targets {
            let original = try readBundleIdentifier(at: target)
            referenceMappings[original] = mappedBundleID(
                original, sourceBundleID: sourceBundleID, targetBundleID: effectiveBundleID
            )
        }

        // 先签最深层组件，再签它们的父级，最后签主 App。
        // 这样父级 CodeResources 记录的是子组件最终签名后的内容，不会被后续子签名破坏。
        for (index, target) in targets.enumerated() {
            let originalIdentifier = try readBundleIdentifier(at: target)
            let identifier = mappedBundleID(originalIdentifier, sourceBundleID: sourceBundleID, targetBundleID: effectiveBundleID)
            try rewriteTargetReferences(
                at: target,
                replacements: referenceMappings,
                sourceBundleID: sourceBundleID,
                targetBundleID: effectiveBundleID,
                onUpdate: onUpdate
            )
            onUpdate(SigningProgress(
                phase: "签名组件",
                progress: 0.48 + 0.18 * Double(index + 1) / Double(max(targets.count, 1)),
                detail: "\(identifier) · \(target.lastPathComponent)"
            ))
            let targetProfileURL = try profileURL(for: identifier, request: request)
            try SigningGateway.signBundle(
                appPath: target.path,
                profilePath: targetProfileURL.path,
                p12Path: request.certificateURL.path,
                password: request.password,
                customIdentifier: identifier,
                removeProvision: !request.embedProvision,
                skipSignPaths: descendants(of: target)
            )
        }

        onUpdate(SigningProgress(phase: "签名主应用", progress: 0.70, detail: appURL.lastPathComponent))
        try signMainApp(
            appURL: appURL,
            request: request,
            skipSignPaths: targets.map(relativePath)
        )
    }

    /// Keeps embedded Watch/extension references aligned with the Bundle IDs
    /// actually signed, matching the APP repository's SigningService behavior.
    private static func rewriteTargetReferences(
        at targetURL: URL,
        replacements: [String: String],
        sourceBundleID: String,
        targetBundleID: String,
        onUpdate: @escaping @Sendable (SigningProgress) -> Void
    ) throws {
        let infoURL = targetURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              var plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return
        }

        func mapped(_ value: String) -> String {
            if let exact = replacements[value] { return exact }
            if !sourceBundleID.isEmpty, !targetBundleID.isEmpty,
               value.hasPrefix(sourceBundleID + ".") {
                return targetBundleID + String(value.dropFirst(sourceBundleID.count))
            }
            return value
        }

        var changed = false
        if let companion = plist["WKCompanionAppBundleIdentifier"] as? String {
            let updated = mapped(companion)
            if updated != companion {
                plist["WKCompanionAppBundleIdentifier"] = updated
                changed = true
                onUpdate(SigningProgress(phase: "更新组件引用", progress: 0.47,
                                         detail: "\(companion) → \(updated)"))
            }
        }
        if var extensionDict = plist["NSExtension"] as? [String: Any],
           var attributes = extensionDict["NSExtensionAttributes"] as? [String: Any],
           let appBundleID = attributes["WKAppBundleIdentifier"] as? String {
            let updated = mapped(appBundleID)
            if updated != appBundleID {
                attributes["WKAppBundleIdentifier"] = updated
                extensionDict["NSExtensionAttributes"] = attributes
                plist["NSExtension"] = extensionDict
                changed = true
                onUpdate(SigningProgress(phase: "更新组件引用", progress: 0.47,
                                         detail: "\(appBundleID) → \(updated)"))
            }
        }
        guard changed else { return }
        let updatedData = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .binary, options: 0
        )
        try updatedData.write(to: infoURL, options: .atomic)
    }

    private static func bundleExecutableURL(at bundleURL: URL) -> URL? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let executableName = info["CFBundleExecutable"] as? String,
              !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("..") else {
            return nil
        }
        let executableURL = bundleURL.appendingPathComponent(executableName)
        return FileManager.default.fileExists(atPath: executableURL.path) ? executableURL : nil
    }

    private static func readBundleIdentifier(at bundleURL: URL) throws -> String {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String,
              !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SigningEngineError.signFailed("无法读取组件 Bundle ID：\(bundleURL.lastPathComponent)")
        }
        return identifier
    }

    private static func signMainApp(
        appURL: URL,
        request: SigningRequest,
        skipSignPaths: [String]
    ) throws {
        var entitlementsPath = ""
        var temporaryEntitlementsURL: URL?
        if let data = request.entitlementsData {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("ipazs-entitlements-\(UUID().uuidString).plist")
            try data.write(to: url, options: .atomic)
            entitlementsPath = url.path
            temporaryEntitlementsURL = url
        }
        defer {
            if let url = temporaryEntitlementsURL { try? FileManager.default.removeItem(at: url) }
        }
        try SigningGateway.signBundle(
            appPath: appURL.path,
            profilePath: request.profileURL.path,
            p12Path: request.certificateURL.path,
            password: request.password,
            entitlementsPath: entitlementsPath,
            customIdentifier: request.bundleIdentifier,
            customName: request.displayName,
            customVersion: request.version,
            removeProvision: !request.embedProvision,
            skipSignPaths: skipSignPaths
        )
    }

    // MARK: - 自定义图标

    /// 把选中的 PNG 缩放覆盖到 .app 内 AppIcon.appiconset 的所有 png 文件。
    private static func replaceAppIcon(_ iconURL: URL, in appURL: URL) throws {
        let fm = FileManager.default
        let iconData = try Data(contentsOf: iconURL)
        guard let source = CGImageSourceCreateWithData(iconData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw SigningEngineError.missingInput("无法读取选中的图标图片")
        }
        // 递归定位 AppIcon.appiconset（xcassets 解包后的目录）。
        guard let enumerator = fm.enumerator(at: appURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            throw SigningEngineError.missingInput("无法扫描 IPA 图标资源")
        }
        var iconSet: URL?
        for case let dir as URL in enumerator {
            let values = try? dir.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true, dir.lastPathComponent == "AppIcon.appiconset" else { continue }
            iconSet = dir
            break
        }
        guard let setDir = iconSet else {
            // 没有 xcassets 图集：退而覆盖 .app 根下 CFBundleIconFiles 声明的 png。
            let replaced = try replaceDeclaredIcons(cgImage, in: appURL)
            guard replaced > 0 else {
                throw SigningEngineError.missingInput("未找到可替换的 PNG 图标资源；Assets.car 图标当前不支持直接编辑")
            }
            return
        }
        let manifestURL = setDir.appendingPathComponent("Contents.json")
        var replacedCount = 0
        if let manifestData = try? Data(contentsOf: manifestURL),
           let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
           let images = manifest["images"] as? [[String: Any]] {
            for image in images {
                guard let fileName = image["filename"] as? String,
                      fileName.lowercased().hasSuffix(".png"),
                      !fileName.contains("/"),
                      !fileName.contains("..") else { continue }
                let target = setDir.appendingPathComponent(fileName)
                let rendered: Data?
                if fm.fileExists(atPath: target.path) {
                    rendered = scaledPNG(cgImage, targetURL: target)
                } else if let size = image["size"] as? String {
                    let parts = size.split(separator: "x")
                    let scaleText = image["scale"] as? String ?? "1x"
                    let scale = Double(scaleText.replacingOccurrences(of: "x", with: "")) ?? 1
                    if parts.count == 2,
                       let pointWidth = Double(String(parts[0])),
                       let pointHeight = Double(String(parts[1])),
                       pointWidth > 0, pointHeight > 0, scale > 0 {
                        rendered = scaledPNG(cgImage,
                                             width: Int((pointWidth * scale).rounded()),
                                             height: Int((pointHeight * scale).rounded()))
                    } else {
                        rendered = nil
                    }
                } else {
                    rendered = nil
                }
                if let rendered {
                    try rendered.write(to: target, options: .atomic)
                    replacedCount += 1
                }
            }
        } else {
            let entries = (try? fm.contentsOfDirectory(at: setDir, includingPropertiesForKeys: nil)) ?? []
            let pngs = entries.filter { $0.pathExtension.lowercased() == "png" }
            for png in pngs {
                if let resized = scaledPNG(cgImage, targetURL: png) {
                    try resized.write(to: png, options: .atomic)
                    replacedCount += 1
                }
            }
        }
        guard replacedCount > 0 else {
            throw SigningEngineError.missingInput("AppIcon.appiconset 中没有可替换或重建的 PNG 图标；若图标只存在于 Assets.car，当前暂不支持")
        }
    }

    /// 读取目标 png 的原始尺寸，把源图等比缩放居中绘制后返回 PNG 数据。
    private static func scaledPNG(_ cgImage: CGImage, targetURL: URL) -> Data? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(targetURL as CFURL, opts),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, w > 0,
              let h = props[kCGImagePropertyPixelHeight] as? Int, h > 0 else { return nil }
        return scaledPNG(cgImage, width: w, height: h)
    }

    /// 按给定像素尺寸渲染 PNG；用于补齐 Contents.json 中缺失的 AppIcon 文件。
    private static func scaledPNG(_ cgImage: CGImage, width w: Int, height h: Int) -> Data? {
        guard w > 0, h > 0, w <= 2048, h <= 2048 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let white = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [1, 1, 1, 1])!
        ctx.setFillColor(white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // CGContext 原点在左下，翻转 Y 轴避免图标上下颠倒。
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let sx = CGFloat(w) / CGFloat(cgImage.width)
        let sy = CGFloat(h) / CGFloat(cgImage.height)
        let scale = min(sx, sy)
        let drawW = CGFloat(cgImage.width) * scale
        let drawH = CGFloat(cgImage.height) * scale
        ctx.interpolationQuality = CGInterpolationQuality.high
        ctx.draw(cgImage, in: CGRect(x: (CGFloat(w) - drawW) / 2, y: (CGFloat(h) - drawH) / 2, width: drawW, height: drawH))
        guard let result = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, result, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// 无 xcassets 时，按 Info.plist 的 CFBundleIconFiles 覆盖根目录图标 png。
    @discardableResult
    private static func replaceDeclaredIcons(_ cgImage: CGImage, in appURL: URL) throws -> Int {
        let infoURL = appURL.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any] else { return 0 }
        func names(from dict: [String: Any]?) -> [String] {
            guard let dict else { return [] }
            let primary = (dict["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconFiles"] as? [String] ?? []
            return primary
        }
        var files = names(from: info["CFBundleIcons"] as? [String: Any])
        files += names(from: info["CFBundleIcons~ipad"] as? [String: Any])
        files += (info["CFBundleIconFiles"] as? [String] ?? [])
        var replacedCount = 0
        let rootFiles = (try? FileManager.default.contentsOfDirectory(at: appURL, includingPropertiesForKeys: nil)) ?? []
        for base in files where !base.isEmpty {
            for png in rootFiles where png.pathExtension.lowercased() == "png" {
                let name = png.deletingPathExtension().lastPathComponent.lowercased()
                let b = base.lowercased()
                if name == b || name.hasPrefix(b + "@") || name.hasPrefix(b + "~") {
                    if let data = scaledPNG(cgImage, targetURL: png) {
                        try data.write(to: png, options: .atomic)
                        replacedCount += 1
                    }
                }
            }
        }
        return replacedCount
    }

    // MARK: - 打包（ZIPFoundation，递归加文件条目；目录由文件条目隐含）

    private static func pack(_ source: URL, to destination: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        let archive = try ZIPFoundation.Archive(url: destination, accessMode: .create)
        try addFiles(in: source, relativeTo: source, archive: archive, fm: fm)
    }

    private static func addFiles(in dir: URL,
                                 relativeTo root: URL,
                                 archive: ZIPFoundation.Archive,
                                 fm: FileManager) throws {
        let children = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [])
        for child in children {
            let values = try child.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                try addFiles(in: child, relativeTo: root, archive: archive, fm: fm)
            } else {
                let relative = child.path.replacingOccurrences(of: root.path + "/", with: "")
                try archive.addEntry(with: relative, relativeTo: root, compressionMethod: .deflate)
            }
        }
    }
}