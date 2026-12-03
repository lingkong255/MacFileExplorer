import AppKit
import QuickLookThumbnailing
import SwiftUI

/// 图标 / 缩略图显示方式：图片、视频、PDF 等显示内容缩略图，其余显示系统图标。
struct FileGridView: View {
    @Bindable var model: BrowserModel
    @FocusState private var focused: Bool
    /// Shift 连选的起点
    @ViewState private var anchorID: String?

    static let cellWidth: CGFloat = 116
    static let cellHeight: CGFloat = 128
    private let spacing: CGFloat = 10
    private let padding: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let columns = max(1, Int((geo.size.width - padding * 2 + spacing) / (Self.cellWidth + spacing)))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.fixed(Self.cellWidth), spacing: spacing), count: columns),
                        alignment: .leading, spacing: spacing
                    ) {
                        ForEach(model.items) { item in
                            GridCell(item: item, model: model, isSelected: model.selection.contains(item.id))
                                .id(item.id)
                                .gesture(TapGesture(count: 2).onEnded { model.open(item) })
                                .simultaneousGesture(TapGesture().onEnded { click(item) })
                                .contextMenu {
                                    // 右键未选中的项目时，只对它操作；右键已选中的，则对整个选择操作
                                    FileContextMenu(model: model,
                                                    ids: model.selection.contains(item.id) ? model.selection : [item.id])
                                }
                        }
                    }
                    .padding(padding)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
                    .background {
                        // 空白处：单击取消选择，右键弹出新建菜单
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                model.selection = []
                                focused = true
                            }
                            .contextMenu { FileContextMenu(model: model, ids: []) }
                    }
                }
                // 拖到文件夹图标以外的任何位置：放进当前文件夹（从访达 / 桌面拖进来时用）
                .dropDestination(for: DraggedFiles.self) { payloads, _ in
                    model.drop(payloads, into: model.currentURL)
                }
                // 先让滚动区域可获得键盘焦点，下面的按键处理才收得到事件
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
                    guard model.renamingPath == nil else { return .ignored }
                    let delta: Int
                    switch press.key {
                    case .leftArrow: delta = -1
                    case .rightArrow: delta = 1
                    case .upArrow: delta = -columns
                    default: delta = columns
                    }
                    if let id = moveSelection(by: delta) { proxy.scrollTo(id) }
                    return .handled
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onKeyPress(.return) {
            guard model.renamingPath == nil, !model.selection.isEmpty else { return .ignored }
            model.openSelection()
            return .handled
        }
        .onKeyPress(.space) {
            guard model.renamingPath == nil, !model.selection.isEmpty else { return .ignored }
            QuickLookController.shared.toggle(for: model)
            return .handled
        }
        .onKeyPress(KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!))) {
            model.beginRename()
            return .handled
        }
        .onChange(of: model.renamingPath) { _, path in
            if path == nil { focused = true }   // 重命名结束后把键盘焦点还给网格
        }
        .onAppear { focused = true }
    }

    /// 单击：普通单选；⌘ 加选 / 取消；⇧ 连选
    private func click(_ item: FileItem) {
        focused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if model.selection.contains(item.id) {
                model.selection.remove(item.id)
            } else {
                model.selection.insert(item.id)
            }
            anchorID = item.id
        } else if flags.contains(.shift),
                  let anchor = anchorID,
                  let from = model.items.firstIndex(where: { $0.id == anchor }),
                  let to = model.items.firstIndex(where: { $0.id == item.id }) {
            model.selection = Set(model.items[min(from, to)...max(from, to)].map(\.id))
        } else {
            if model.selection != [item.id] { model.selection = [item.id] }
            anchorID = item.id
        }
    }

    private func moveSelection(by delta: Int) -> String? {
        let items = model.items
        guard !items.isEmpty else { return nil }
        let current = anchorID.flatMap { id in
            model.selection.contains(id) ? items.firstIndex { $0.id == id } : nil
        } ?? items.firstIndex { model.selection.contains($0.id) }
        let index: Int
        if let current {
            let target = current + delta
            guard items.indices.contains(target) else { return nil }
            index = target
        } else {
            index = 0
        }
        let id = items[index].id
        model.selection = [id]
        anchorID = id
        return id
    }
}

struct GridCell: View {
    let item: FileItem
    let model: BrowserModel
    let isSelected: Bool
    /// 有东西正拖到这个文件夹上方
    @ViewState private var dropTargeted = false

    private var isRenaming: Bool { model.renamingPath == item.id }

    var body: some View {
        VStack(spacing: 4) {
            ThumbnailView(item: item)
                .frame(width: 76, height: 76)
                .padding(4)
                .background(isSelected || dropTargeted ? Color.primary.opacity(0.12) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    if dropTargeted {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
            if isRenaming {
                RenameField(item: item, model: model)
                    .font(.callout)
                    .multilineTextAlignment(.center)
            } else {
                Text(item.name)
                    .font(.callout)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .background(isSelected ? Color.accentColor : .clear,
                                in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .frame(width: FileGridView.cellWidth, height: FileGridView.cellHeight, alignment: .top)
        .opacity((item.isHidden || FileClipboard.shared.isCut(item.id)) && !isRenaming ? 0.5 : 1)
        .contentShape(Rectangle())
        .help(item.name)
        .draggable(model.dragPayload(for: item))
        .modifier(FolderDropTarget(item: item, model: model, isTargeted: $dropTargeted))
    }
}

/// 只有文件夹才接收拖放
struct FolderDropTarget: ViewModifier {
    let item: FileItem
    let model: BrowserModel
    @Binding var isTargeted: Bool

    func body(content: Content) -> some View {
        if item.isDirectory {
            content.dropDestination(for: DraggedFiles.self) { payloads, _ in
                model.drop(payloads, into: item.url)
            } isTargeted: { isTargeted = $0 }
        } else {
            content
        }
    }
}

/// 先显示系统图标，缩略图生成好之后再换上
struct ThumbnailView: View {
    let item: FileItem
    @ViewState private var thumbnail: NSImage?

    var body: some View {
        Image(nsImage: thumbnail ?? IconCache.shared.icon(for: item))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: thumbnail == nil ? 0 : 3))
            .shadow(color: .black.opacity(thumbnail == nil ? 0 : 0.2), radius: 1, y: 0.5)
            .task(id: item) {
                thumbnail = ThumbnailCache.shared.cached(item)
                guard thumbnail == nil, !item.isDirectory else { return }
                thumbnail = await ThumbnailCache.shared.load(item)
            }
    }
}

/// 用系统的 QuickLook 生成缩略图，按“路径 + 修改时间”缓存，文件改了会重新生成
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() { cache.countLimit = 3000 }

    private func key(_ item: FileItem) -> NSString {
        "\(item.id)|\(item.modified.timeIntervalSince1970)" as NSString
    }

    func cached(_ item: FileItem) -> NSImage? { cache.object(forKey: key(item)) }

    func load(_ item: FileItem) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: CGSize(width: 96, height: 96),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .thumbnail)   // 只要真正的内容缩略图；没有的类型继续用系统图标
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        else { return nil }
        let image = representation.nsImage
        cache.setObject(image, forKey: key(item))
        return image
    }
}
