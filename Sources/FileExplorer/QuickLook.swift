import AppKit
import Quartz

/// 空格预览（系统的“快速查看”面板）。
/// 面板里的条目就是当前文件夹的整个列表，所以方向键可以直接切换上一个 / 下一个，
/// 同时文件列表里的选中项跟着移动。
@MainActor
final class QuickLookController: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    static let shared = QuickLookController()

    private weak var model: BrowserModel?
    private var urls: [URL] = []

    private var visiblePanel: QLPreviewPanel? {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.isVisible else { return nil }
        return panel
    }

    /// 空格 / ⌘Y：打开或关闭预览
    func toggle(for model: BrowserModel) {
        if let panel = visiblePanel {
            panel.orderOut(nil)
            return
        }
        guard !model.selection.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.model = model
        panel.dataSource = self
        panel.delegate = self
        urls = model.items.map(\.url)
        panel.reloadData()
        if let index = selectedIndex(in: model) { panel.currentPreviewItemIndex = index }
        panel.makeKeyAndOrderFront(nil)
    }

    /// 文件列表的选中项或内容变化时调用，让已打开的预览跟着更新
    func refresh(for model: BrowserModel) {
        guard let panel = visiblePanel, self.model === model else { return }
        let newURLs = model.items.map(\.url)
        if newURLs != urls {
            urls = newURLs
            panel.reloadData()
        }
        if let index = selectedIndex(in: model), index != panel.currentPreviewItemIndex {
            panel.currentPreviewItemIndex = index
        }
    }

    private func selectedIndex(in model: BrowserModel) -> Int? {
        model.items.firstIndex { model.selection.contains($0.id) }
    }

    private func move(by delta: Int, in panel: QLPreviewPanel) {
        let index = panel.currentPreviewItemIndex + delta
        guard urls.indices.contains(index) else { return }
        panel.currentPreviewItemIndex = index
        model?.selection = [urls[index].path]
    }

    // MARK: - QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }

    // MARK: - QLPreviewPanelDelegate

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        switch event.keyCode {
        case 126, 123: move(by: -1, in: panel)   // ↑ ←
        case 125, 124: move(by: 1, in: panel)    // ↓ →
        default: return false
        }
        return true
    }
}
