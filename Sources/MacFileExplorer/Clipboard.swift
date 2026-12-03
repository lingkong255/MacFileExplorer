import AppKit
import Observation

/// 记录“剪切”状态。系统剪贴板本身只有“拷贝文件”的概念（访达也没有剪切），
/// 所以剪切 = 把文件放上剪贴板 + 在这里记下“这批是剪切的”，粘贴时据此决定移动还是复制。
@MainActor
@Observable
final class FileClipboard {
    static let shared = FileClipboard()
    private init() {}

    private var cutPaths = Set<String>()
    /// 记下剪切时剪贴板的版本号；之后剪贴板被别的内容覆盖，剪切状态就自动失效
    private var cutChangeCount = -1

    var hasPendingCut: Bool {
        !cutPaths.isEmpty && cutChangeCount == NSPasteboard.general.changeCount
    }

    func isCut(_ path: String) -> Bool { cutPaths.contains(path) && hasPendingCut }

    /// 剪贴板里的文件（可以来自本应用，也可以是在访达里拷贝的）
    var fileURLs: [URL] {
        let objects = NSPasteboard.general.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL] ?? []).map(\.standardizedFileURL)
    }

    func write(_ urls: [URL], cut: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
        cutPaths = cut ? Set(urls.map(\.path)) : []
        cutChangeCount = cut ? pasteboard.changeCount : -1
    }

    func clearCut() {
        cutPaths = []
        cutChangeCount = -1
    }
}
