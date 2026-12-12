import Foundation

enum PackageImportService {
    static func prepare(_ source: URL, id: UUID) throws -> StoreApp {
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, ["ipa", "zip", "deb", "dylib", "framework", "so", "bundle"].contains(ext) else {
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
            // 非 IPA（zip / deb / dylib / framework / so / bundle）没有 Info.plist，不做 IPA 元信息解析，
            // 先给占位 StoreApp，落包后由 DownloadManager 按类型分流。
            if ext == "ipa" {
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
