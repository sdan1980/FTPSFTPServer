import AppKit
import SwiftUI
import Darwin
import ServerCore

/// 基于 flock 的单实例锁，防止同时打开多个应用副本抢占配置与端口
final class SingleInstanceLock {
    private var lockFD: Int32 = -1

    func tryAcquire() -> Bool {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("FTPSFTPServer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        let lockPath = dir.appendingPathComponent("instance.lock").path

        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return true }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        self.lockFD = fd
        return true
    }

    func release() {
        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            close(lockFD)
            lockFD = -1
        }
    }

    deinit {
        release()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let instanceLock = SingleInstanceLock()
    private let viewModel = AppViewModel()
    private var isSystemPoweringOff = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !instanceLock.tryAcquire() {
            // 已有实例运行：唤起原实例并安静退出当前副本
            if let bundleID = Bundle.main.bundleIdentifier {
                let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
                others.first?.activate(options: [.activateIgnoringOtherApps])
            }
            NSApp.terminate(nil)
            return
        }

        setupMainMenu()
        setupStatusBar()
        setupMainWindow()

        viewModel.onMenuBarNeedsUpdate = { [weak self] status, snapshot in
            self?.updateStatusItemAppearance(status: status, snapshot: snapshot)
        }
        viewModel.onOpenMainWindow = { [weak self] in
            self?.popover?.performClose(nil)
            self?.showMainWindow()
        }
        viewModel.onBeforeModalAlert = { [weak self] in
            self?.popover?.performClose(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        viewModel.onLanguageChanged = { [weak self] in
            self?.setupMainMenu()
        }

        // P1-3: 监听系统休眠唤醒与关机通知（关机时不弹确认框阻塞系统关机）
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(
            self,
            selector: #selector(handleSystemDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        wsCenter.addObserver(
            self,
            selector: #selector(handleSystemWillPowerOff(_:)),
            name: NSWorkspace.willPowerOffNotification,
            object: nil
        )

        showMainWindow()
    }

    @objc private func handleSystemDidWake(_ notification: Notification) {
        viewModel.handleSystemWake()
    }

    @objc private func handleSystemWillPowerOff(_ notification: Notification) {
        isSystemPoweringOff = true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 系统关机/注销时不弹窗阻塞，直接优雅停止服务退出
        if !isSystemPoweringOff && viewModel.shouldConfirmBeforeQuit() {
            let active = viewModel.coordinator.tracker.activeCount()
            popover?.performClose(nil)
            NSApp.activate(ignoringOtherApps: true)

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.plural(
                active,
                zh: "当前仍有 \(active) 个设备正在连接",
                enSingular: "1 Device Still Connected",
                enPlural: "\(active) Devices Still Connected"
            )
            alert.informativeText = L10n.t(
                "退出应用将停止所有 FTP / SFTP 服务并中断正在传输的文件，确定要退出吗？",
                "Quitting will stop all FTP / SFTP services and interrupt active file transfers. Are you sure you want to quit?"
            )
            alert.addButton(withTitle: L10n.t("停止并退出", "Stop & Quit"))
            alert.addButton(withTitle: L10n.t("取消", "Cancel"))
            if alert.runModal() != .alertFirstButtonReturn {
                return .terminateCancel
            }
        }
        viewModel.coordinator.stop()
        instanceLock.release()
        return .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        viewModel.persistCurrentConfigSilently()
        viewModel.coordinator.stop()
        instanceLock.release()
    }

    // MARK: - 主窗口（关闭时保留菜单栏后台运行）

    private func setupMainWindow() {
        let hosting = NSHostingController(rootView: MainDashboardView(viewModel: viewModel))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "FTP & SFTP Server"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 900, height: 620)
        window.center()
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.mainWindow = window
    }

    private func showMainWindow() {
        if mainWindow == nil {
            setupMainWindow()
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // 关闭主窗口时隐藏到菜单栏继续运行；用户点击“退出”才会彻底结束进程
        sender.orderOut(nil)
        return false
    }

    // MARK: - 菜单栏常驻图标 + Popover（兼容 macOS 11+）

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "externaldrive.connected.to.line.below", accessibilityDescription: "FTP & SFTP Server") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "FTP"
            }
            button.imagePosition = .imageLeading
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        self.statusItem = item

        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = NSHostingController(rootView: MenuBarPopoverView(viewModel: viewModel))
        self.popover = pop
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let pop = popover, let button = statusItem?.button else { return }
        if pop.isShown {
            pop.performClose(sender)
        } else {
            // P1-4: 仅弹出菜单栏 Popover，不强行 NSApp.activate 抢占用户当前工作窗口焦点
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func updateStatusItemAppearance(status: ServiceStatus, snapshot: TrafficSnapshot) {
        guard let button = statusItem?.button else { return }
        if status.isRunning {
            let totalSpeed = snapshot.downloadSpeedBps + snapshot.uploadSpeedBps
            if totalSpeed >= 1024 {
                button.title = " " + compactSpeed(totalSpeed)
            } else if snapshot.activeConnections.count > 0 {
                button.title = " (\(snapshot.activeConnections.count))"
            } else {
                button.title = " ON"
            }
        } else {
            button.title = ""
        }
    }

    private func compactSpeed(_ bps: Double) -> String {
        if bps < 1024 * 1024 {
            return String(format: "%.0fK/s", bps / 1024.0)
        } else {
            return String(format: "%.1fM/s", bps / (1024.0 * 1024.0))
        }
    }

    // MARK: - 标准 macOS 菜单栏（支持 Cmd+C / Cmd+V / Cmd+Q 等快捷键）

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.t("打开主窗口", "Open Main Window"), action: #selector(menuOpenMainWindow), keyEquivalent: "0")

        // 语言切换子菜单
        let langMenuItem = NSMenuItem(title: L10n.t("语言 / Language", "Language / 语言"), action: nil, keyEquivalent: "")
        let langSubmenu = NSMenu(title: L10n.t("语言", "Language"))
        for lang in AppLanguage.allCases {
            let item = NSMenuItem(title: lang.menuDisplayName, action: #selector(menuSelectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lang.rawValue
            item.state = (viewModel.appLanguage == lang) ? .on : .off
            langSubmenu.addItem(item)
        }
        langMenuItem.submenu = langSubmenu
        appMenu.addItem(langMenuItem)

        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: L10n.t("退出 FTP & SFTP Server", "Quit FTP & SFTP Server"), action: #selector(menuQuitApp), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: L10n.t("编辑", "Edit"))
        editMenu.addItem(withTitle: L10n.t("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.t("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.t("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.t("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuSelectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let lang = AppLanguage(rawValue: raw) else { return }
        viewModel.setLanguage(lang)
    }

    @objc private func menuOpenMainWindow() {
        showMainWindow()
    }

    @objc private func menuQuitApp() {
        viewModel.requestQuitApp()
    }
}

// MARK: - 入口点

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
