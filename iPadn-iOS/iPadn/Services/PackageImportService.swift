import Foundation

enum PackageImportService {
    static func prepare(_ source: URL, id: UUID) throws -> StoreApp {
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL else {
            throw ToolError.message(AppText.text("请选择 IPA、压缩包或插件文件"))
        }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let stage = LocalResources.stagingURL(id)
        do {
            var coordinationError: NSError?
            var copyError: Error?
            // Coordinate provider access so Files and iCloud can materialize their
            // local copy before we inspect it. The original file remains untouched.
            NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { readable in
                do { try FileManager.default.copyItem(at: readable, to: stage) }
                catch { copyError = error }
            }
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }

            // 部分文件提供器会返回没有扩展名的临时 URL。复制到受控暂存区后，
            // 同时按 IPA 结构和文件头识别，避免把 IPA 当普通 ZIP，或直接拒绝 ZIP / 插件。
            let stagedKind = PackageKindInspector.inspect(url: stage)
            let isIPA = ext == "ipa" || (ext != "zip" && stagedKind == .zip && (try? PackageService.inspect(stage)) != nil)
            let isFrameworkDirectory = ext == "framework" &&
                ((try? stage.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true)
            let supportedExtensions = ["ipa", "zip", "deb", "dylib", "framework", "so", "bundle"]
            guard supportedExtensions.contains(ext) || isIPA || isFrameworkDirectory ||
                    stagedKind == .zip || stagedKind == .deb || stagedKind == .dylib else {
                throw ToolError.message(AppText.text("请选择有效的 IPA、ZIP、Deb、dylib 或 Framework 文件"))
            }
            // 非 IPA（zip / deb / dylib / framework / so / bundle）没有 Info.plist，不做 IPA 元信息解析，
            // 先给占位 StoreApp，落包后由 DownloadManager 按类型分流。
            if isIPA {
                return try PackageService.inspect(stage)
            }
            let name = source.deletingPathExtension().lastPathComponent
            return StoreApp(id: UUID().uuidString, name: name, bundleID: "", version: "")
        } catch {
            try? FileManager.default.removeItem(at: stage)
            throw error
        }
    }
}
