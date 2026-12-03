import AppKit

/// 目录中的一个条目。id 使用标准化后的路径，方便与选择、重命名状态对应。
struct FileItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let isDirectory: Bool   // 普通文件夹（.app 等包不算）
    let isPackage: Bool
    let isHidden: Bool      // 以 . 开头，或设置了 UF_HIDDEN 标志（如 ~/Library）
    let size: Int64         // 文件夹为 -1
    let modified: Date
    let kind: String

    var id: String { url.path }

    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey,
    ]

    init?(url: URL) {
        let url = url.standardizedFileURL
        guard let v = try? url.resourceValues(forKeys: Set(Self.resourceKeys)) else { return nil }
        self.url = url
        name = url.lastPathComponent
        isPackage = v.isPackage ?? false
        isDirectory = (v.isDirectory ?? false) && !isPackage
        isHidden = v.isHidden ?? name.hasPrefix(".")
        size = isDirectory ? -1 : Int64(v.fileSize ?? 0)
        modified = v.contentModificationDate ?? .distantPast
        kind = v.localizedTypeDescription ?? ""
    }
}

/// 图标缓存：普通文件按扩展名缓存，文件夹/包按路径缓存（它们可能有自定义图标）。
@MainActor
final class IconCache {
    static let shared = IconCache()
    private var cache: [String: NSImage] = [:]

    func icon(for item: FileItem) -> NSImage {
        let key = (item.isDirectory || item.isPackage) ? item.id : "ext:" + item.url.pathExtension.lowercased()
        if let image = cache[key] { return image }
        let image = NSWorkspace.shared.icon(forFile: item.url.path)
        cache[key] = image
        return image
    }
}

/// 监听目录内容变化（新增、删除、重命名），外部改动时自动刷新列表。
final class DirectoryWatcher {
    private let source: DispatchSourceFileSystemObject

    init?(url: URL, onChange: @escaping () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link], queue: .main)
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }
}
