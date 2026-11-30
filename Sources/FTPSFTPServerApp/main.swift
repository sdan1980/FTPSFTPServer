import AppKit
import SwiftUI
import ServerCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let viewModel = AppViewModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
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

        showMainWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.coordinator.stop()
    }

    // MARK: - 主窗口（关闭时保留菜单栏后台运行）

    private func setupMainWindow() {
        let hosting = NSHostingController(rootView: MainDashboardView(viewModel: viewModel))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "FTP & SFTP Server"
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
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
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
        appMenu.addItem(withTitle: "打开主窗口", action: #selector(menuOpenMainWindow), keyEquivalent: "0")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出 FTP & SFTP Server", action: #selector(menuQuitApp), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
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
