import AppKit
import SwiftUI

@main
struct MacFileExplorerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 760, minHeight: 420)
        }
        .commands { BrowserCommands() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 用 `swift run` 直接运行可执行文件时，也让它像正常 App 一样出现在 Dock 并获得焦点
        ViewDragOut.install()   // 让图标视图里的文件也能按访达的方式拖到桌面
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct BrowserCommands: Commands {
    @FocusedValue(\.browser) private var model

    private func edit(_ textAction: Selector, fileAction: () -> Void) {
        if NSApp.keyWindow?.firstResponder is NSText {
            NSApp.sendAction(textAction, to: nil, from: nil)
        } else {
            fileAction()
        }
    }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("新建文件") { model?.newFile() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(model == nil)
            Button("新建文件夹") { model?.newFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(model == nil)
            Divider()
            Button("打开") { model?.openSelection() }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(model?.selection.isEmpty ?? true)
            Button("快速查看") { if let model { QuickLookController.shared.toggle(for: model) } }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(model?.selection.isEmpty ?? true)
            Button("重命名") { model?.beginRename() }
                .disabled(model?.selection.count != 1)
            Button("复制") { model?.duplicateSelection() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(model?.selection.isEmpty ?? true)
            Button("移到废纸篓") { model?.trashSelection() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model?.selection.isEmpty ?? true)
            Button("撤销上次移动") { model?.undoLastMove() }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(!(model?.canUndoMove ?? false))
            Divider()
            Button("加入快捷访问") { model?.addSelectionToQuickAccess() }
                .keyboardShortcut("t", modifiers: [.command, .control])
                .disabled(model == nil)
            Button("在终端中打开") { model?.openInTerminal() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(model == nil)
            Button("拷贝路径") { model?.copyPaths() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(model == nil)
        }

        // 替换系统“编辑”菜单里的剪切 / 拷贝 / 粘贴 / 全选。
        // 和访达一样：剪切只对文字有效，移动文件用“拷贝”+“将项目移到这里”（⌥⌘V）。
        // 正在输入文字（地址栏、重命名）时照常作用于文字，否则作用于文件。
        CommandGroup(replacing: .pasteboard) {
            Button("剪切") { edit(#selector(NSText.cut(_:))) {} }
                .keyboardShortcut("x", modifiers: .command)
            Button("拷贝") { edit(#selector(NSText.copy(_:))) { model?.copySelection() } }
                .keyboardShortcut("c", modifiers: .command)
            Button("粘贴") { edit(#selector(NSText.paste(_:))) { model?.paste() } }
                .keyboardShortcut("v", modifiers: .command)
            Button("将项目移到这里") { model?.pasteMoving() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(model == nil)
            Button("全选") { edit(#selector(NSText.selectAll(_:))) { model?.selectAll() } }
                .keyboardShortcut("a", modifiers: .command)
            Divider()
            Button("查找…") { model?.searchFieldFocusRequest += 1 }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(model == nil)
        }

        CommandGroup(before: .toolbar) {
            Button("图标") { model?.viewMode = .icons }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(model == nil)
            Button("列表") { model?.viewMode = .list }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(model == nil)
            Divider()
            Button(model?.showHidden == true ? "不显示隐藏文件" : "显示隐藏文件") {
                model?.showHidden.toggle()
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            .disabled(model == nil)
            Button("刷新") { model?.reload() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model == nil)
            Divider()
        }

        CommandMenu("Git") {
            if let model, let git = model.gitInfo {
                GitMenuItems(model: model, git: git)
            } else {
                Button("当前文件夹不在 git 仓库里") {}
                    .disabled(true)
            }
        }

        CommandMenu("前往") {
            Button("后退") { model?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!(model?.canGoBack ?? false))
            Button("前进") { model?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!(model?.canGoForward ?? false))
            Button("上级目录") { model?.goUp() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(!(model?.canGoUp ?? false))
            Divider()
            Button("个人") { model?.navigate(to: FileManager.default.homeDirectoryForCurrentUser) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("前往文件夹…") { model?.pathFieldFocusRequest += 1 }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }
    }
}
