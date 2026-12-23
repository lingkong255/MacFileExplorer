import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ViewState private var model = BrowserModel()
    @ViewState private var pathText = ""
    @FocusState private var pathFieldFocused: Bool
    @FocusState private var searchFieldFocused: Bool

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 160, ideal: 190)
        } detail: {
            Group {
                switch model.viewMode {
                case .list: FileTableView(model: model)
                case .icons: FileGridView(model: model)
                }
            }
            .overlay {
                if model.isSearchActive && model.items.isEmpty {
                    Text(model.isSearching ? "正在搜索…" : "没有找到名称包含“\(model.searchText)”的项目")
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { addressBar }
            .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar(model: model) }
            .onChange(of: model.selection) { _, _ in QuickLookController.shared.refresh(for: model) }
            .onChange(of: model.items) { _, _ in QuickLookController.shared.refresh(for: model) }
        }
        .navigationTitle(model.currentURL.path == "/" ? "/" : model.currentURL.lastPathComponent)
        .toolbar { toolbar }
        .focusedSceneValue(\.browser, model)
        .onAppear { pathText = model.currentURL.path }
        .onChange(of: model.currentURL) { _, url in pathText = url.path }
        .onChange(of: model.pathFieldFocusRequest) { _, _ in pathFieldFocused = true }
        .onChange(of: model.searchFieldFocusRequest) { _, _ in searchFieldFocused = true }
        // 从终端等别的程序切回来时，分支可能已经在外面被换掉了
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshGit()
        }
        .alert("出错了", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("好") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    /// 地址栏单独占一行（像资源管理器那样），不放进工具栏：
    /// 窗口变窄时工具栏按钮不会被它挤进右上角的 » 溢出菜单里。
    private var addressBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("路径", text: $pathText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .focused($pathFieldFocused)
                    .onSubmit {
                        model.navigate(toPath: pathText)
                        pathText = model.currentURL.path
                        pathFieldFocused = false
                    }
                    .onExitCommand {
                        pathText = model.currentURL.path
                        pathFieldFocused = false
                    }
                    .help("输入路径后回车跳转，支持 ~ ；⇧⌘G 聚焦")
                searchField
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
        }
        .background(.bar)
    }

    /// 搜索框：在当前文件夹（含子文件夹）里按名称查找，边输入边出结果
    private var searchField: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索", text: $model.searchText)
                .textFieldStyle(.plain)
                .focused($searchFieldFocused)
                .onSubmit { searchFieldFocused = false }
                .onExitCommand {
                    model.searchText = ""
                    searchFieldFocused = false
                }
            if !model.searchText.isEmpty {
                Button { model.searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除搜索，回到文件夹")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(width: 200)
        .background(.background, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
        .help("在当前文件夹和子文件夹里按名称搜索；多个关键词用空格分开；⌘F 聚焦，Esc 清除")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.goBack() } label: { Label("后退", systemImage: "chevron.left") }
                .disabled(!model.canGoBack).help("后退 ⌘[")
            Button { model.goForward() } label: { Label("前进", systemImage: "chevron.right") }
                .disabled(!model.canGoForward).help("前进 ⌘]")
            Button { model.goUp() } label: { Label("上级目录", systemImage: "arrow.up") }
                .disabled(!model.canGoUp).help("上级目录 ⌘↑")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("显示方式", selection: $model.viewMode) {
                Label("图标", systemImage: "square.grid.2x2").tag(ViewMode.icons)
                Label("列表", systemImage: "list.bullet").tag(ViewMode.list)
            }
            .pickerStyle(.segmented)
            .help("图标 ⌘1 / 列表 ⌘2")
            Button { model.newFile() } label: { Label("新建文件", systemImage: "doc.badge.plus") }
                .help("新建文件 ⌥⌘N")
            Button { model.newFolder() } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
                .help("新建文件夹 ⇧⌘N")
            Toggle(isOn: $model.showHidden) {
                Label("显示隐藏文件", systemImage: model.showHidden ? "eye" : "eye.slash")
            }
            .toggleStyle(.button)
            .help(model.showHidden ? "正在显示隐藏文件（⇧⌘. 切换）" : "隐藏文件已隐藏（⇧⌘. 切换）")
        }
    }
}

// MARK: - 侧边栏

struct Place: Identifiable, Hashable {
    let name: String
    let icon: String
    let url: URL
    var id: String { url.path }

    static var favorites: [Place] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        return [
            Place(name: "个人", icon: "house", url: home),
            Place(name: "桌面", icon: "menubar.dock.rectangle", url: home.appendingPathComponent("Desktop")),
            Place(name: "文稿", icon: "doc", url: home.appendingPathComponent("Documents")),
            Place(name: "下载", icon: "arrow.down.circle", url: home.appendingPathComponent("Downloads")),
            Place(name: "应用程序", icon: "square.grid.2x2", url: URL(fileURLWithPath: "/Applications")),
            Place(name: "资源库", icon: "building.columns", url: home.appendingPathComponent("Library")),
        ]
    }

    static var volumes: [Place] {
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeLocalizedNameKey],
            options: [.skipHiddenVolumes]) ?? []
        return urls.map { url in
            let name = (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName)
                ?? url.lastPathComponent
            return Place(name: name, icon: url.path == "/" ? "internaldrive" : "externaldrive",
                         url: url.standardizedFileURL)
        }
    }
}

struct SidebarView: View {
    let model: BrowserModel
    @ViewState private var volumes: [Place] = []
    private let quickAccess = QuickAccessStore.shared

    var body: some View {
        List(selection: Binding<String?>(
            get: { model.currentURL.path },
            set: { if let path = $0 { model.openFromSidebar(path) } }
        )) {
            Section("个人收藏") {
                ForEach(Place.favorites) { place in
                    Label(place.name, systemImage: place.icon).tag(place.id)
                        .dropDestination(for: DraggedFiles.self) { payloads, _ in model.drop(payloads, into: place.url) }
                }
            }
            if !quickAccess.paths.isEmpty {
                Section("快捷访问") {
                    ForEach(quickAccess.paths, id: \.self) { path in
                        QuickAccessRow(path: path)
                            .tag(path)
                            // 目标不是文件夹时 move 会直接拒绝
                            .dropDestination(for: DraggedFiles.self) { payloads, _ in
                                model.drop(payloads, into: URL(fileURLWithPath: path))
                            }
                            .contextMenu {
                                Button("从快捷访问移除") { quickAccess.remove([path]) }
                                Button("在访达中显示") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                }
                            }
                    }
                    .onMove { quickAccess.move(from: $0, to: $1) }   // 拖动排序
                }
            }
            Section("位置") {
                ForEach(volumes) { place in
                    Label(place.name, systemImage: place.icon).tag(place.id)
                }
            }
        }
        .listStyle(.sidebar)
        .onAppear { volumes = Place.volumes }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            volumes = Place.volumes
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            volumes = Place.volumes
        }
    }
}

// MARK: - 文件列表

struct FileTableView: View {
    @Bindable var model: BrowserModel

    var body: some View {
        Table(of: FileItem.self, selection: $model.selection, sortOrder: $model.sortOrder) {
            TableColumn("名称", value: \.name, comparator: .localizedStandard) { item in
                NameCell(item: item, model: model)
            }
            .width(min: 200, ideal: 340)

            TableColumn("修改日期", value: \.modified) { item in
                Text(item.modified, format: .dateTime.year().month().day().hour().minute())
                    .foregroundStyle(.secondary)
                    .opacity(item.isHidden ? 0.6 : 1)
            }
            .width(min: 120, ideal: 160)

            TableColumn("大小", value: \.size) { item in
                Text(item.isDirectory ? "--" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                    .foregroundStyle(.secondary)
                    .opacity(item.isHidden ? 0.6 : 1)
            }
            .width(min: 60, ideal: 80)

            TableColumn("种类", value: \.kind) { item in
                Text(item.kind)
                    .foregroundStyle(.secondary)
                    .opacity(item.isHidden ? 0.6 : 1)
            }
            .width(min: 80, ideal: 140)
        } rows: {
            // 文件夹为空时不能挂“行间插入”：往一个没有任何行的表格里拖东西时，
            // SwiftUI 内部计算插入位置会数组越界，整个应用崩溃。空文件夹的拖入由下面的覆盖层接收。
            if !model.items.isEmpty {
                ForEach(model.items) { item in
                    // 每一行都能拖走。拖到文件夹行上：放进那个文件夹；拖到文件行上：放进当前文件夹
                    TableRow(item)
                        .draggable(model.dragPayload(for: item))
                        .dropDestination(for: DraggedFiles.self) { payloads in
                            model.drop(payloads, into: item.isDirectory ? item.url : model.currentURL)
                        }
                }
                // 拖到行与行之间或最后一行下面的空白处：放进当前文件夹（从访达 / 桌面拖进来时用）
                .onInsert(of: [.fileURL]) { _, providers in
                    model.drop(providers: providers, into: model.currentURL)
                }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            FileContextMenu(model: model, ids: ids)
        } primaryAction: { ids in
            model.open(ids: ids)   // 双击
        }
        .onKeyPress(.return) {
            guard model.renamingPath == nil, !model.selection.isEmpty else { return .ignored }
            model.openSelection()
            return .handled
        }
        .onKeyPress(KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!))) {
            model.beginRename()
            return .handled
        }
        .background(BlankAreaContextMenu(model: model))
        .overlay {
            // 空文件夹：用一层透明视图接收拖入和右键（表头那一条留出来）
            if model.items.isEmpty {
                Color.clear
                    .contentShape(Rectangle())
                    .dropDestination(for: DraggedFiles.self) { payloads, _ in
                        model.drop(payloads, into: model.currentURL)
                    }
                    .contextMenu { FileContextMenu(model: model, ids: []) }
                    .padding(.top, 28)
            }
        }
    }
}

struct NameCell: View {
    let item: FileItem
    let model: BrowserModel

    private var isRenaming: Bool { model.renamingPath == item.id }

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.shared.icon(for: item))
                .resizable()
                .frame(width: 16, height: 16)
            if isRenaming {
                RenameField(item: item, model: model)
            } else {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                // 搜索结果来自不同的子文件夹，在名称后面标出它在哪里
                if let location = model.searchLocation(of: item) {
                    Text(location)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
        }
        .opacity(item.isHidden && !isRenaming ? 0.5 : 1)
    }
}

/// 内联重命名输入框，列表和图标两种显示方式共用
struct RenameField: View {
    let item: FileItem
    let model: BrowserModel
    @ViewState private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("名称", text: $draft)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onSubmit { model.commitRename(item, to: draft) }
            .onExitCommand { model.cancelRename() }
            .onChange(of: focused) { _, isFocused in
                // 点到别处时提交，行为与资源管理器一致
                if !isFocused { model.commitRename(item, to: draft) }
            }
            .task {
                draft = item.name
                try? await Task.sleep(for: .milliseconds(30))
                focused = true
                try? await Task.sleep(for: .milliseconds(30))
                selectBaseName()
            }
    }

    /// 像访达一样，重命名时只选中扩展名前面的部分
    private func selectBaseName() {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
        let ns = item.name as NSString
        let length = item.isDirectory || ns.pathExtension.isEmpty
            ? ns.length
            : (ns.deletingPathExtension as NSString).length
        editor.setSelectedRange(NSRange(location: 0, length: length))
    }
}

/// 右键菜单，列表和图标两种显示方式共用。ids 为空表示右键点在空白处。
struct FileContextMenu: View {
    @Bindable var model: BrowserModel
    let ids: Set<String>

    var body: some View {
        if ids.isEmpty {
            Button("新建文件") { model.newFile() }
            Button("新建文件夹") { model.newFolder() }
            Button("粘贴项目") { model.paste() }
                .disabled(FileClipboard.fileURLs.isEmpty)
            Button("将项目移到这里") { model.pasteMoving() }
                .disabled(FileClipboard.fileURLs.isEmpty)
            if model.canUndoMove {
                Button("撤销上次移动") { model.undoLastMove() }
            }
            Divider()
            Toggle("显示隐藏文件", isOn: $model.showHidden)
            Divider()
            if QuickAccessStore.shared.contains(model.currentURL.path) {
                Button("将此文件夹从快捷访问移除") { QuickAccessStore.shared.remove([model.currentURL.path]) }
            } else {
                Button("将此文件夹加入快捷访问") { QuickAccessStore.shared.add([model.currentURL.path]) }
            }
            Divider()
            Button("在终端中打开") { model.openInTerminal() }
            Button("在访达中显示") { model.revealInFinder() }
            Button("拷贝当前路径") { model.copyPaths() }
            Button("刷新") { model.reload() }
        } else {
            Button("打开") { model.open(ids: ids) }
            if model.isSearchActive {
                Button("显示所在文件夹") { model.showInEnclosingFolder(ids) }
            }
            Button("快速查看") {
                model.selection = ids
                QuickLookController.shared.toggle(for: model)
            }
            Button("重命名") {
                model.selection = ids
                model.beginRename()
            }
            .disabled(ids.count != 1)
            Divider()
            Button("复制") {
                model.selection = ids
                model.duplicateSelection()
            }
            Button("拷贝") {
                model.selection = ids
                model.copySelection()
            }
            Button("粘贴项目到当前文件夹") { model.paste() }
                .disabled(FileClipboard.fileURLs.isEmpty)
            Button("将项目移到当前文件夹") { model.pasteMoving() }
                .disabled(FileClipboard.fileURLs.isEmpty)
            Divider()
            if ids.allSatisfy(QuickAccessStore.shared.contains) {
                Button("从快捷访问移除") { QuickAccessStore.shared.remove(Array(ids)) }
            } else {
                Button("加入快捷访问") {
                    // 按列表里的显示顺序加入
                    QuickAccessStore.shared.add(model.items.map(\.id).filter(ids.contains))
                }
            }
            Button("在访达中显示") {
                model.selection = ids
                model.revealInFinder()
            }
            Button("拷贝路径") {
                model.selection = ids
                model.copyPaths()
            }
            Divider()
            Button("移到废纸篓") {
                model.selection = ids
                model.trashSelection()
            }
            Divider()
            // 右键文件时也能新建（在当前文件夹里），不必非要找空白处
            Button("新建文件") { model.newFile() }
            Button("新建文件夹") { model.newFolder() }
            Toggle("显示隐藏文件", isOn: $model.showHidden)
        }
    }
}

struct StatusBar: View {
    let model: BrowserModel

    var body: some View {
        HStack(spacing: 12) {
            if model.isSearchActive {
                Text("找到 \(model.items.count) 项")
                if model.isSearching {
                    ProgressView().controlSize(.small)
                    Text("正在搜索…")
                } else if model.searchTruncated {
                    Text("结果太多，只显示前 \(BrowserModel.searchResultLimit) 项，请输入更具体的关键词")
                }
            } else {
                Text("\(model.items.count) 项")
            }
            if !model.selection.isEmpty {
                Text("已选择 \(model.selection.count) 项")
            }
            if let busy = model.busyMessage {
                ProgressView().controlSize(.small)
                Text(busy)
            }
            Spacer()
            if let busy = model.gitBusy {
                ProgressView().controlSize(.small)
                Text(busy)
            } else if let notice = model.gitNotice {
                Text(notice)
            }
            if let git = model.gitInfo {
                GitBranchMenu(model: model, git: git)
            }
            if model.showHidden {
                Label("正在显示隐藏文件", systemImage: "eye").labelStyle(.titleAndIcon)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
    }
}

// MARK: - Git

/// 状态栏右侧的分支名。只有当前文件夹在 git 仓库里才出现；点它可以拉取、切换分支。
struct GitBranchMenu: View {
    let model: BrowserModel
    let git: GitInfo

    private var title: String {
        var text = git.isDetached ? "未检出分支（\(git.branch)）" : git.branch
        if git.behind > 0 { text += " ↓\(git.behind)" }
        if git.ahead > 0 { text += " ↑\(git.ahead)" }
        return text
    }

    var body: some View {
        Menu {
            GitMenuItems(model: model, git: git)
        } label: {
            Label(title, systemImage: "arrow.triangle.branch").labelStyle(.titleAndIcon)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("git 分支：\(git.root)\n点击可以拉取、切换分支。↓ 是远程比本地多的提交数，↑ 是本地还没推送的提交数（以上次联网时为准）")
    }
}

/// 状态栏分支菜单和菜单栏“Git”菜单共用的内容
struct GitMenuItems: View {
    let model: BrowserModel
    let git: GitInfo

    private var pullTitle: String {
        if git.isDetached { return "拉取（当前没有检出分支）" }
        if !git.hasUpstream { return "拉取（这个分支没有对应的远程分支）" }
        return git.behind > 0 ? "拉取（远程有 \(git.behind) 个新提交）" : "拉取"
    }

    var body: some View {
        Button(pullTitle) { model.gitPull() }
            .disabled(git.isDetached || !git.hasUpstream || model.gitBusy != nil)
        Divider()
        Section("切换分支") {
            ForEach(git.localBranches, id: \.self) { name in
                Button {
                    model.gitSwitch(to: name)
                } label: {
                    if name == git.branch && !git.isDetached {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
                .disabled(model.gitBusy != nil)
            }
            if !git.remoteBranches.isEmpty {
                Menu("远程分支") {
                    ForEach(git.remoteBranches, id: \.self) { branch in
                        Button(branch.fullName) { model.gitSwitch(toRemote: branch) }
                            .disabled(model.gitBusy != nil)
                    }
                }
            }
        }
        Divider()
        if git.remotes.count == 1, let remote = git.remotes.first {
            Button("拷贝远程地址") { model.copyGitRemoteURL(remote) }
        } else if git.remotes.count > 1 {
            // 有多个远程时让用户选拷贝哪一个
            Menu("拷贝远程地址") {
                ForEach(git.remotes, id: \.self) { remote in
                    Button(remote.name) { model.copyGitRemoteURL(remote) }
                }
            }
        } else {
            Button("拷贝远程地址（这个仓库没有远程）") {}
                .disabled(true)
        }
        Button("刷新分支信息") { model.refreshGit() }
    }
}

// MARK: - 菜单命令传值

struct BrowserFocusedKey: FocusedValueKey {
    typealias Value = BrowserModel
}

extension FocusedValues {
    var browser: BrowserModel? {
        get { self[BrowserFocusedKey.self] }
        set { self[BrowserFocusedKey.self] = newValue }
    }
}

/// 新版 SDK 中 `@State` 解析为宏，而宏插件只随完整 Xcode 提供；
/// 用类型别名直接引用同名的属性包装器，这样只装 Command Line Tools 也能编译。
typealias ViewState = SwiftUI.State
