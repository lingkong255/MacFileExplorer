import AppKit
import Observation
import UniformTypeIdentifiers

enum ViewMode: String {
    case list, icons
}

@MainActor
@Observable
final class BrowserModel {
    /// 显示方式：列表或图标（缩略图），会被记住
    var viewMode: ViewMode {
        didSet { UserDefaults.standard.set(viewMode.rawValue, forKey: "viewMode") }
    }
    private(set) var currentURL: URL
    private(set) var items: [FileItem] = []
    var selection = Set<String>()
    var sortOrder = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)] {
        didSet { applySort() }
    }
    var showHidden: Bool {
        didSet {
            UserDefaults.standard.set(showHidden, forKey: "showHidden")
            reload()
        }
    }
    /// 正在内联重命名的条目路径
    var renamingPath: String?
    var errorMessage: String?
    /// 每次加 1，视图据此把焦点移到地址栏（⇧⌘G）
    var pathFieldFocusRequest = 0

    /// 搜索框里的文字。不为空时，列表显示的是当前文件夹（含子文件夹）里名称匹配的项目
    var searchText = "" {
        didSet {
            guard searchText != oldValue, !suppressSearchUpdate else { return }
            if isSearchActive { startSearch(debounce: true) } else { endSearch() }
        }
    }
    /// 搜索还在进行中
    private(set) var isSearching = false
    /// 结果太多，只显示了前面一部分
    private(set) var searchTruncated = false
    /// 每次加 1，视图据此把焦点移到搜索框（⌘F）
    var searchFieldFocusRequest = 0
    var isSearchActive: Bool { !searchQueryWords.isEmpty }
    private var searchQueryWords: [String] { searchText.split(whereSeparator: \.isWhitespace).map(String.init) }
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var suppressSearchUpdate = false
    nonisolated static let searchResultLimit = 2000

    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    @ObservationIgnored private var watcher: DirectoryWatcher?

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { currentURL.path != "/" }
    var selectedItems: [FileItem] { items.filter { selection.contains($0.id) } }

    init(url: URL = FileManager.default.homeDirectoryForCurrentUser) {
        showHidden = UserDefaults.standard.bool(forKey: "showHidden")
        viewMode = ViewMode(rawValue: UserDefaults.standard.string(forKey: "viewMode") ?? "") ?? .list
        currentURL = url.standardizedFileURL
        reload()
        startWatching()
    }

    // MARK: - 列表

    func reload() {
        refreshGit()
        if isSearchActive {
            startSearch(debounce: false)
            return
        }
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: currentURL,
                includingPropertiesForKeys: FileItem.resourceKeys,
                options: showHidden ? [] : [.skipsHiddenFiles])
            items = urls.compactMap(FileItem.init(url:))
            applySort()
            let ids = Set(items.map(\.id))
            selection = selection.filter(ids.contains)
        } catch {
            items = []
            selection = []
            errorMessage = "无法读取 \(currentURL.path)：\(error.localizedDescription)"
        }
    }

    private func applySort() {
        let order = sortOrder
        items.sort { a, b in
            // 和资源管理器一样，文件夹永远排在前面
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            for comparator in order {
                switch comparator.compare(a, b) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: continue
                }
            }
            return false
        }
    }

    // MARK: - Git

    /// 当前文件夹所在 git 仓库的分支信息；不在仓库里（或没装 git）时为 nil，相关界面随之隐藏
    private(set) var gitInfo: GitInfo?
    /// 正在进行的 git 操作（显示在状态栏）
    private(set) var gitBusy: String?
    /// 上一次 git 操作的结果提示，几秒后自动消失
    private(set) var gitNotice: String?
    @ObservationIgnored private var gitRefreshing = false
    @ObservationIgnored private var gitRefreshPending = false
    @ObservationIgnored private var gitNoticeTask: Task<Void, Never>?

    /// 重新读取分支信息。git 命令在后台运行；短时间内多次调用会合并成一次。
    func refreshGit() {
        let directory = currentURL.path
        // 先用“往上找 .git”快速判断，不在仓库里就不用启动 git
        guard let root = Git.findRoot(from: directory) else {
            gitInfo = nil
            return
        }
        if gitInfo?.root != root { gitInfo = nil }   // 换了仓库，别显示上一个仓库的分支
        if gitRefreshing {
            gitRefreshPending = true
            return
        }
        gitRefreshing = true
        Task {
            let info = await Task.detached { Git.info(for: directory) }.value
            gitRefreshing = false
            if gitRefreshPending {
                gitRefreshPending = false
                refreshGit()
            } else if currentURL.path == directory {
                gitInfo = info
            }
        }
    }

    /// 拉取当前分支
    func gitPull() {
        guard let git = gitInfo else { return }
        runGit("正在拉取…", in: git.root) { root in
            Git.pull(in: root)
        } done: { [weak self] result in
            guard let self else { return }
            if result.ok {
                let upToDate = result.output.localizedCaseInsensitiveContains("up to date")
                    || result.output.contains("最新")
                showGitNotice(upToDate ? "已经是最新" : "拉取完成")
            } else {
                errorMessage = "拉取失败：\n\(result.output)" + Self.pullHint(for: result.output)
            }
        }
    }

    /// 切换到本地分支
    func gitSwitch(to branch: String) {
        guard let git = gitInfo, branch != git.branch || git.isDetached else { return }
        runGit("正在切换到 \(branch)…", in: git.root) { root in
            Git.switchBranch(branch, in: root)
        } done: { [weak self] result in
            self?.finishSwitch(result, name: branch)
        }
    }

    /// 切换到只在远程有的分支（会在本地建一个同名分支）
    func gitSwitch(toRemote branch: GitRemoteBranch) {
        guard let git = gitInfo else { return }
        runGit("正在切换到 \(branch.localName)…", in: git.root) { root in
            Git.switchToRemoteBranch(branch, in: root)
        } done: { [weak self] result in
            self?.finishSwitch(result, name: branch.localName)
        }
    }

    /// 把远程仓库地址拷贝到剪贴板
    func copyGitRemoteURL(_ remote: GitRemote) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(remote.url, forType: .string)
        showGitNotice("已拷贝远程地址")
    }

    private func finishSwitch(_ result: GitResult, name: String) {
        if result.ok {
            showGitNotice("已切换到 \(name)")
        } else {
            errorMessage = "切换分支失败：\n\(result.output)"
                + "\n\n如果提示有未提交的改动会被覆盖，请先提交或暂存这些改动，再切换。"
        }
    }

    private func runGit(_ message: String, in root: String,
                        _ work: @escaping @Sendable (String) -> GitResult,
                        done: @escaping @MainActor (GitResult) -> Void) {
        guard gitBusy == nil else { return }
        gitBusy = message
        gitNotice = nil
        Task {
            let result = await Task.detached { work(root) }.value
            gitBusy = nil
            done(result)
            reload()   // 文件可能变了；reload 里也会重新读取分支信息
        }
    }

    private func showGitNotice(_ text: String) {
        gitNotice = text
        gitNoticeTask?.cancel()
        gitNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.gitNotice = nil }
        }
    }

    /// 根据 git 的报错补一句人话
    private static func pullHint(for output: String) -> String {
        let text = output.lowercased()
        if text.contains("could not read username") || text.contains("authentication failed")
            || text.contains("permission denied") || text.contains("terminal prompts disabled") {
            return "\n\n这台电脑还没有登录这个远程仓库。请先在终端里配置好登录（令牌或 SSH 密钥），应用不会经手密码。"
        }
        if text.contains("not possible to fast-forward") || text.contains("diverging") || text.contains("divergent") {
            return "\n\n本地和远程各自有新的提交，需要合并。应用只做不会产生冲突的拉取，这种情况请在终端里处理。"
        }
        if text.contains("would be overwritten") {
            return "\n\n有未提交的改动会被覆盖，请先提交或暂存这些改动，再拉取。"
        }
        if text.contains("could not resolve host") || text.contains("unable to access") || text.contains("timed out") {
            return "\n\n连不上远程仓库，请检查网络。"
        }
        return ""
    }

    // MARK: - 搜索

    /// 在当前文件夹和它的所有子文件夹里按名称查找。边找边显示，可以随时被新的搜索打断。
    private func startSearch(debounce: Bool) {
        searchTask?.cancel()
        isSearching = true
        renamingPath = nil
        let root = currentURL
        let words = searchQueryWords
        let includeHidden = showHidden
        searchTask = Task { [weak self] in
            // 连续打字时等一小会儿再搜，避免每敲一个字都从头搜一遍
            if debounce { try? await Task.sleep(for: .milliseconds(250)) }
            if Task.isCancelled { return }
            let worker = Task.detached(priority: .userInitiated) { [weak self] in
                await Self.search(root: root, words: words, includeHidden: includeHidden) { [weak self] found in
                    await self?.showSearchResults(found, final: false, truncated: false)
                }
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if Task.isCancelled { return }
            self?.showSearchResults(result.items, final: true, truncated: result.truncated)
        }
    }

    private func showSearchResults(_ found: [FileItem], final: Bool, truncated: Bool) {
        guard isSearchActive, !Task.isCancelled else { return }
        items = found
        applySort()
        if final {
            isSearching = false
            searchTruncated = truncated
            let ids = Set(items.map(\.id))
            selection = selection.filter(ids.contains)
        }
    }

    private func endSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        searchTruncated = false
        reload()
    }

    /// 清空搜索框但不触发重新读取（调用方接下来会自己读取）
    private func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        searchTruncated = false
        suppressSearchUpdate = true
        searchText = ""
        suppressSearchUpdate = false
    }

    /// 搜索时某一项所在的位置（相对当前文件夹）；不在搜索、或它就在当前文件夹里时为 nil
    func searchLocation(of item: FileItem) -> String? {
        guard isSearchActive else { return nil }
        let parent = item.url.deletingLastPathComponent().path
        let root = currentURL.path
        guard parent != root else { return nil }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return parent.hasPrefix(prefix) ? String(parent.dropFirst(prefix.count)) : parent
    }

    /// 从搜索结果跳到某一项所在的文件夹，并选中它
    func showInEnclosingFolder(_ ids: Set<String>) {
        guard let first = items.first(where: { ids.contains($0.id) }) else { return }
        let folder = first.url.deletingLastPathComponent()
        clearSearch()
        if folder == currentURL { reload() } else { navigate(to: folder) }
        selection = ids.filter { URL(fileURLWithPath: $0).deletingLastPathComponent().path == folder.path }
    }

    /// 名称里包含所有关键词（不分大小写）才算匹配。不进入 .app 这类包的内部；
    /// 没有开“显示隐藏文件”时，隐藏的文件和文件夹（连同里面的内容）都跳过。
    nonisolated private static func search(
        root: URL, words: [String], includeHidden: Bool,
        progress: @Sendable ([FileItem]) async -> Void
    ) async -> (items: [FileItem], truncated: Bool) {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden { options.insert(.skipsHiddenFiles) }
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil, options: options, errorHandler: { _, _ in true })
        else { return ([], false) }

        var found: [FileItem] = []
        var lastReport = Date()
        var reported = 0
        var visited = 0
        while let url = enumerator.nextObject() as? URL {
            visited += 1
            if visited % 256 == 0, Task.isCancelled { return (found, false) }
            let name = url.lastPathComponent
            let matches = words.allSatisfy {
                name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            if matches, let item = FileItem(url: url) {
                found.append(item)
                if found.count >= searchResultLimit { return (found, true) }
            }
            // 大文件夹要搜很久：每隔一小段时间把已经找到的先显示出来
            if found.count > reported, Date().timeIntervalSince(lastReport) > 0.3 {
                await progress(found)
                reported = found.count
                lastReport = Date()
            }
        }
        return (found, false)
    }

    private func startWatching() {
        watcher = DirectoryWatcher(url: currentURL) { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    // MARK: - 导航

    func navigate(to target: URL, recordHistory: Bool = true) {
        let url = target.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            errorMessage = "路径不存在：\(url.path)"
            return
        }
        guard isDir.boolValue else {
            // 输入的是文件：进入它所在的文件夹并选中它
            navigate(to: url.deletingLastPathComponent(), recordHistory: recordHistory)
            selection = [url.path]
            return
        }
        guard url != currentURL else { return }
        if recordHistory {
            backStack.append(currentURL)
            forwardStack.removeAll()
        }
        clearSearch()   // 换了文件夹，上一个文件夹里的搜索就结束了
        currentURL = url
        selection = []
        renamingPath = nil
        reload()
        startWatching()
    }

    func navigate(toPath text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded)
            : currentURL.appendingPathComponent(expanded)
        navigate(to: url)
    }

    func goBack() {
        guard let url = backStack.popLast() else { return }
        forwardStack.append(currentURL)
        navigate(to: url, recordHistory: false)
    }

    func goForward() {
        guard let url = forwardStack.popLast() else { return }
        backStack.append(currentURL)
        navigate(to: url, recordHistory: false)
    }

    func goUp() {
        guard canGoUp else { return }
        let child = currentURL.path
        navigate(to: currentURL.deletingLastPathComponent())
        selection = [child]
    }

    // MARK: - 打开

    func open(_ item: FileItem) {
        if item.isDirectory {
            navigate(to: item.url)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    func open(ids: Set<String>) {
        let targets = items.filter { ids.contains($0.id) }
        if targets.count == 1 {
            open(targets[0])
        } else {
            // 多选时只打开文件，避免一次跳进多个文件夹
            targets.filter { !$0.isDirectory }.forEach { NSWorkspace.shared.open($0.url) }
        }
    }

    func openSelection() { open(ids: selection) }

    // MARK: - 新建

    func newFile() { create(baseName: "未命名", ext: "txt", directory: false) }
    func newFolder() { create(baseName: "未命名文件夹", ext: nil, directory: true) }

    private func create(baseName: String, ext: String?, directory: Bool) {
        renamingPath = nil
        clearSearch()   // 新建的项目在当前文件夹里，退出搜索才能看到它并给它改名
        for n in 1...999 {
            let stem = n == 1 ? baseName : "\(baseName) \(n)"
            let name = ext.map { "\(stem).\($0)" } ?? stem
            let url = currentURL.appendingPathComponent(name)
            // mkdir / O_EXCL 都是原子操作：已存在时返回 EEXIST，绝不会覆盖已有文件
            let result: Int32
            if directory {
                result = mkdir(url.path, 0o755)
            } else {
                let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                if fd >= 0 { close(fd) }
                result = fd >= 0 ? 0 : -1
            }
            if result == 0 {
                reload()
                selection = [url.path]
                renamingPath = url.path   // 创建后立刻进入重命名，和资源管理器一致
                return
            }
            if errno != EEXIST {
                errorMessage = "无法在此创建\(directory ? "文件夹" : "文件")：\(String(cString: strerror(errno)))"
                return
            }
        }
        errorMessage = "同名文件太多，请先重命名一些。"
    }

    // MARK: - 重命名 / 删除

    func beginRename() {
        guard selection.count == 1, let id = selection.first else { return }
        renamingPath = id
    }

    func commitRename(_ item: FileItem, to newName: String) {
        guard renamingPath == item.id else { return }
        renamingPath = nil
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != item.name else { return }
        guard !name.contains("/"), !name.contains(":") else {
            errorMessage = "名称不能包含“/”或“:”。"
            return
        }
        let dest = item.url.deletingLastPathComponent().appendingPathComponent(name)
        // 只改大小写时目标路径“已存在”（APFS 默认不区分大小写），允许这种情况
        if FileManager.default.fileExists(atPath: dest.path),
           name.lowercased() != item.name.lowercased() {
            errorMessage = "已存在名为“\(name)”的项目。"
            return
        }
        do {
            try FileManager.default.moveItem(at: item.url, to: dest)
            reload()
            selection = [dest.standardizedFileURL.path]
        } catch {
            errorMessage = "重命名失败：\(error.localizedDescription)"
        }
    }

    func cancelRename() { renamingPath = nil }

    func trashSelection() {
        // 正在地址栏或重命名框里输入时，不响应 ⌘⌫
        if renamingPath != nil || NSApp.keyWindow?.firstResponder is NSText { return }
        var failed: [String] = []
        for item in selectedItems {
            do { try FileManager.default.trashItem(at: item.url, resultingItemURL: nil) }
            catch { failed.append(item.name) }
        }
        reload()
        if !failed.isEmpty {
            errorMessage = "以下项目未能移到废纸篓：\(failed.joined(separator: "、"))"
        }
    }

    // MARK: - 拷贝 / 粘贴 / 移到这里

    /// 正在进行的耗时操作（显示在状态栏）
    private(set) var busyMessage: String?

    func copySelection() {
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        FileClipboard.write(urls)
    }

    /// 复制（⌘D）：不经过剪贴板，直接在当前文件夹里生成“xxx 副本”
    func duplicateSelection() {
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        copy(urls, into: currentURL)
    }

    func selectAll() {
        selection = Set(items.map(\.id))
    }

    /// 粘贴（⌘V）：把剪贴板里的文件复制到当前文件夹。重名时自动改名为“xxx 副本”。
    func paste() {
        let urls = FileClipboard.fileURLs
        guard !urls.isEmpty else { return }
        copy(urls, into: currentURL)
    }

    /// 移到这里（⌥⌘V）：把剪贴板里的文件移动到当前文件夹，和访达的做法一样。可以撤销。
    func pasteMoving() {
        let urls = FileClipboard.fileURLs
        guard !urls.isEmpty else { return }
        if move(urls, into: currentURL) {
            FileClipboard.clear()   // 原位置已经没有这些文件了，剪贴板里的地址作废
            selection = Set(lastMove.map(\.to.path))
        }
    }

    /// 在后台把项目复制进 folder
    private func copy(_ urls: [URL], into folder: URL) {
        guard busyMessage == nil else {
            errorMessage = "上一次复制还没完成，请稍后再试。"
            return
        }
        busyMessage = "正在复制 \(urls.count) 项…"
        Task {
            // 大文件复制可能很久，放到后台做，界面不卡住
            let result = await Task.detached { Self.copyItems(urls, into: folder) }.value
            busyMessage = nil
            if currentURL == folder {
                reload()
                selection = Set(result.created)
            }
            if !result.problems.isEmpty { errorMessage = result.problems.joined(separator: "\n") }
        }
    }

    nonisolated private static func copyItems(_ urls: [URL], into folder: URL) -> (created: [String], problems: [String]) {
        let fm = FileManager.default
        var created: [String] = []
        var problems: [String] = []
        for source in urls {
            let name = source.lastPathComponent
            if folder.path == source.path || folder.path.hasPrefix(source.path + "/") {
                problems.append("“\(name)”不能复制到它自己里面。")
                continue
            }
            let destination = uniqueDestination(for: source, in: folder)
            do {
                try fm.copyItem(at: source, to: destination)
                created.append(destination.standardizedFileURL.path)
            } catch {
                problems.append("“\(name)”复制失败：\(error.localizedDescription)")
            }
        }
        return (created, problems)
    }

    /// 目标位置没有同名项目就用原名，否则依次尝试“xxx 副本”“xxx 副本 2”…
    nonisolated private static func uniqueDestination(for source: URL, in folder: URL) -> URL {
        let fm = FileManager.default
        let original = folder.appendingPathComponent(source.lastPathComponent)
        guard fm.fileExists(atPath: original.path) else { return original }
        let ext = source.pathExtension
        let base = source.deletingPathExtension().lastPathComponent
        var n = 1
        while true {
            let stem = n == 1 ? "\(base) 副本" : "\(base) 副本 \(n)"
            let candidate = folder.appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    // MARK: - 拖拽移动

    /// 上一次拖拽移动的记录（原位置 → 新位置），用于撤销
    private(set) var lastMove: [(from: URL, to: URL)] = []
    var canUndoMove: Bool { !lastMove.isEmpty }

    /// 把拖过来的项目移进 folder。不会覆盖同名项目，也不允许把文件夹移进它自己里面。
    @discardableResult
    func move(_ dropped: [URL], into folder: URL) -> Bool {
        let fm = FileManager.default
        let folder = folder.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { return false }

        var seen = Set<String>()
        let sources = dropped.filter(\.isFileURL).map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }

        var moved: [(from: URL, to: URL)] = []
        var problems: [String] = []
        for source in sources {
            let name = source.lastPathComponent
            if source.deletingLastPathComponent().path == folder.path { continue }   // 本来就在这个文件夹里
            if folder.path == source.path || folder.path.hasPrefix(source.path + "/") {
                problems.append("“\(name)”不能移到它自己里面。")
                continue
            }
            let destination = folder.appendingPathComponent(name)
            if fm.fileExists(atPath: destination.path) {
                problems.append("“\(folder.lastPathComponent)”里已经有名为“\(name)”的项目，未移动。")
                continue
            }
            do {
                try fm.moveItem(at: source, to: destination)
                moved.append((source, destination))
                QuickAccessStore.shared.replace(source.path, with: destination.path)
            } catch {
                problems.append("“\(name)”移动失败：\(error.localizedDescription)")
            }
        }
        if !moved.isEmpty { lastMove = moved }
        reload()
        if !problems.isEmpty { errorMessage = problems.joined(separator: "\n") }
        return !moved.isEmpty
    }

    /// 开始拖动某一项时携带的内容：它在多选里就带上整个选择，否则只带它自己
    func dragPayload(for item: FileItem) -> DraggedFiles {
        let paths = selection.contains(item.id) && selection.count > 1 ? selectedItems.map(\.id) : [item.id]
        let payload = DraggedFiles(paths: paths, primary: item.id)
        ViewDragOut.lastPayload = payload
        return payload
    }

    /// 拖到某个文件夹上松手
    @discardableResult
    func drop(_ payloads: [DraggedFiles], into folder: URL) -> Bool {
        return drop(urls: payloads.flatMap(\.paths).map { URL(fileURLWithPath: $0) }, into: folder)
    }

    /// 拖放的统一入口。和访达一样：同一个磁盘上是移动，跨磁盘（如 U 盘）是复制。
    @discardableResult
    func drop(urls: [URL], into folder: URL) -> Bool {
        let targetVolume = Self.volumeID(of: folder)
        var sameDisk: [URL] = []
        var otherDisk: [URL] = []
        for url in urls {
            if let a = Self.volumeID(of: url), let b = targetVolume, !a.isEqual(b) {
                otherDisk.append(url)
            } else {
                sameDisk.append(url)
            }
        }
        var accepted = false
        if !sameDisk.isEmpty { accepted = move(sameDisk, into: folder) }
        if !otherDisk.isEmpty {
            copy(otherDisk, into: folder)
            accepted = true
        }
        return accepted
    }

    /// 从访达拖到列表的行与行之间或空白处：放进当前文件夹
    func drop(providers: [NSItemProvider], into folder: URL) {
        Task {
            let urls = await FileURLData.load(from: providers)
            if !urls.isEmpty { drop(urls: urls, into: folder) }
        }
    }

    private static func volumeID(of url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    /// 把上一次拖拽移动的项目放回原处
    func undoLastMove() {
        let fm = FileManager.default
        var problems: [String] = []
        for (from, to) in lastMove.reversed() {
            if fm.fileExists(atPath: from.path) {
                problems.append("原位置已经有“\(from.lastPathComponent)”，未放回。")
                continue
            }
            do {
                try fm.moveItem(at: to, to: from)
                QuickAccessStore.shared.replace(to.path, with: from.path)
            } catch {
                problems.append("“\(from.lastPathComponent)”放回失败：\(error.localizedDescription)")
            }
        }
        lastMove = []
        reload()
        if !problems.isEmpty { errorMessage = problems.joined(separator: "\n") }
    }

    // MARK: - 侧边栏 / 快捷访问

    /// 点击侧边栏条目：文件夹就进入，文件（或 .app 等包）就用默认应用打开
    func openFromSidebar(_ path: String) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            errorMessage = "“\(path)”已不存在。可以右键把它从快捷访问移除。"
            return
        }
        let url = URL(fileURLWithPath: path)
        if isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: path) {
            navigate(to: url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// 把选中的项目加入快捷访问；没有选中时加入当前文件夹
    func addSelectionToQuickAccess() {
        let paths = selectedItems.map(\.id)
        QuickAccessStore.shared.add(paths.isEmpty ? [currentURL.path] : paths)
    }

    // MARK: - 其他

    func revealInFinder() {
        let urls = selectedItems.map(\.url)
        if urls.isEmpty {
            NSWorkspace.shared.open(currentURL)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }

    func copyPaths() {
        let paths = selectedItems.map(\.url.path)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.isEmpty ? currentURL.path : paths.joined(separator: "\n"),
                                       forType: .string)
    }

    func openInTerminal() {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([currentURL], withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}
