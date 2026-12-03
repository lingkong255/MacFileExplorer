import AppKit
import UniformTypeIdentifiers

/// 让列表视图里的文件能拖到访达 / 桌面。
///
/// SwiftUI 的 Table 底层是一个 AppKit 表格控件，拖到应用外有两个障碍：
/// 1. 它对“拖到应用外允许什么操作”的回答是“都不允许”，所以图标会飞回原处；
/// 2. 它写到拖拽板上的内容里没有访达需要的文件地址（public.file-url）。
///
/// 这里给那张表格换上一个运行时生成的子类，只改两个方法：
/// - 拖到应用外时，回答“允许复制和移动”（和访达一样，由接收方决定：同盘移动、跨盘复制）；
/// - 拖拽开始时，给每个被拖的条目额外加上它的文件地址，其余内容原样保留（应用内拖放继续用原来的）。
///
/// 不替换表格的数据源——之前那样做会让 SwiftUI 的右键菜单失效。
@MainActor
enum TableDragOut {
    private static let prefix = "MFEDragOut_"
    /// 鼠标按下时记下“如果接下来开始拖动，拖的是哪些文件”（按行的先后顺序）
    private static var pendingPaths: [String] = []
    /// 鼠标按住的那一行
    private static var pendingPrimary: String?

    static func prepare(table: NSTableView, paths: [String], primary: String) {
        pendingPaths = paths
        pendingPrimary = primary
        install(on: table)
    }

    private static func install(on table: NSTableView) {
        guard let base = object_getClass(table) else { return }
        let baseName = NSStringFromClass(base)
        guard !baseName.hasPrefix(prefix), !baseName.hasPrefix("NSKVONotifying") else { return }
        let name = prefix + baseName.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()

        var subclass: AnyClass? = NSClassFromString(name)
        if subclass == nil, let created = objc_allocateClassPair(base, name, 0) {
            addMaskOverride(to: created, base: base)
            addBeginOverride(to: created, base: base)
            addMovedOverride(to: created, base: base)
            objc_registerClassPair(created)
            subclass = created
        }
        if let subclass { object_setClass(table, subclass) }
    }

    /// draggingSession(_:sourceOperationMaskFor:)
    private static func addMaskOverride(to subclass: AnyClass, base: AnyClass) {
        let selector = #selector(NSDraggingSource.draggingSession(_:sourceOperationMaskFor:))
        typealias Original = @convention(c) (AnyObject, Selector, AnyObject, Int) -> UInt
        let originalIMP = class_getMethodImplementation(base, selector)
        let block: @convention(block) (AnyObject, AnyObject, Int) -> UInt = { object, session, context in
            if context == NSDraggingContext.outsideApplication.rawValue {
                return NSDragOperation([.copy, .move]).rawValue
            }
            guard let originalIMP else { return NSDragOperation.every.rawValue }
            return unsafeBitCast(originalIMP, to: Original.self)(object, selector, session, context)
        }
        class_addMethod(subclass, selector, imp_implementationWithBlock(block), "Q@:@q")
    }

    /// beginDraggingSession(with:event:source:)
    private static func addBeginOverride(to subclass: AnyClass, base: AnyClass) {
        let selector = #selector(NSView.beginDraggingSession(with:event:source:))
        typealias Original = @convention(c) (AnyObject, Selector, NSArray, NSEvent, AnyObject) -> AnyObject
        guard let originalIMP = class_getMethodImplementation(base, selector) else { return }
        let block: @convention(block) (AnyObject, NSArray, NSEvent, AnyObject) -> AnyObject = { object, items, event, source in
            let wrapped = MainActor.assumeIsolated { addFileURLs(to: items as? [NSDraggingItem] ?? []) }
            return unsafeBitCast(originalIMP, to: Original.self)(object, selector, wrapped as NSArray, event, source)
        }
        class_addMethod(subclass, selector, imp_implementationWithBlock(block), "@@:@@@")
    }

    /// draggingSession(_:movedTo:)：拖动过程中鼠标每移动一次都会调用
    private static func addMovedOverride(to subclass: AnyClass, base: AnyClass) {
        let selector = #selector(NSDraggingSource.draggingSession(_:movedTo:))
        typealias Original = @convention(c) (AnyObject, Selector, AnyObject, NSPoint) -> Void
        // 原来的类不一定实现了这个可选方法，实现了才转发
        let originalIMP = class_getInstanceMethod(base, selector).map(method_getImplementation)
        let block: @convention(block) (AnyObject, AnyObject, NSPoint) -> Void = { object, session, point in
            MainActor.assumeIsolated { restoreFileURLsIfNeeded() }
            if let originalIMP {
                unsafeBitCast(originalIMP, to: Original.self)(object, selector, session, point)
            }
        }
        class_addMethod(subclass, selector, imp_implementationWithBlock(block), "v@:@{CGPoint=dd}")
    }

    /// 实测：拖动经过列表里其他行时，SwiftUI 会重写拖拽板，开始时补上的文件地址就没了，
    /// 之后拖到桌面会被拒收、飞回原处。所以拖动过程中持续检查，发现文件地址没了就重新写回去。
    private static func restoreFileURLsIfNeeded() {
        guard !pendingPaths.isEmpty else { return }
        let board = NSPasteboard(name: .drag)
        guard let items = board.pasteboardItems, !items.isEmpty,
              !items.allSatisfy({ $0.types.contains(.fileURL) }) else { return }

        let customType = NSPasteboard.PasteboardType(UTType.draggedFiles.identifier)
        let primary = pendingPrimary ?? pendingPaths[0]
        let payload = try? JSONEncoder().encode(DraggedFiles(paths: pendingPaths, primary: primary))
        let rewritten = pendingPaths.map { path -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
            // 私有清单放在按住的那一项上，应用内拖放继续靠它
            if path == primary, let payload { item.setData(payload, forType: customType) }
            return item
        }
        board.clearContents()
        board.writeObjects(rewritten)
    }

    private static func addFileURLs(to items: [NSDraggingItem]) -> [NSDraggingItem] {
        let paths = pendingPaths
        guard !items.isEmpty, items.count == paths.count else {
            return items
        }
        return zip(items, paths).map { item, path in
            guard let writer = item.item as? NSPasteboardWriting else { return item }
            let wrapped = NSDraggingItem(pasteboardWriter: FileURLWriter(original: writer, fileURL: URL(fileURLWithPath: path)))
            wrapped.draggingFrame = item.draggingFrame
            wrapped.imageComponentsProvider = item.imageComponentsProvider
            return wrapped
        }
    }
}

/// 在原有拖拽内容的基础上，多提供一项“文件地址”，并把它排在最前面。
final class FileURLWriter: NSObject, NSPasteboardWriting {
    private let original: NSPasteboardWriting
    private let fileURL: URL

    init(original: NSPasteboardWriting, fileURL: URL) {
        self.original = original
        self.fileURL = fileURL
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.fileURL] + original.writableTypes(for: pasteboard).filter { $0 != .fileURL }
    }

    func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .fileURL ? [] : (original.writingOptions?(forType: type, pasteboard: pasteboard) ?? [])
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .fileURL ? fileURL.absoluteString : original.pasteboardPropertyList(forType: type)
    }
}

// MARK: - 图标视图

/// 图标视图不是表格控件，拖拽由 SwiftUI 直接在某个视图上发起，没法像列表那样只改一张表格。
/// 这里在“任何视图开始拖拽”的入口上加一道处理：只要拖的是本应用的文件（内容里带着私有清单类型），
/// 就同样补上文件地址，并允许拖到应用外时移动。其他拖拽（比如侧边栏排序）原样放行。
@MainActor
enum ViewDragOut {
    private static let customType = NSPasteboard.PasteboardType(UTType.draggedFiles.identifier)
    private static var installed = false
    /// 最近一次生成的拖拽清单；从拖拽内容里读不出清单时用它兜底
    static var lastPayload: DraggedFiles?
    /// 拖拽期间留住替身，系统不一定会替我们留
    private static var sourceProxy: DragSourceProxy?

    static func install() {
        guard !installed else { return }
        installed = true
        let selector = #selector(NSView.beginDraggingSession(with:event:source:))
        guard let method = class_getInstanceMethod(NSView.self, selector) else { return }
        typealias Original = @convention(c) (AnyObject, Selector, NSArray, NSEvent, AnyObject) -> AnyObject
        let originalIMP = method_getImplementation(method)
        let block: @convention(block) (AnyObject, NSArray, NSEvent, AnyObject) -> AnyObject = { object, items, event, source in
            let (newItems, newSource) = MainActor.assumeIsolated {
                augment(view: object, items: items as? [NSDraggingItem] ?? [], source: source)
            }
            return unsafeBitCast(originalIMP, to: Original.self)(object, selector, newItems as NSArray, event, newSource)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func augment(view: AnyObject, items: [NSDraggingItem], source: AnyObject) -> ([NSDraggingItem], AnyObject) {
        // 列表视图的表格已经自己处理过了
        if NSStringFromClass(type(of: view)).hasPrefix("MFEDragOut_") { return (items, source) }
        guard items.count == 1, let first = items.first, let writer = first.item as? NSPasteboardWriting,
              !(writer is FileURLWriter) else { return (items, source) }
        let board = NSPasteboard(name: .drag)
        guard writer.writableTypes(for: board).contains(customType) else {
            return (items, source)
        }

        var payload: DraggedFiles?
        if let data = writer.pasteboardPropertyList(forType: customType) as? Data {
            payload = try? JSONDecoder().decode(DraggedFiles.self, from: data)
        }
        payload = payload ?? lastPayload
        guard let payload else {
            return (items, source)
        }

        // 按住的那一项：在原内容上加文件地址
        let main = NSDraggingItem(pasteboardWriter: FileURLWriter(original: writer, fileURL: URL(fileURLWithPath: payload.primary)))
        main.draggingFrame = first.draggingFrame
        main.imageComponentsProvider = first.imageComponentsProvider
        var newItems = [main]
        // 多选里的其他项：各加一个只带文件地址的条目，这样拖到访达时是全部一起
        for path in payload.paths where path != payload.primary {
            let extra = NSDraggingItem(pasteboardWriter: FileURLWriter(original: NSPasteboardItem(), fileURL: URL(fileURLWithPath: path)))
            extra.draggingFrame = first.draggingFrame
            newItems.append(extra)
        }

        let proxy = DragSourceProxy(original: source)
        sourceProxy = proxy
        return (newItems, proxy)
    }
}

/// 拖拽发起方的替身：拖到应用外时允许复制和移动（由访达决定：同盘移动、跨盘复制），其余一律转给原来的发起方。
final class DragSourceProxy: NSObject, NSDraggingSource {
    private let original: AnyObject

    init(original: AnyObject) {
        self.original = original
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if context == .outsideApplication { return [.copy, .move] }
        return (original as? NSDraggingSource)?.draggingSession(session, sourceOperationMaskFor: context) ?? .every
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original.responds(to: selector)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { original }
}
