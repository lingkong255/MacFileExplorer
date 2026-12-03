import AppKit
import SwiftUI

/// 快捷访问：用户固定到侧边栏的文件和文件夹。保存在 UserDefaults，所有窗口共用。
@MainActor
@Observable
final class QuickAccessStore {
    static let shared = QuickAccessStore()
    private static let defaultsKey = "quickAccessPaths"

    private(set) var paths: [String] {
        didSet { UserDefaults.standard.set(paths, forKey: Self.defaultsKey) }
    }

    private init() {
        paths = UserDefaults.standard.stringArray(forKey: Self.defaultsKey) ?? []
    }

    func contains(_ path: String) -> Bool { paths.contains(path) }

    func add(_ newPaths: [String]) {
        let fresh = newPaths.filter { !paths.contains($0) }
        if !fresh.isEmpty { paths.append(contentsOf: fresh) }
    }

    func remove(_ removed: [String]) {
        paths.removeAll(where: removed.contains)
    }

    /// 项目被移动后，让快捷访问跟着指向新位置
    func replace(_ old: String, with new: String) {
        guard let index = paths.firstIndex(of: old) else { return }
        if paths.contains(new) { paths.remove(at: index) } else { paths[index] = new }
    }

    func move(from source: IndexSet, to destination: Int) {
        paths.move(fromOffsets: source, toOffset: destination)
    }
}

/// 侧边栏里的一行快捷访问
struct QuickAccessRow: View {
    let path: String

    var body: some View {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        let isFolder = isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: path)
        Label((path as NSString).lastPathComponent,
              systemImage: !exists ? "questionmark.folder" : isFolder ? "folder" : "doc")
            .opacity(exists ? 1 : 0.45)
            .help(exists ? path : "\(path)（已不存在）")
    }
}
