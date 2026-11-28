import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var engine: SwitchEngine!
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var mainWindow: NSWindow?
    private var cancellable: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        engine = SwitchEngine()
        setupStatusItem()
        setupMainWindow()
        bindStatusTitle()

        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            updateStatusButton(engine.snapshot)
        }

        popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 345, height: 430)
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                engine: engine,
                onOpenMainWindow: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.showMainWindow()
                },
                onQuitApp: {
                    NSApp.terminate(nil)
                }
            )
        )
    }

    private func setupMainWindow() {
        let rootView = MainWindowView(engine: engine)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "proxy(switch) — 代理切换与 Claude 防封控制台"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.center()
        win.delegate = self
        win.contentViewController = hosting
        self.mainWindow = win
    }

    private func bindStatusTitle() {
        cancellable = engine.$snapshot
            .receive(on: RunLoop.main)
            .sink { [weak self] snap in
                self?.updateStatusButton(snap)
            }
    }

    private func updateStatusButton(_ snap: NetworkSnapshot) {
        guard let button = statusItem.button else { return }
        let dot: String
        switch snap.verdict {
        case .claudeSafe: dot = "🟢"
        case .generalProtected: dot = "🔵"
        case .generalUnprotected: dot = "🟡"
        case .directClean: dot = "⚪"
        case .conflict, .attention: dot = "🔴"
        }
        button.title = "\(dot) \(snap.verdict.shortBadge)"
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            engine.refreshNow()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func showMainWindow() {
        if mainWindow == nil {
            setupMainWindow()
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

let args = CommandLine.arguments
if args.contains("--dump-snapshot") {
    let apps = ProxyCatalog.installedApps()
    let snap = SystemProbe.collect(installedApps: apps, ignoreIdleAntify: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    if let data = try? encoder.encode(snap), let text = String(data: data, encoding: .utf8) {
        print(text)
        exit(0)
    }
    exit(1)
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
