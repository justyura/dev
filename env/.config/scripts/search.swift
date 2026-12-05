import Cocoa
import Carbon
import Darwin

// One keyboard owner even when Option+O repeats while held.
try? FileManager.default.createDirectory(atPath: NSHomeDirectory() + "/.cache/sketchybar",
                                         withIntermediateDirectories: true)
let searchLock = open(NSHomeDirectory() + "/.cache/sketchybar/search.lock", O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
guard searchLock >= 0, flock(searchLock, LOCK_EX | LOCK_NB) == 0 else { exit(1) }

func selectRime() {
    let filter = [kTISPropertyInputSourceID: "im.rime.inputmethod.Squirrel.Hans"] as CFDictionary
    guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
          let source = sources.first else { return }
    TISSelectInputSource(source)
}

class SearchField: NSTextField {
    override var acceptsFirstResponder: Bool { true }
}

class RoundedView: NSView {
    var bgColor: NSColor = .black
    var borderColor: NSColor = .gray
    var cornerRadius: CGFloat = 16
    var borderWidth: CGFloat = 1.5

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                                xRadius: cornerRadius, yRadius: cornerRadius)
        bgColor.setFill()
        path.fill()
        borderColor.setStroke()
        path.lineWidth = borderWidth
        path.stroke()
    }
}

// 在 Orion 里新开一个标签页并切到它。
// 不用 NSWorkspace.open：Orion 处于原生全屏时，外部打开的链接会落在后台标签页，看不到结果；
// 这里在最近用过的 Orion 窗口里开标签页，再用 yabai 切到那个窗口。失败时退回系统默认方式打开。
func openInOrion(_ url: URL) {
    // 超时和回退都在脚本内部：8 秒没完成、权限被拒、Orion 无响应，都退回系统默认方式打开。
    let script = """
    on run argv
        set u to item 1 of argv
        try
            with timeout of 8 seconds
                -- Orion 没在运行时，不能直接 tell application "Orion"：那会用 Apple Event 把它拉起来，
                -- 而 Orion 这样启动会崩溃（下次打开提示「上次启动时检测到了一个问题」）。
                -- 所以先用 open -a 正常启动（和点 Dock 图标一样），等它跑起来再发指令。
                if not (application "Orion" is running) then
                    do shell script "open -a Orion"
                    repeat 50 times
                        if application "Orion" is running then exit repeat
                        delay 0.1
                    end repeat
                    delay 1
                end if
                -- Orion 的 AppleScript 会报告已经关掉的窗口（残留记录），往那里开标签就看不见了。
                -- 所以先问 yabai 哪些 Orion 窗口真实存在（逐个按 id 查得到才算）。Orion 和 yabai 的窗口 id 是同一个编号。
                set realIds to paragraphs of (do shell script "Y=/opt/homebrew/bin/yabai; $Y -m query --windows | /opt/homebrew/bin/jq -r '.[] | select(.app==\\\"Orion\\\") | .id' | while read i; do $Y -m query --windows --window $i >/dev/null 2>&1 && echo $i; done; true")
                set wid to missing value
                tell application "Orion"
                    -- windows 按最近使用排序：第一个真实存在的，就是你最近用的那个
                    repeat with w in windows
                        if realIds contains ((id of w) as text) then
                            set wid to id of w
                            tell w to set current tab to (make new tab with properties {URL:u})
                            exit repeat
                        end if
                    end repeat
                end tell
                if wid is missing value then
                    -- 一个真实的窗口都没有：用 Orion 菜单里的「New Focus Window」开一个专注模式的新窗口
                    -- （没有工具栏和标签栏），再把网址填进去。菜单名按界面语言不同有三种写法。
                    -- 点菜单要「辅助功能」权限：skhd 有，从 ⌥O 启动时可用；点不到就退回普通新窗口。
                    tell application "Orion" to activate
                    set opened to false
                    try
                        tell application "System Events" to tell process "Orion"
                            repeat with m in menu bar items of menu bar 1
                                repeat with label in {"New Focus Window", "打开新的专注窗口", "新的專注模式視窗"}
                                    if exists menu item (label as text) of menu 1 of m then
                                        click menu item (label as text) of menu 1 of m
                                        set opened to true
                                        exit repeat
                                    end if
                                end repeat
                                if opened then exit repeat
                            end repeat
                        end tell
                    end try
                    tell application "Orion"
                        if opened then
                            delay 0.3
                            set URL of current tab of window 1 to u
                        else
                            make new document with properties {URL:u}
                        end if
                    end tell
                end if
                -- 切到那个窗口（会跟着切桌面）；不用 open -a Orion，它可能切到 Orion 的另一个窗口
                if wid is not missing value then
                    do shell script "/opt/homebrew/bin/yabai -m window --focus " & wid & " || open -a Orion"
                end if
            end timeout
        on error
            do shell script "open " & quoted form of u
        end try
    end run
    """
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    task.arguments = ["-e", script, url.absoluteString]
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    // 不等待：osascript 独立跑完，search 立即退出并释放 search.lock。
    // 之前同步 waitUntilExit 时，权限弹窗（可能显示在别的 Space 上）或 Orion 无响应会让
    // search 永久卡住；它持有的锁又使之后每次 ⌥O 都直接退出，表现为搜索彻底卡死。
    try? task.run()
}

class SearchWindow: NSPanel {
    let searchField = SearchField()

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 64),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .mainMenu + 1
        // 在当前 Space 弹出，包括别的应用的原生全屏 Space（Ghostty / Orion / Things 都是全屏）。
        // 不设的话，从全屏应用里按 ⌥O，搜索框不会出现在当前屏幕上。
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false

        // Center on screen, slightly above middle
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let screenFrame = screen.visibleFrame
        let x = screenFrame.origin.x + (screenFrame.width - 620) / 2
        let y = screenFrame.origin.y + (screenFrame.height - 64) / 2 + screenFrame.height * 0.15
        setFrameOrigin(NSPoint(x: x, y: y))

        // Tokyo Night colors
        let bg = NSColor(red: 0x1a/255.0, green: 0x1b/255.0, blue: 0x26/255.0, alpha: 0.97)
        let border = NSColor(red: 0x41/255.0, green: 0x48/255.0, blue: 0x68/255.0, alpha: 1.0)
        let fg = NSColor(red: 0xc0/255.0, green: 0xca/255.0, blue: 0xf5/255.0, alpha: 1.0)
        let blue = NSColor(red: 0x7a/255.0, green: 0xa2/255.0, blue: 0xf7/255.0, alpha: 1.0)
        let placeholderColor = NSColor(red: 0x56/255.0, green: 0x5f/255.0, blue: 0x89/255.0, alpha: 1.0)

        // Rounded container drawn with NSBezierPath (no sharp edges)
        let container = RoundedView(frame: NSRect(x: 0, y: 0, width: 620, height: 64))
        container.bgColor = bg
        container.borderColor = border
        container.cornerRadius = 16
        container.borderWidth = 1.5

        // Prompt icon
        let icon = NSTextField(labelWithString: "❯")
        icon.font = NSFont.monospacedSystemFont(ofSize: 24, weight: .bold)
        icon.frame = NSRect(x: 20, y: 16, width: 30, height: 32)
        icon.isEditable = false
        icon.isBezeled = false
        icon.drawsBackground = false
        icon.textColor = blue

        // Search input
        searchField.frame = NSRect(x: 52, y: 12, width: 548, height: 40)
        searchField.font = NSFont.monospacedSystemFont(ofSize: 26, weight: .regular)
        searchField.isBezeled = false
        searchField.focusRingType = .none
        searchField.drawsBackground = false
        searchField.textColor = fg
        searchField.target = self
        searchField.action = #selector(onSubmit)

        if let cell = searchField.cell as? NSTextFieldCell {
            cell.placeholderAttributedString = NSAttributedString(
                string: "Search...",
                attributes: [
                    .foregroundColor: placeholderColor,
                    .font: NSFont.monospacedSystemFont(ofSize: 26, weight: .regular)
                ]
            )
        }

        container.addSubview(icon)
        container.addSubview(searchField)
        contentView = container
    }

    @objc func onSubmit() {
        // Return used to commit Chinese composition must not launch a search.
        if let editor = searchField.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        let query = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { (NSApp.delegate as? AppDelegate)?.cancel(); return }

        let url: URL?
        if query.contains(".") && !query.contains(" ") {
            let withScheme = query.hasPrefix("http") ? query : "https://\(query)"
            url = URL(string: withScheme)
        } else {
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            url = URL(string: "https://kagi.com/search?q=\(encoded)")
        }

        if let url = url {
            orderOut(nil) // 先收起搜索框，打开标签页要零点几秒
            openInOrion(url)
        }
        (NSApp.delegate as? AppDelegate)?.finish(code: 0)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var window: SearchWindow!
    var ready = false
    var finishing = false
    let previousApp = NSWorkspace.shared.frontmostApplication

    func finish(code: Int32) {
        guard !finishing else { return }
        finishing = true
        (window?.searchField.currentEditor() as? NSTextView)?.unmarkText()
        window?.orderOut(nil)
        exit(code)
    }

    func cancel() {
        previousApp?.activate(options: [])
        finish(code: 1)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = SearchWindow()
        // 让标准编辑快捷键（Cmd+V/C/X/A）能工作
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "Copy",  action: #selector(NSText.copy(_:)),  keyEquivalent: "c")
    editMenu.addItem(withTitle: "Cut",   action: #selector(NSText.cut(_:)),   keyEquivalent: "x")
    editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

    let editMenuItem = NSMenuItem()
    editMenuItem.submenu = editMenu

    let mainMenu = NSMenu()
    mainMenu.addItem(editMenuItem)
    NSApp.mainMenu = mainMenu
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.searchField)
        window.searchField.currentEditor()?.inputContext?.activate()
        selectRime()
        ready = true

        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                // Let Rime cancel its preedit before closing the search panel.
                if (self.window.searchField.currentEditor() as? NSTextView)?.hasMarkedText() == true { return event }
                self.cancel()
                return nil
            }
            return event
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        if ready { finish(code: 1) }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
