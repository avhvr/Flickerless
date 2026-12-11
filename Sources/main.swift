//
//  main.swift
//  Flickerless
//

import AppKit
import SwiftUI
import AVFoundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    let enforcer = Enforcer()
    let grabber = FrameGrabber()
    let viewState = ViewState()
    private var statusItem: NSStatusItem?
    private var statusMenuLine: NSMenuItem?
    private var window: NSWindow?
    private var observer: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let url = Bundle.main.url(forResource: "MenuIcon@2x", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            image.size = NSSize(width: 18, height: 18)
            image.isTemplate = true          // follows light/dark menu bar
            image.accessibilityDescription = "Flickerless"
            item.button?.image = image
        } else {
            item.button?.image = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Flickerless")
        }
        let menu = NSMenu()
        let line = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
        line.isEnabled = false
        menu.addItem(line)
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Flickerless…", action: #selector(showWindow), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        let reapply = NSMenuItem(title: "Re-apply now", action: #selector(reapply), keyEquivalent: "r")
        reapply.target = self
        menu.addItem(reapply)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
        statusMenuLine = line

        enforcer.start()

        // Keep the menu's first line in sync with the camera state.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateMenuLine() }
        updateMenuLine()

        if !launchedAsLoginItem() { showWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    private func launchedAsLoginItem() -> Bool {
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == AEEventID(kAEOpenApplication),
           event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            return true
        }
        // SMAppService login items do not always carry the Apple Event; treat a launch
        // within 3 minutes of login/boot as a login launch.
        return ProcessInfo.processInfo.systemUptime < 180
    }

    private func updateMenuLine() {
        guard let line = statusMenuLine else { return }
        if let problem = enforcer.problem {
            line.title = problem
        } else if let raw = enforcer.reportedRaw {
            line.title = "\(enforcer.connectedName ?? "Camera"): \(PowerLine.label(for: raw))"
                + (enforcer.enforce ? " (kept at \(enforcer.target.label))" : "")
        } else {
            line.title = "Looking for the camera…"
        }
    }

    @objc func reapply() {
        enforcer.connect(reason: "re-apply from menu")
    }

    @objc func showWindow() {
        if window == nil {
            let hosting = NSHostingView(rootView: ContentView(enforcer: enforcer, grabber: grabber, ui: viewState))
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "Flickerless"
            w.contentView = hosting
            w.isReleasedWhenClosed = false
            w.center()
            observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                              object: w, queue: .main) { [weak self] _ in
                // Don't keep the camera light on after the window is closed.
                self?.grabber.stop()
                NSApp.setActivationPolicy(.accessory)
            }
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

if let code = CLI.run(CommandLine.arguments) {
    exit(code)
}

let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
