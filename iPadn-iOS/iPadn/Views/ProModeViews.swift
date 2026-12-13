import SwiftUI
import UniformTypeIdentifiers
import ZIPFoundation

/// 专业模式: the device identifier Apple sees and each account's sign-in
/// token. Only reachable when 专业模式 is on.
struct CredentialsView: View {
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var apple: AppleService
    @State private var editing = false
    @State private var draft = ""
    @State private var revealed = Set<String>()
    var body: some View {
        Form {
            Section {
                LabeledContent("设备标识") {
                    Text(apple.guid).font(.body.monospaced()).textSelection(.enabled)
                }
                Button("拷贝设备标识", systemImage: "doc.on.doc") { copy(apple.guid, secret: false) }
                Button("修改设备标识", systemImage: "pencil") { draft = apple.guid; editing = true }
                    .accessibilityIdentifier("pro.edit-device")
            } header: { Text("这台设备") } footer: {
                Text("Apple 用设备标识识别正在下载的设备。修改后，已登录的账号可能需要重新登录；Apple 也会限制一个账号同时使用的设备数量。")
            }
            if apple.accounts.isEmpty {
                Section { Text("还没有登录 Apple 账号。").foregroundStyle(.secondary) }
            }
            ForEach(apple.accounts) { account in
                Section {
                    if !account.dsid.isEmpty {
                        LabeledContent("DSID") { Text(account.dsid).font(.body.monospaced()).textSelection(.enabled) }
                    }
                    if !account.storeFront.isEmpty { LabeledContent("商店代码", value: account.storeFront) }
                    LabeledContent("令牌") {
                        Text(revealed.contains(account.id) ? account.passwordToken : String(repeating: "•", count: 12))
                            .font(.footnote.monospaced()).lineLimit(revealed.contains(account.id) ? nil : 1)
                            .textSelection(.enabled)
                    }
                    Button(revealed.contains(account.id) ? "隐藏令牌" : "显示令牌",
                           systemImage: revealed.contains(account.id) ? "eye.slash" : "eye") {
                        if revealed.contains(account.id) { revealed.remove(account.id) } else { revealed.insert(account.id) }
                    }
                    Button("拷贝令牌", systemImage: "doc.on.doc") { copy(account.passwordToken, secret: true) }
                        .disabled(account.passwordToken.isEmpty)
                } header: { Text(account.id).textCase(nil) }
            }
            if !apple.accounts.isEmpty {
                Section {} footer: {
                    Text("令牌可以直接访问你的 Apple 账号，请勿分享给任何人。拷贝的令牌两分钟后会从剪贴板清除。")
                }
            }
        }
        .toolPage().navigationTitle("账号与设备标识").navigationBarTitleDisplayMode(.inline)
        .alert("修改设备标识", isPresented: $editing) {
            TextField("12 位十六进制字符", text: $draft)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button("随机生成") { save(AppleService.randomGUID()) }
            Button("保存") { save(draft) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("修改后，已登录的账号可能需要重新登录。")
        }
    }
    private func save(_ value: String) {
        do { try apple.setGUID(value); store.infoMessage = AppText.text("已修改设备标识") }
        catch { store.errorMessage = error.localizedDescription }
    }
    private func copy(_ value: String, secret: Bool) {
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        if secret { options[.expirationDate] = Date().addingTimeInterval(120) }
        UIPasteboard.general.setItems([[UTType.plainText.identifier: value]], options: options)
        store.infoMessage = AppText.text("已拷贝")
    }
}

/// One file or folder inside a package.
struct PackageItem: Identifiable, Hashable, Sendable {
    var path: String
    var name: String
    var isFolder: Bool
    var size: UInt64
    var compressedSize: UInt64
    var modified: Date?
    var id: String { path }
}

enum PackageContents {
    /// Everything in the archive, as paths without a trailing slash.
    static func items(_ file: URL) throws -> [PackageItem] {
        let archive = try Archive(url: file, accessMode: .read)
        var items: [PackageItem] = []
        var fileIndices: [String: Int] = [:]
        var folders = Set<String>()
        for entry in archive {
            let path = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
            guard !path.isEmpty, PackageService.isSafeArchivePath(path) else { continue }
            // Folders are often implied by their files rather than stored.
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, folders.insert(parent).inserted { parent = (parent as NSString).deletingLastPathComponent }
            // Some IPA ZIP entries carry incorrect directory attributes for image/icon files.
            // A trailing slash is the strongest directory marker; known image formats must remain files.
            let imageExtensions: Set<String> = [
                "png", "jpg", "jpeg", "gif", "heic", "heif", "webp",
                "bmp", "tif", "tiff", "icns", "ico", "svg"
            ]
            let pathExtension = (path as NSString).pathExtension.lowercased()
            let isDirectory = entry.path.hasSuffix("/") ||
                (entry.type == .directory && !imageExtensions.contains(pathExtension))
            if isDirectory { folders.insert(path); continue }
            let item = PackageItem(path: path, name: (path as NSString).lastPathComponent, isFolder: false,
                                   size: entry.uncompressedSize, compressedSize: entry.compressedSize,
                                   modified: entry.fileAttributes[.modificationDate] as? Date)
            if let existing = fileIndices[path] {
                items[existing] = item
            } else {
                fileIndices[path] = items.count
                items.append(item)
            }
        }
        folders.subtract(fileIndices.keys)
        items += folders.map { PackageItem(path: $0, name: ($0 as NSString).lastPathComponent, isFolder: true, size: 0, compressedSize: 0) }
        return items
    }
    /// The direct children of `folder` ("" for the top level), folders first.
    static func children(of folder: String, in items: [PackageItem]) -> [PackageItem] {
        items.filter { ($0.path as NSString).deletingLastPathComponent == folder }
            .sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// Copies one file out of the package into a temporary folder.
    static func extract(_ path: String, from file: URL) throws -> URL {
        let archive = try Archive(url: file, accessMode: .read)
        guard PackageService.isSafeArchivePath(path), let entry = archive[path], entry.type == .file else {
            throw ToolError.message(AppText.text("找不到这个文件"))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PackageContents", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(PackageService.safeName((path as NSString).lastPathComponent))
        let checksum = try archive.extract(entry, to: destination)
        guard checksum == entry.checksum else {
            try? FileManager.default.removeItem(at: folder)
            throw ToolError.message(AppText.text("安装包已损坏，请重新下载"))
        }
        return destination
    }
    /// Creates an isolated working copy. The original IPA is never modified.
    static func makeWorkingCopy(_ file: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PackageContents", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("Edited-" + safeIPAName(file.lastPathComponent))
        do { try FileManager.default.copyItem(at: file, to: destination) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
        return destination
    }

    private static func safeIPAName(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let safe = PackageService.safeName(base)
        return safe + ".ipa"
    }

    /// Replaces or adds one archive entry in the working IPA.
    static func write(_ data: Data, to path: String, in file: URL) throws {
        guard PackageService.isSafeArchivePath(path), !path.hasSuffix("/") else {
            throw ToolError.message(AppText.text("文件路径无效"))
        }
        let archive = try Archive(url: file, accessMode: .update)
        if let existing = archive[path] { try archive.remove(existing) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("PackageEntry-" + UUID().uuidString, isDirectory: true)
        let source = scratch.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try data.write(to: source, options: .atomic)
        try archive.addEntry(with: path, relativeTo: scratch, compressionMethod: .deflate)
    }

    static func createFolder(_ path: String, in file: URL) throws {
        guard PackageService.isSafeArchivePath(path), !path.hasSuffix("/") else {
            throw ToolError.message(AppText.text("文件夹名称无效"))
        }
        let archive = try Archive(url: file, accessMode: .update)
        guard archive[path + "/"] == nil,
              !archive.contains(where: { $0.path == path || $0.path.hasPrefix(path + "/") }) else {
            throw ToolError.message(AppText.text("同名文件或文件夹已存在"))
        }
        try archive.addEntry(with: path + "/", type: .directory, uncompressedSize: Int64(0)) { _, _ in Data() }
    }

    static func remove(_ path: String, from file: URL) throws {
        guard PackageService.isSafeArchivePath(path) else { throw ToolError.message(AppText.text("文件路径无效")) }
        let archive = try Archive(url: file, accessMode: .update)
        let prefix = path.hasSuffix("/") ? path : path + "/"
        let targets = archive.filter { $0.path == path || $0.path.hasPrefix(prefix) }
        guard !targets.isEmpty else { throw ToolError.message(AppText.text("找不到这个文件")) }
        for entry in targets { try archive.remove(entry) }
    }

    static func rename(_ path: String, to newPath: String, in file: URL) throws {
        guard PackageService.isSafeArchivePath(path), PackageService.isSafeArchivePath(newPath),
              !newPath.hasSuffix("/") else { throw ToolError.message(AppText.text("文件名无效")) }
        let archive = try Archive(url: file, accessMode: .update)
        guard let entry = archive[path], entry.type == .file else { throw ToolError.message(AppText.text("找不到这个文件")) }
        guard archive[newPath] == nil else { throw ToolError.message(AppText.text("目标文件已存在")) }
        var data = Data()
        let checksum = try archive.extract(entry, consumer: { data.append($0) })
        guard checksum == entry.checksum else { throw ToolError.message(AppText.text("文件校验失败")) }
        try archive.remove(entry)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("PackageEntry-" + UUID().uuidString, isDirectory: true)
        let source = scratch.appendingPathComponent(newPath)
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try data.write(to: source, options: .atomic)
        try archive.addEntry(with: newPath, relativeTo: scratch, compressionMethod: .deflate)
    }

    static func renameFolder(_ path: String, to newPath: String, in file: URL) throws {
        guard PackageService.isSafeArchivePath(path), PackageService.isSafeArchivePath(newPath),
              !newPath.hasSuffix("/"), !newPath.hasPrefix(path + "/") else {
            throw ToolError.message(AppText.text("文件夹名称无效"))
        }
        let archive = try Archive(url: file, accessMode: .update)
        let oldPrefix = path + "/"
        let newPrefix = newPath + "/"
        let targets = archive.filter { $0.path == path || $0.path == oldPrefix || $0.path.hasPrefix(oldPrefix) }
        guard !targets.isEmpty else { throw ToolError.message(AppText.text("找不到这个文件夹")) }
        guard !archive.contains(where: { $0.path == newPath || $0.path.hasPrefix(newPrefix) }) else {
            throw ToolError.message(AppText.text("目标文件夹已存在"))
        }
        for entry in targets {
            let suffix = entry.path == path || entry.path == oldPrefix ? "" : String(entry.path.dropFirst(oldPrefix.count))
            let destination = suffix.isEmpty ? newPrefix : newPrefix + suffix
            if entry.type == .directory {
                try archive.remove(entry)
                try archive.addEntry(with: destination, type: .directory, uncompressedSize: Int64(0)) { _, _ in Data() }
            } else {
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("PackageEntry-" + UUID().uuidString, isDirectory: true)
                let source = scratch.appendingPathComponent(destination)
                try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: scratch) }
                let checksum = try archive.extract(entry, to: source)
                guard checksum == entry.checksum else { throw ToolError.message(AppText.text("文件校验失败")) }
                try archive.remove(entry)
                try archive.addEntry(with: destination, relativeTo: scratch, compressionMethod: .deflate)
            }
        }
    }

    /// Copy a file or complete folder tree to another path in the same working IPA.
    static func copy(_ path: String, to destination: String, in file: URL) throws {
        guard PackageService.isSafeArchivePath(path), PackageService.isSafeArchivePath(destination),
              path != destination, !destination.hasPrefix(path + "/") else {
            throw ToolError.message(AppText.text("复制路径无效"))
        }
        let archive = try Archive(url: file, accessMode: .update)
        let isFolder = archive[path + "/"] != nil || archive.contains(where: { $0.path.hasPrefix(path + "/") })
        let sourcePrefix = isFolder ? path + "/" : path
        let targets = archive.filter { $0.path == path || $0.path == sourcePrefix || (isFolder && $0.path.hasPrefix(sourcePrefix)) }
        guard !targets.isEmpty else { throw ToolError.message(AppText.text("找不到要复制的项目")) }
        let destinationPrefix = isFolder ? destination + "/" : destination
        guard !archive.contains(where: { $0.path == destination || $0.path == destinationPrefix || $0.path.hasPrefix(destinationPrefix) }) else {
            throw ToolError.message(AppText.text("目标位置已存在同名项目"))
        }
        for entry in targets {
            let suffix = isFolder ? String(entry.path.dropFirst(sourcePrefix.count)) : ""
            let targetPath = isFolder ? destinationPrefix + suffix : destination
            if entry.type == .directory {
                try archive.addEntry(with: targetPath.hasSuffix("/") ? targetPath : targetPath + "/", type: .directory, uncompressedSize: Int64(0)) { _, _ in Data() }
            } else {
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("PackageCopy-" + UUID().uuidString, isDirectory: true)
                let sourceURL = scratch.appendingPathComponent(targetPath)
                try FileManager.default.createDirectory(at: sourceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: scratch) }
                let checksum = try archive.extract(entry, to: sourceURL)
                guard checksum == entry.checksum else { throw ToolError.message(AppText.text("文件校验失败")) }
                try archive.addEntry(with: targetPath, relativeTo: scratch, compressionMethod: .deflate)
            }
        }
    }

    /// Move is deliberately implemented as copy-then-remove so a failed copy
    /// never destroys the original entry in the working archive.
    static func move(_ path: String, to destination: String, in file: URL) throws {
        guard PackageService.isSafeArchivePath(path), PackageService.isSafeArchivePath(destination) else {
            throw ToolError.message(AppText.text("移动路径无效"))
        }
        try copy(path, to: destination, in: file)
        do { try remove(path, from: file) }
        catch {
            // Best-effort rollback of the copied destination.
            try? remove(destination, from: file)
            throw error
        }
    }

    /// Reads image bytes directly from the IPA archive for list thumbnails.
    static func imageData(_ path: String, from file: URL) throws -> Data {
        let archive = try Archive(url: file, accessMode: .read)
        guard PackageService.isSafeArchivePath(path),
              let entry = archive[path], entry.type != .directory,
              entry.uncompressedSize <= 20 * 1024 * 1024 else {
            throw ToolError.message(AppText.text("图片文件不存在或过大"))
        }
        var data = Data()
        let checksum = try archive.extract(entry, consumer: { data.append($0) })
        guard checksum == entry.checksum else {
            throw ToolError.message(AppText.text("图片文件校验失败"))
        }
        return data
    }

    static func textForEditing(_ path: String, from file: URL) throws -> String {
        let archive = try Archive(url: file, accessMode: .read)
        guard PackageService.isSafeArchivePath(path), let entry = archive[path], entry.type == .file,
              entry.uncompressedSize <= 2 * 1024 * 1024 else {
            throw ToolError.message(AppText.text("文件不存在或超过 2 MB，无法直接编辑"))
        }
        var data = Data()
        let checksum = try archive.extract(entry, consumer: { data.append($0) })
        guard checksum == entry.checksum else { throw ToolError.message(AppText.text("文件校验失败")) }
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
           let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
           let text = String(data: xml, encoding: .utf8) { return text }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw ToolError.message(AppText.text("该文件不是可编辑的文本格式"))
        }
        return text
    }

}

/// Shows the real image instead of a generic file-type symbol in the IPA list.
private struct PackageImageThumbnail: View {
    let file: URL
    let path: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .resizable()
                    .scaledToFit()
                    .padding(6)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 34, height: 34)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: path) {
            let source = file
            let imagePath = path
            image = await Task.detached(priority: .utility) {
                guard let data = try? PackageContents.imageData(imagePath, from: source),
                      let decoded = UIImage(data: data) else { return nil }
                let size = CGSize(width: 100, height: 100)
                return await decoded.byPreparingThumbnail(ofSize: size) ?? decoded
            }.value
        }
    }
}

/// Browse, edit and export files inside a working copy of an IPA.
struct PackageContentsView: View {
    let file: URL
    var folder = ""
    var preloaded: [PackageItem]?
    var isWorkingCopy = false
    @State private var workingFile: URL?
    @State private var items: [PackageItem]?
    @State private var failure: String?
    @State private var query = ""
    @State private var newFileName = ""
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    @State private var showingImporter = false
    @State private var sharing: SharedFile?
    private var activeFile: URL { workingFile ?? file }
    private var title: String { folder.isEmpty ? AppText.text("修改APP包内文件") : (folder as NSString).lastPathComponent }

    var body: some View {
        let all = items ?? preloaded
        List {
            if let failure {
                Section { InlineIssue(message: failure) }
            } else if let all {
                Section {
                    ForEach(visibleItems) { item in
                        packageRow(item, all: all)
                    }
                } header: {
                    Text(query.isEmpty ? "\(visibleItems.count) 项" : "找到 \(visibleItems.count) 个文件")
                }
            } else {
                Section { HStack { ProgressView(); Text("正在读取…").foregroundStyle(.secondary) } }
            }
        }
        .toolPage()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索文件名")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button("添加文件", systemImage: "doc.badge.plus") { showingImporter = true }
                    Button("新建文件夹", systemImage: "folder.badge.plus") { showingNewFolder = true }
                    Button("导出修改后的 IPA", systemImage: "square.and.arrow.up") {
                        sharing = SharedFile(url: activeFile)
                    }.disabled(workingFile == nil)
                    Divider()
                    Button(selectionMode ? "退出多选" : "多选项目", systemImage: selectionMode ? "checkmark.circle" : "checklist") {
                        selectionMode.toggle()
                        if !selectionMode { selectedPaths.removeAll() }
                    }
                    if selectionMode {
                        Button("全选当前目录", systemImage: "checkmark.circle.fill") {
                            selectedPaths = Set(PackageContents.children(of: folder, in: all ?? []).map(\.path))
                        }
                        Button("批量复制到…", systemImage: "doc.on.doc") {
                            batchOperation = .copy; batchDestination = folder; showingBatchDestination = true
                        }.disabled(selectedPaths.isEmpty)
                        Button("批量移动到…", systemImage: "folder") {
                            batchOperation = .move; batchDestination = folder; showingBatchDestination = true
                        }.disabled(selectedPaths.isEmpty)
                        Button("批量删除", systemImage: "trash", role: .destructive) {
                            deleteTarget = nil; showingBatchDelete = true
                        }.disabled(selectedPaths.isEmpty)
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            importFiles(result)
        }
        .alert("新建文件夹", isPresented: $showingNewFolder) {
            TextField("文件夹名称", text: $newFolderName)
            Button("创建") { createFolder() }
            Button("取消", role: .cancel) {}
        }
        .alert("重命名文件", isPresented: $showingRename) {
            TextField("文件名", text: $newFileName)
            Button("保存") { performRename() }
            Button("取消", role: .cancel) {}
        } message: { Text("修改只会写入当前工作副本。") }
        .alert("删除文件？", isPresented: $showingDelete) {
            Button("删除", role: .destructive) { performDelete() }
            Button("取消", role: .cancel) {}
        } message: { Text("原始 IPA 不会被修改。") }
        .alert("批量操作目标文件夹", isPresented: $showingBatchDestination) {
            TextField("目标路径（留空表示 IPA 根目录）", text: $batchDestination)
            Button("执行") { performBatchTransfer() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("输入 IPA 内目标文件夹路径，例如 Payload/App.app。不存在的文件夹不会自动创建。")
        }
        .alert("批量删除所选项目？", isPresented: $showingBatchDelete) {
            Button("删除 \(selectedPaths.count) 项", role: .destructive) { performBatchDelete() }
            Button("取消", role: .cancel) {}
        } message: { Text("删除只作用于当前工作副本。") }
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        .task {
            guard items == nil else { return }
            do {
                if isWorkingCopy { workingFile = file }
                else { workingFile = try PackageContents.makeWorkingCopy(file) }
                let url = activeFile
                items = try await Task.detached(priority: .userInitiated) { try PackageContents.items(url) }.value
            } catch { failure = AppText.text("无法读取安装包内容：") + error.localizedDescription }
        }
    }

    private var visibleItems: [PackageItem] {
        guard let all = items ?? preloaded else { return [] }
        if query.isEmpty { return PackageContents.children(of: folder, in: all) }
        return all
            .filter { !$0.isFolder && $0.path.hasPrefix(folder) && $0.name.localizedCaseInsensitiveContains(query) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    @ViewBuilder
    private func packageRow(_ item: PackageItem, all: [PackageItem]) -> some View {
        if item.isFolder {
            NavigationLink {
                PackageContentsView(file: activeFile, folder: item.path, preloaded: all, isWorkingCopy: true)
            } label: {
                HStack {
                    if selectionMode {
                        Image(systemName: selectedPaths.contains(item.path) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selectedPaths.contains(item.path) ? Color.accentColor : Color.secondary)
                    }
                    Label(item.name, systemImage: "folder").lineLimit(1)
                }
            }
            .simultaneousGesture(TapGesture().onEnded {
                if selectionMode { toggleSelection(item) }
            })
            .contextMenu {
                Button(selectedPaths.contains(item.path) ? "取消选择" : "选择", systemImage: "checkmark.circle") { toggleSelection(item) }
                Button("复制文件夹到当前目录", systemImage: "doc.on.doc") { copyItem(item) }
                Button("移动文件夹到…", systemImage: "folder") { prepareMove(item) }
                Button("重命名文件夹", systemImage: "pencil") {
                    newFileName = item.name
                    renameTarget = item
                    showingRename = true
                }
                Button("删除文件夹", systemImage: "trash", role: .destructive) {
                    deleteTarget = item
                    showingDelete = true
                }
            }
        } else {
            NavigationLink {
                PackageFileView(file: activeFile, item: item, onChanged: { reloadItems() })
            } label: {
                HStack {
                    if selectionMode {
                        Image(systemName: selectedPaths.contains(item.path) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selectedPaths.contains(item.path) ? Color.accentColor : Color.secondary)
                    }
                    if Self.isImage(item.name) {
                        PackageImageThumbnail(file: activeFile, path: item.path)
                        Text(item.name).lineLimit(1)
                    } else {
                        Label(item.name, systemImage: Self.symbol(item.name)).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(Int64(clamping: item.size).byteLabel)
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .simultaneousGesture(TapGesture().onEnded {
                if selectionMode { toggleSelection(item) }
            })
            .contextMenu {
                Button(selectedPaths.contains(item.path) ? "取消选择" : "选择", systemImage: "checkmark.circle") { toggleSelection(item) }
                Button("复制文件到当前目录", systemImage: "doc.on.doc") { copyItem(item) }
                Button("移动文件到…", systemImage: "folder") { prepareMove(item) }
                Button("重命名", systemImage: "pencil") {
                    newFileName = item.name
                    renameTarget = item
                    showingRename = true
                }
                Button("删除文件", systemImage: "trash", role: .destructive) {
                    deleteTarget = item
                    showingDelete = true
                }
            }
        }
    }

    @State private var renameTarget: PackageItem?
    @State private var deleteTarget: PackageItem?
    @State private var showingRename = false
    @State private var showingDelete = false
    @State private var showingBatchDelete = false
    @State private var selectedPaths = Set<String>()
    @State private var selectionMode = false
    @State private var showingBatchDestination = false
    @State private var batchDestination = ""
    @State private var batchOperation: BatchOperation = .copy
    private enum BatchOperation { case copy, move }

    private func toggleSelection(_ item: PackageItem) {
        if selectedPaths.contains(item.path) { selectedPaths.remove(item.path) }
        else { selectedPaths.insert(item.path) }
    }

    private func copyItem(_ item: PackageItem) {
        let parent = (item.path as NSString).deletingLastPathComponent
        let base = (item.path as NSString).lastPathComponent
        let destination = (parent.isEmpty ? "" : parent + "/") + base + " copy"
        do { try PackageContents.copy(item.path, to: destination, in: activeFile); reloadItems() }
        catch { failure = error.localizedDescription }
    }

    private func prepareMove(_ item: PackageItem) {
        selectedPaths = [item.path]
        batchOperation = .move
        batchDestination = ""
        showingBatchDestination = true
    }

    private func performBatchDelete() {
        do {
            for path in selectedPaths.sorted(by: { $0.count > $1.count }) {
                try PackageContents.remove(path, from: activeFile)
            }
            selectedPaths.removeAll()
            selectionMode = false
            reloadItems()
        } catch { failure = error.localizedDescription }
    }

    private func performBatchTransfer() {
        let destinationFolder = batchDestination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard destinationFolder.isEmpty || PackageService.isSafeArchivePath(destinationFolder) else {
            failure = AppText.text("目标文件夹路径无效"); return
        }
        do {
            for path in selectedPaths.sorted() {
                let name = (path as NSString).lastPathComponent
                let destination = destinationFolder.isEmpty ? name : destinationFolder + "/" + name
                if batchOperation == .copy { try PackageContents.copy(path, to: destination, in: activeFile) }
                else { try PackageContents.move(path, to: destination, in: activeFile) }
            }
            selectedPaths.removeAll()
            selectionMode = false
            reloadItems()
        } catch { failure = error.localizedDescription }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        do {
            for source in try result.get() {
                let accessed = source.startAccessingSecurityScopedResource()
                defer { if accessed { source.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: source)
                let destination = folder.isEmpty ? source.lastPathComponent : folder + "/" + source.lastPathComponent
                try PackageContents.write(data, to: destination, in: activeFile)
            }
            reloadItems()
        } catch { failure = error.localizedDescription }
    }

    private func createFolder() {
        let clean = PackageService.safeName(newFolderName)
        let path = folder.isEmpty ? clean : folder + "/" + clean
        do { try PackageContents.createFolder(path, in: activeFile); newFolderName = ""; reloadItems() }
        catch { failure = error.localizedDescription }
    }

    private func performRename() {
        guard let item = renameTarget else { return }
        let clean = PackageService.safeName(newFileName)
        let parent = (item.path as NSString).deletingLastPathComponent
        let destination = parent.isEmpty ? clean : parent + "/" + clean
        do {
            if item.isFolder { try PackageContents.renameFolder(item.path, to: destination, in: activeFile) }
            else { try PackageContents.rename(item.path, to: destination, in: activeFile) }
            reloadItems()
        } catch { failure = error.localizedDescription }
    }

    private func performDelete() {
        guard let item = deleteTarget else { return }
        do { try PackageContents.remove(item.path, from: activeFile); reloadItems() }
        catch { failure = error.localizedDescription }
    }

    private func reloadItems() {
        do { items = try PackageContents.items(activeFile); failure = nil }
        catch { failure = error.localizedDescription }
    }

    static func isImage(_ name: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff"]
            .contains((name as NSString).pathExtension.lowercased())
    }

    static func symbol(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "pdf": return "photo"
        case "plist", "json", "xml", "strings", "txt", "md", "entitlements": return "doc.text"
        case "car": return "paintpalette"
        case "dylib", "framework", "": return "gearshape"
        default: return "doc"
        }
    }
}

/// File details, text editor, replacement and extraction.
private struct PackageFileView: View {
    let file: URL
    let item: PackageItem
    var onChanged: (() -> Void)? = nil
    @State private var extracted: URL?
    @State private var text: String?
    @State private var image: UIImage?
    @State private var busy = false
    @State private var failure: String?
    @State private var sharing: SharedFile?
    @State private var editingText = false
    @State private var draftText = ""
    @State private var replacing = false
    private var kind: String { (item.name as NSString).pathExtension.lowercased() }
    private var previewsText: Bool { ["plist", "json", "xml", "strings", "txt", "md", "entitlements"].contains(kind) && item.size <= 2 * 1024 * 1024 }
    private var previewsImage: Bool { ["png", "jpg", "jpeg", "gif", "heic"].contains(kind) && item.size <= 20 * 1024 * 1024 }

    var body: some View {
        Form {
            Section {
                LabeledContent("路径") { Text(item.path).font(.footnote.monospaced()).textSelection(.enabled) }
                LabeledContent("大小", value: Int64(clamping: item.size).byteLabel)
                LabeledContent("压缩后", value: Int64(clamping: item.compressedSize).byteLabel)
                if let modified = item.modified { LabeledContent("修改时间", value: modified.formatted(date: .abbreviated, time: .shortened)) }
            }
            if let image {
                Section("预览") { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 280).frame(maxWidth: .infinity) }
            } else if let text {
                Section("预览") { Text(text).font(.caption.monospaced()).textSelection(.enabled).lineLimit(30) }
            }
            if let failure { Section { InlineIssue(message: failure) } }
            Section {
                if previewsText {
                    Button("编辑文本内容", systemImage: "pencil") { openTextEditor() }.disabled(busy)
                }
                Button("替换文件", systemImage: "arrow.triangle.2.circlepath") { replacing = true }.disabled(busy)
                Button("删除文件", systemImage: "trash", role: .destructive) {
                    do { try PackageContents.remove(item.path, from: file); failure = "文件已从工作副本删除。"; onChanged?() }
                    catch { failure = error.localizedDescription }
                }.disabled(busy)
                Button("导出修改后的 IPA", systemImage: "square.and.arrow.up") { sharing = SharedFile(url: file) }
            } header: {
                Text("编辑")
            } footer: {
                Text("所有修改只写入当前 IPA 的临时工作副本，原始安装包保持不变。导出修改后的 IPA 后，再进行签名或安装。")
            }
            Section {
                Button {
                    Task { if let url = await extract() { sharing = SharedFile(url: url) } }
                } label: {
                    HStack { Label("提取并分享此文件", systemImage: "square.and.arrow.up"); if busy { Spacer(); ProgressView() } }
                }.disabled(busy)
            }
        }
        .toolPage().navigationTitle(item.name).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editingText) {
            NavigationStack {
                TextEditor(text: $draftText)
                    .font(.system(.body, design: .monospaced))
                    .navigationTitle("编辑 \(item.name)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { editingText = false } }
                        ToolbarItem(placement: .confirmationAction) { Button("保存") { saveText() } }
                    }
            }
        }
        .fileImporter(isPresented: $replacing, allowedContentTypes: [.item]) { result in
            do {
                let source = try result.get()
                let accessed = source.startAccessingSecurityScopedResource()
                defer { if accessed { source.stopAccessingSecurityScopedResource() } }
                try PackageContents.write(Data(contentsOf: source), to: item.path, in: file)
                failure = "文件已替换到工作副本。"
                onChanged?()
                extracted = nil
            } catch { failure = error.localizedDescription }
        }
        .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
        .task {
            guard previewsText || previewsImage, let url = await extract() else { return }
            let wantsImage = previewsImage
            let preview = await Task.detached(priority: .userInitiated) { () -> (UIImage?, String?) in
                guard let data = try? Data(contentsOf: url) else { return (nil, nil) }
                if wantsImage {
                    guard let full = UIImage(data: data) else { return (nil, nil) }
                    let scale = min(1, 1200 / max(full.size.width, full.size.height, 1))
                    let size = CGSize(width: full.size.width * scale, height: full.size.height * scale)
                    return (await full.byPreparingThumbnail(ofSize: size) ?? full, nil)
                }
                return (nil, Self.shortened(Self.readable(data) ?? ""))
            }.value
            image = preview.0; text = preview.1
        }
    }

    private func openTextEditor() {
        do { draftText = try PackageContents.textForEditing(item.path, from: file); editingText = true }
        catch { failure = error.localizedDescription }
    }

    private func saveText() {
        do {
            try PackageContents.write(Data(draftText.utf8), to: item.path, in: file)
            text = Self.shortened(draftText)
            editingText = false
            extracted = nil
            failure = "已保存到当前 IPA 工作副本。"
            onChanged?()
        } catch { failure = error.localizedDescription }
    }

    private func extract() async -> URL? {
        if let extracted { return extracted }
        busy = true; defer { busy = false }
        let (source, path) = (file, item.path)
        do {
            let url = try await Task.detached(priority: .userInitiated) { try PackageContents.extract(path, from: source) }.value
            extracted = url
            return url
        } catch { failure = error.localizedDescription; return nil }
    }

    nonisolated static func shortened(_ text: String) -> String {
        let limit = 20_000
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + AppText.text("\n\n…（仅显示前 \(limit) 个字符）")
    }
    nonisolated static func readable(_ data: Data) -> String? {
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
           let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            return String(data: xml, encoding: .utf8)
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
    }
}