# MacFileExplorer — 给 AI 助手的项目说明

macOS 上的文件浏览器，类似 Windows 资源管理器。原生 SwiftUI 应用，界面文字和代码注释都用中文。
功能和快捷键见 [README.md](README.md)，改了行为要同步更新那里的表格。

## 编译和运行

```bash
./build.sh && open build/MacFileExplorer.app
```

- 重新运行前先结束旧进程：`pkill -f MacFileExplorer.app/Contents/MacOS`
- `build.sh` 做三件事：`swift build -c release`、把可执行文件和 `Info.plist` 拼成 `build/MacFileExplorer.app`、临时签名。
- 没有测试。编译通过只说明代码能编译，不说明界面行为正确。

## 环境限制

- **只装了命令行工具，没有 Xcode。** 不能用 `xcodebuild`、不能用 Xcode 工程。
- **不要写 `@State`。** 新 SDK 里它是宏，宏插件只随 Xcode 提供。用 `@ViewState`（`Views.swift` 里的 `typealias ViewState = SwiftUI.State`）。
- 目标系统 macOS 14+，swift-tools 5.10，Swift 5 语言模式。现有的几条 Sendable 警告（`TableDragOut.swift`）是已知的，不用处理。
- **界面行为助手自己验证不了**：这台机器上没有截屏权限，也不能模拟鼠标键盘。每次改完界面，要列出具体该试什么，请用户确认。
- 用户通过 RustDesk 远程操作，快捷键不一定能传过来。每个功能都要有菜单项或右键菜单入口，不能只有快捷键。

## 代码结构

都在 `Sources/MacFileExplorer/`：

| 文件 | 内容 |
|---|---|
| `MacFileExplorerApp.swift` | 入口、菜单栏命令 |
| `BrowserModel.swift` | 全部状态和文件操作（导航、新建、重命名、拷贝、移动、搜索、撤销） |
| `Views.swift` | 主窗口、地址栏和搜索框、侧边栏、列表视图、右键菜单、状态栏 |
| `GridView.swift` | 图标视图和缩略图 |
| `BlankAreaMenu.swift` | 列表空白处的右键菜单、空格预览、拖出前的准备（AppKit 事件监听） |
| `DragDrop.swift` | 拖拽携带的内容 `DraggedFiles` |
| `Git.swift` | git 逻辑：调用系统的 `git` 命令并解析输出。不依赖界面代码，便于将来移植到 Windows 版 |
| `TableDragOut.swift` | 让列表和图标视图能把文件拖到访达 / 桌面 |
| `QuickLook.swift`、`QuickAccess.swift`、`Clipboard.swift`、`FileItem.swift` | 快速查看、快捷访问、剪贴板、文件条目 |

`FileItem.id` 是文件的完整路径，选择、重命名、拖拽都靠它对应。

## 踩过的坑（不要重蹈）

- **不要替换列表表格的数据源（dataSource）。** 试过，SwiftUI 的行右键菜单会整个失效。
- **空表格上不能挂 `.onInsert`。** 往没有行的表格里拖东西，SwiftUI 内部数组越界，应用崩溃。所以 `FileTableView` 里行是 `if !model.items.isEmpty` 才生成的，空文件夹的拖入由覆盖层接收。
- **SwiftUI 的 `Table` 在空白处右键不会触发 `contextMenu(forSelectionType:)`。** 空白处的菜单由 `BlankAreaMenu.swift` 用 AppKit 弹出。两处菜单内容要保持一致。
- **SwiftUI 的拖拽不会写出 `public.file-url`，表格默认也不允许拖到应用外。** 这两点靠 `TableDragOut.swift` 里的运行时子类和方法替换解决，改拖拽相关代码前先读懂那个文件的注释。
- **`DraggedFiles` 的几种表示形式顺序不能随便调。** 访达取第一种，顺序错了拖出去的文件内容会是内部清单。
- 自定义拖拽类型 `local.mcode.macfileexplorer.dragged-files` 在 `Info.plist` 里声明过，改名要两边一起改。
- 工具栏里东西太多会被挤进 » 溢出菜单，所以地址栏和搜索框单独占一行，不放工具栏。

排查拖拽问题时有用的办法：拖一次之后读 `NSPasteboard(name: .drag)` 看实际写出了什么；崩溃报告在 `~/Library/Logs/DiagnosticReports/MacFileExplorer-*.ips`。

## 行为约定

- **文件操作按访达的习惯，不按 Windows 的。** 文件没有剪切：⌘C 拷贝、⌘V 粘贴（复制）、⌥⌘V 移到这里、⌘D 复制出副本。拖拽时同一磁盘是移动，跨磁盘是复制。
- **绝不覆盖已有文件。** 重名时改名为“xxx 副本”，或者拒绝并提示。新建用原子操作（`O_EXCL` / `mkdir`）。
- 删除一律是移到废纸篓，不做永久删除。
- 耗时操作（复制、搜索）放后台，状态栏显示进度。

## 提交

- 分支 `main`，远程名是 `MacFileExplorer`（不是 `origin`）。
- **只有用户明确说“提交”才提交**，说“推送”才推送。
- 提交信息用 [Conventional Commits](https://www.conventionalcommits.org/zh-hans/) 风格：`<类型>(<可选范围>): <说明>`。
  - 类型用英文小写：`feat` 新功能、`fix` 修复、`docs` 文档、`refactor` 重构（不改行为）、`perf` 性能、`style` 格式、`build` 构建脚本和配置、`chore` 杂项。
  - 说明用中文，一句话讲清做了什么，结尾不加句号。例：`feat(search): 在当前文件夹和子文件夹里按名称搜索`、`fix(drag): 修复往空文件夹拖入时崩溃`。
  - 需要解释原因或细节时，空一行后写正文。不兼容的改动在类型后加 `!`，并在正文里写 `BREAKING CHANGE: …`。
  - 一次提交只做一类事；功能和无关的文档改动分开提交。
- `.idea/`、`.vscode/` 不提交。
