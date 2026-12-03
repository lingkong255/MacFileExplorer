import AppKit
import SwiftUI

/// SwiftUI 的 Table 在没有行的空白区域右键时不会弹出 contextMenu，
/// 这里用 AppKit 的本地事件监听自己处理：右键（或 Control+左键）点到文件表格的空白处时，
/// 弹出“新建文件 / 新建文件夹 …”菜单。点到行上的右键仍交给 SwiftUI 处理。
struct BlankAreaContextMenu: NSViewRepresentable {
    let model: BrowserModel

    func makeNSView(context: Context) -> BlankAreaMenuView {
        let view = BlankAreaMenuView()
        view.model = model
        return view
    }

    func updateNSView(_ view: BlankAreaMenuView, context: Context) {
        view.model = model
    }
}

final class BlankAreaMenuView: NSView {
    weak var model: BrowserModel?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown { self.prepareDragOut(event) }
            let handled = event.type == .keyDown ? self.handleKey(event) : self.handle(event)
            return handled ? nil : event
        }
    }

    /// 鼠标在文件列表的某一行上按下：记下接下来可能被拖走的文件，并让表格允许拖到应用外。
    /// 按住的行在多选里就是整个选择，否则只有这一行。
    private func prepareDragOut(_ event: NSEvent) {
        guard let model, let window, event.window === window, let content = window.contentView else { return }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let table = fileTable(at: point, in: content) else { return }
        let row = table.row(at: table.convert(event.locationInWindow, from: nil))
        guard model.items.indices.contains(row) else { return }
        let clicked = model.items[row]
        let paths = model.selection.contains(clicked.id) && model.selection.count > 1
            ? model.selectedItems.map(\.id)
            : [clicked.id]
        TableDragOut.prepare(table: table, paths: paths, primary: clicked.id)
    }

    /// 焦点在文件列表上时按空格：打开“快速查看”预览
    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.keyCode == 49,   // 空格
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let model, let window, event.window === window,
              let table = window.firstResponder as? NSTableView, table.tableColumns.count > 1,
              !model.selection.isEmpty else { return false }
        QuickLookController.shared.toggle(for: model)
        return true
    }

    // 不拦截任何点击，只负责监听
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func handle(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseDown && !event.modifierFlags.contains(.control) { return false }
        guard let model, let window, event.window === window,
              let content = window.contentView else { return false }

        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let table = fileTable(at: point, in: content) else { return false }

        let tablePoint = table.convert(event.locationInWindow, from: nil)
        guard table.row(at: tablePoint) < 0 else { return false }   // 点在行上：交给 SwiftUI 的菜单

        model.selection = []
        NSMenu.popUpContextMenu(makeMenu(for: model), with: event, for: table)
        return true
    }

    /// 找到被点中的文件表格（多列的那个，排除只有一列的侧边栏和表头）
    private func fileTable(at point: NSPoint, in content: NSView) -> NSTableView? {
        var view = content.hitTest(point)
        while let current = view {
            if current is NSTableHeaderView { return nil }
            if let table = current as? NSTableView {
                return table.tableColumns.count > 1 ? table : nil
            }
            if let scroll = current as? NSScrollView, let table = scroll.documentView as? NSTableView {
                return table.tableColumns.count > 1 ? table : nil
            }
            view = current.superview
        }
        return nil
    }

    private func makeMenu(for model: BrowserModel) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionMenuItem("新建文件") { model.newFile() })
        menu.addItem(ActionMenuItem("新建文件夹") { model.newFolder() })
        let pasteItem = ActionMenuItem("粘贴项目") { model.paste() }
        let moveItem = ActionMenuItem("将项目移到这里") { model.pasteMoving() }
        if FileClipboard.fileURLs.isEmpty {
            // 剪贴板里没有文件：显示为灰色
            for item in [pasteItem, moveItem] {
                item.target = nil
                item.action = nil
            }
        }
        menu.addItem(pasteItem)
        menu.addItem(moveItem)
        if model.canUndoMove {
            menu.addItem(ActionMenuItem("撤销上次移动") { model.undoLastMove() })
        }
        menu.addItem(.separator())
        let hidden = ActionMenuItem("显示隐藏文件") { model.showHidden.toggle() }
        hidden.state = model.showHidden ? .on : .off
        menu.addItem(hidden)
        menu.addItem(.separator())
        let folder = model.currentURL.path
        if QuickAccessStore.shared.contains(folder) {
            menu.addItem(ActionMenuItem("将此文件夹从快捷访问移除") { QuickAccessStore.shared.remove([folder]) })
        } else {
            menu.addItem(ActionMenuItem("将此文件夹加入快捷访问") { QuickAccessStore.shared.add([folder]) })
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("在终端中打开") { model.openInTerminal() })
        menu.addItem(ActionMenuItem("在访达中显示") { model.revealInFinder() })
        menu.addItem(ActionMenuItem("拷贝当前路径") { model.copyPaths() })
        menu.addItem(ActionMenuItem("刷新") { model.reload() })
        return menu
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// 用闭包代替 target/selector 的菜单项
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func run() { handler() }
}
