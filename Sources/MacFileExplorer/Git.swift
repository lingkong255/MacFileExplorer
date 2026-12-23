import Foundation

/// git 相关的全部逻辑：调用系统里的 git 命令并解析输出。
///
/// 这个文件故意不依赖任何界面代码（不引入 AppKit / SwiftUI），
/// 命令和输出格式在 Windows 上完全一样，将来做 Windows 版可以照着移植。
/// 登录凭据、SSH 密钥都用系统里 git 自己的配置，应用不经手密码。
struct GitInfo: Equatable, Sendable {
    /// 仓库根目录
    var root: String
    /// 当前分支名；没有检出分支（游离 HEAD）时是提交的短编号
    var branch: String
    /// 没有检出任何分支
    var isDetached: Bool
    /// 当前分支有没有对应的远程分支（没有就不能直接拉取）
    var hasUpstream: Bool
    /// 本地比远程多 / 少几个提交（以上次和远程通信时为准）
    var ahead: Int
    var behind: Int
    /// 本地分支
    var localBranches: [String]
    /// 只在远程有、本地还没有的分支
    var remoteBranches: [GitRemoteBranch]
    /// 远程仓库（名字和地址）；当前分支对应的那个排在最前
    var remotes: [GitRemote]
}

struct GitRemote: Equatable, Hashable, Sendable {
    /// 远程的名字，如 origin
    var name: String
    /// 拉取用的地址
    var url: String
}

struct GitRemoteBranch: Equatable, Hashable, Sendable {
    /// 带远程名的全称，如 origin/dev
    var fullName: String
    /// 切换后本地分支的名字，如 dev
    var localName: String
}

struct GitResult: Sendable {
    var ok: Bool
    var output: String
}

enum Git {
    /// 从 directory 往上找仓库根目录（含 .git 的那一层）。只查文件是否存在，不启动 git，很快。
    static func findRoot(from directory: String) -> String? {
        let fm = FileManager.default
        var url = URL(fileURLWithPath: directory).standardizedFileURL
        while true {
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.path }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return nil }
            url = parent
        }
    }

    /// 读取 directory 所在仓库的分支信息。不在仓库里、或者这台电脑没装 git 时返回 nil。
    static func info(for directory: String) -> GitInfo? {
        guard let root = findRoot(from: directory), executable != nil else { return nil }

        var branch = ""
        var detached = false
        let symbolic = run(["symbolic-ref", "--short", "-q", "HEAD"], in: root)
        if symbolic.ok, !symbolic.output.isEmpty {
            branch = symbolic.output
        } else {
            let head = run(["rev-parse", "--short", "HEAD"], in: root)
            guard head.ok, !head.output.isEmpty else { return nil }
            branch = head.output
            detached = true
        }

        var hasUpstream = false
        var ahead = 0, behind = 0
        if !detached {
            let counts = run(["rev-list", "--left-right", "--count", "HEAD...@{upstream}"], in: root)
            let parts = counts.output.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if counts.ok, parts.count == 2 {
                hasUpstream = true
                ahead = parts[0]
                behind = parts[1]
            }
        }

        var locals: [String] = []
        var remotes: [GitRemoteBranch] = []
        let refs = run(["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes"], in: root)
        if refs.ok {
            for line in refs.output.split(separator: "\n").map(String.init) {
                if line.hasPrefix("refs/heads/") {
                    locals.append(String(line.dropFirst("refs/heads/".count)))
                } else if line.hasPrefix("refs/remotes/") {
                    let full = String(line.dropFirst("refs/remotes/".count))   // origin/dev
                    guard let slash = full.firstIndex(of: "/") else { continue }
                    let local = String(full[full.index(after: slash)...])
                    if local == "HEAD" || local.isEmpty { continue }
                    remotes.append(GitRemoteBranch(fullName: full, localName: local))
                }
            }
        }
        // 本地已经有同名分支的远程分支不用再列出来
        let localSet = Set(locals)
        var seen = Set<String>()
        remotes = remotes.filter { !localSet.contains($0.localName) && seen.insert($0.localName).inserted }

        return GitInfo(root: root, branch: branch, isDetached: detached, hasUpstream: hasUpstream,
                       ahead: ahead, behind: behind, localBranches: locals, remoteBranches: remotes,
                       remotes: remoteList(in: root, branch: detached ? nil : branch))
    }

    /// 远程仓库列表。`git remote -v` 每个远程输出两行（fetch / push），这里取 fetch 那行的地址。
    private static func remoteList(in root: String, branch: String?) -> [GitRemote] {
        let listing = run(["remote", "-v"], in: root)
        guard listing.ok else { return [] }
        var remotes: [GitRemote] = []
        for line in listing.output.split(separator: "\n") where line.hasSuffix("(fetch)") {
            // 格式：名字<Tab>地址 (fetch)
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let url = parts[1].dropLast("(fetch)".count).trimmingCharacters(in: .whitespaces)
            if !url.isEmpty { remotes.append(GitRemote(name: String(parts[0]), url: url)) }
        }
        // 当前分支跟踪的远程排最前
        if let branch {
            let tracked = run(["config", "--get", "branch.\(branch).remote"], in: root)
            if tracked.ok, let index = remotes.firstIndex(where: { $0.name == tracked.output }), index > 0 {
                remotes.insert(remotes.remove(at: index), at: 0)
            }
        }
        return remotes
    }

    /// 拉取。只做“快进”：本地没有新提交时把远程的新提交接上来。
    /// 本地和远程各有新提交时会失败并说明原因，不会自动合并，避免在应用里制造出冲突。
    static func pull(in root: String) -> GitResult {
        run(["pull", "--ff-only"], in: root, timeout: 300)
    }

    /// 切换到本地分支。有未提交的改动且会被覆盖时 git 会拒绝，不会丢东西。
    static func switchBranch(_ name: String, in root: String) -> GitResult {
        run(["switch", name], in: root, timeout: 120)
    }

    /// 切换到一个只在远程有的分支：在本地建同名分支并跟踪它
    static func switchToRemoteBranch(_ branch: GitRemoteBranch, in root: String) -> GitResult {
        run(["switch", "--track", branch.fullName], in: root, timeout: 120)
    }

    // MARK: - 运行 git

    /// git 程序的位置；没装时为 nil。
    /// macOS 的 /usr/bin/git 只是个占位程序，没装开发者工具时运行它会弹出安装对话框，所以先确认装了再用。
    static let executable: String? = {
        let fm = FileManager.default
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] where fm.isExecutableFile(atPath: path) {
            return path
        }
        if fm.isExecutableFile(atPath: "/usr/bin/git"), developerToolsInstalled { return "/usr/bin/git" }
        return nil
    }()

    private static var developerToolsInstalled: Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["-p"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    @discardableResult
    static func run(_ arguments: [String], in directory: String, timeout: TimeInterval = 20) -> GitResult {
        guard let executable else { return GitResult(ok: false, output: "没有找到 git。") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-C", directory] + arguments
        var environment = ProcessInfo.processInfo.environment
        // 应用没有终端：需要输入用户名密码时让 git 直接报错，而不是一直等下去
        environment["GIT_TERMINAL_PROMPT"] = "0"
        // 不为只读的查询去抢仓库的锁，避免和终端里正在进行的 git 操作互相妨碍
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            return GitResult(ok: false, output: "无法运行 git：\(error.localizedDescription)")
        }
        // 网络不通时拉取可能一直卡住，超时就结束它
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return GitResult(ok: process.terminationStatus == 0, output: text)
    }
}
