import CoreTransferable
import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// 应用内部拖拽用的私有类型（在 Info.plist 里声明）
    static let draggedFiles = UTType(exportedAs: "local.mcode.macfileexplorer.dragged-files")
}

/// 拖拽时携带的内容：被拖动项目的原始路径。
///
/// 不直接用 URL 做拖拽内容：系统在接收文件 URL 时可能先把文件复制到临时目录，
/// 再把“临时副本”的地址交给接收方，这样移动的就不是原文件了。
/// 自己带上原始路径，接收时拿到的一定是原文件的位置。
struct DraggedFiles: Codable, Transferable {
    var paths: [String]

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .draggedFiles)
    }
}
