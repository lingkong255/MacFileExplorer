import AppKit

/// 文件的拷贝 / 粘贴走系统剪贴板，所以和访达互通：
/// 在访达里拷贝的文件可以在这里粘贴，反过来也一样。
///
/// 和访达一样没有“剪切文件”：要移动就先拷贝（⌘C），再到目标位置“移到这里”（⌥⌘V）。
@MainActor
enum FileClipboard {
    /// 剪贴板里的文件
    static var fileURLs: [URL] {
        let objects = NSPasteboard.general.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL] ?? []).map(\.standardizedFileURL)
    }

    static func write(_ urls: [URL]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    static func clear() {
        NSPasteboard.general.clearContents()
    }
}
