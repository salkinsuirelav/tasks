import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = Store.shared
        AppTracker.shared.start()
        HotKeys.shared.register()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()
        NotificationCenter.default.addObserver(forName: .modusModeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.updateIcon()
        }

        Permissions.promptIfNeeded()
        Switcher.shared.start()
        PreviewCache.shared.startBackground()

        // Beim allerersten Start gleich die Einstellungen zeigen.
        if !UserDefaults.standard.bool(forKey: "didOnboard") {
            UserDefaults.standard.set(true, forKey: "didOnboard")
            openSettings()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Apples Cmd+Tab immer zurückgeben.
        Switcher.shared.stop()
        NativeSwitcher.setEnabled(true)
    }

    private func updateIcon() {
        let symbol = Store.shared.activeMode?.symbol ?? "dock.rectangle"
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Modus")
            ?? NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: "Modus")
        img?.isTemplate = true
        statusItem.button?.image = img
        statusItem.button?.toolTip = "Modus: " + (Store.shared.activeMode?.name ?? "–")
    }

    // Menü bei jedem Öffnen neu aufbauen.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let header = NSMenuItem(title: "Modus wechseln", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        for (i, mode) in Store.shared.config.modes.enumerated() {
            let item = NSMenuItem(title: mode.name, action: #selector(pickMode(_:)), keyEquivalent: i < 9 ? "\(i + 1)" : "")
            item.keyEquivalentModifierMask = [.control, .option]
            item.target = self
            item.tag = i
            item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
            item.state = Store.shared.config.activeModeID == mode.id ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let sw = Store.shared.config.switcher
        let status = !sw.enabled ? "Switcher: aus"
            : Switcher.shared.isRunning ? "Switcher: aktiv (\(sw.trigger.label))"
            : "Switcher: wartet auf Bedienungshilfen-Freigabe"
        let st = NSMenuItem(title: status, action: Switcher.shared.isRunning ? nil : #selector(openAX), keyEquivalent: "")
        st.target = self
        menu.addItem(st)

        menu.addItem(.separator())
        add(menu, "Einstellungen …", #selector(openSettingsAction), ",")
        add(menu, "Original-Dock wiederherstellen", #selector(restoreDock), "")
        menu.addItem(.separator())
        add(menu, "Modus beenden", #selector(quit), "q")
    }

    private func add(_ menu: NSMenu, _ title: String, _ sel: Selector, _ key: String) {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        menu.addItem(i)
    }

    @objc private func pickMode(_ sender: NSMenuItem) { ModeController.shared.activate(index: sender.tag) }
    @objc private func openAX() { Permissions.openAccessibility() }
    @objc private func restoreDock() { ModeController.shared.restoreOriginalDock() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openSettingsAction() { openSettings() }

    private func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Modus"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

// Auch bei kill/Absturz-nahen Signalen Apples Cmd+Tab zurückgeben.
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        NativeSwitcher.setEnabled(true)
        exit(0)
    }
    src.resume()
    signalSources.append(src)
}

let nsApp = NSApplication.shared
let appDelegate = AppDelegate()
nsApp.delegate = appDelegate
nsApp.setActivationPolicy(.accessory)
nsApp.run()
