import AppKit
import CoreTransferable
import UniformTypeIdentifiers

extension UTType {
    /// 应用内部拖拽用的私有类型（在 Info.plist 里声明）
    static let draggedFiles = UTType(exportedAs: "local.mcode.macfileexplorer.dragged-files")
}

/// 拖拽时携带的内容。同时提供两种格式：
///
/// 1. 私有格式（应用内部用）：带上被拖动的所有项目的原始路径。
/// 2. 标准的“文件地址”格式（public.file-url）：访达 / 桌面认识它，所以可以拖出去；
///    从访达 / 桌面拖进来的文件也是这种格式，所以可以拖进来。
///
/// 文件地址直接按原始数据读写，不走系统的“文件传输”流程——那个流程可能先把文件
/// 复制到临时目录再交出副本的地址，移动的就不是原文件了。
struct DraggedFiles: Codable, Transferable {
    /// 被拖动的所有项目（多选时是整个选择）
    var paths: [String]
    /// 鼠标按住的那一项；拖到访达时交出的是它
    var primary: String

    static var transferRepresentation: some TransferRepresentation {
        // 顺序很重要：访达会取排在最前面的那种内容来生成文件。
        // 所以文件本身必须排第一；私有清单排后面，只在应用内部拖放时被读取。
        // （实测清单排第一时，拖到桌面得到的是一个名字正确、内容却是清单文本的文件。）
        FileRepresentation(exportedContentType: .data) { payload in
            SentTransferredFile(URL(fileURLWithPath: payload.primary), allowAccessingOriginalFile: true)
        }
        .exportingCondition { !$0.primaryIsDirectory }
        .suggestedFileName { ($0.primary as NSString).lastPathComponent }
        FileRepresentation(exportedContentType: .folder) { payload in
            SentTransferredFile(URL(fileURLWithPath: payload.primary), allowAccessingOriginalFile: true)
        }
        .exportingCondition { $0.primaryIsDirectory }
        .suggestedFileName { ($0.primary as NSString).lastPathComponent }
        CodableRepresentation(contentType: .draggedFiles)
            .visibility(.ownProcess)
        // 拖进来：直接读 public.file-url 的原始数据
        DataRepresentation(importedContentType: .fileURL) { data in
            guard let url = FileURLData.resolve(data) else { throw CocoaError(.fileReadUnknown) }
            return DraggedFiles(paths: [url.path], primary: url.path)
        }
    }
}

extension DraggedFiles {
    var primaryIsDirectory: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: primary, isDirectory: &isDir) && isDir.boolValue
    }
}

enum FileURLData {
    /// 把剪贴板 / 拖拽里的 public.file-url 数据还原成普通的文件路径。
    /// 访达给的可能是 file:///.file/id=… 这种“文件引用”地址，需要转换成真实路径。
    static func resolve(_ data: Data) -> URL? {
        guard let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL else { return nil }
        return ((url as NSURL).filePathURL ?? url).standardizedFileURL
    }

    /// 从拖放的 NSItemProvider 里读出文件地址
    static func load(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, let url = resolve(data) { urls.append(url) }
        }
        return urls
    }
}
