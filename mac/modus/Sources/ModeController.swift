import Foundation
import AppKit
import SwiftUI
import Carbon.HIToolbox

/// Wechselt zwischen Modi: Dock tauschen, Apps starten/ausblenden, Kurzbefehl ausführen.
final class ModeController {
    static let shared = ModeController()
    private var previousModeID: UUID?
    private let hud = HUD()

    func activate(_ mode: Mode) {
        let store = Store.shared
        if store.config.activeModeID != mode.id {
            previousModeID = store.config.activeModeID
        }
        store.config.activeModeID = mode.id

        DockController.apply(apps: mode.apps, autohide: mode.autohide)

        if mode.launchApps {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            cfg.addsToRecentItems = false
            for app in mode.apps where !app.path.hasSuffix("Finder.app") {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: cfg)
            }
        }

        if mode.quitOthers {
            let keep = Set((mode.apps + mode.keepRunning).map { $0.path })
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                guard let path = app.bundleURL?.path else { continue }
                if keep.contains(path) || app.bundleIdentifier == "com.apple.finder" { continue }
                if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { continue }
                // Normales Beenden wie ⌘Q: Apps mit ungesicherten Änderungen fragen nach.
                let ok = app.terminate()
                Log.write("Beende \(app.localizedName ?? path) → \(ok)")
            }
        } else if mode.hideOthers {
            let keep = Set(mode.apps.map { $0.path })
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                guard let path = app.bundleURL?.path else { continue }
                if keep.contains(path) || app.bundleIdentifier == "com.apple.finder" { continue }
                if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { continue }
                app.hide()
            }
        }

        let shortcut = mode.shortcutName.trimmingCharacters(in: .whitespaces)
        if !shortcut.isEmpty {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["run", shortcut]
            try? p.run()
        }

        hud.show(title: mode.name, symbol: mode.symbol)
        NotificationCenter.default.post(name: .modusModeChanged, object: nil)
    }

    func activate(index: Int) {
        let modes = Store.shared.config.modes
        guard index >= 0, index < modes.count else { return }
        activate(modes[index])
    }

    /// Zwischen den letzten zwei Modi hin und her.
    func toggleLast() {
        let modes = Store.shared.config.modes
        if let prev = previousModeID, let m = modes.first(where: { $0.id == prev }) {
            activate(m)
        } else if let current = Store.shared.config.activeModeID,
                  let other = modes.first(where: { $0.id != current }) {
            activate(other)
        }
    }

    func restoreOriginalDock() {
        guard let original = Store.shared.config.originalDock else { return }
        DockController.apply(apps: original, autohide: .unchanged)
        Store.shared.config.activeModeID = nil
        hud.show(title: "Original-Dock", symbol: "arrow.uturn.backward")
        NotificationCenter.default.post(name: .modusModeChanged, object: nil)
    }
}

extension Notification.Name {
    static let modusModeChanged = Notification.Name("modusModeChanged")
}

// MARK: - Globale Kurzbefehle (Carbon, braucht keine Rechte)

/// ⌃⌥1 … ⌃⌥9 = Modus 1–9, ⌃⌥0 = zwischen den letzten zwei Modi wechseln.
final class HotKeys {
    static let shared = HotKeys()
    private var refs: [EventHotKeyRef?] = []
    private var handler: EventHandlerRef?

    private let digitKeyCodes: [Int] = [
        kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
        kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
    ]

    func register() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let n = Int(hk.id)
            DispatchQueue.main.async {
                if n == 0 { ModeController.shared.toggleLast() } else { ModeController.shared.activate(index: n - 1) }
            }
            return noErr
        }, 1, &spec, nil, &handler)

        let mods = UInt32(controlKey | optionKey)
        for (n, code) in digitKeyCodes.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x4D4F4455), id: UInt32(n)) // 'MODU'
            RegisterEventHotKey(UInt32(code), mods, id, GetApplicationEventTarget(), 0, &ref)
            refs.append(ref)
        }
    }
}

// MARK: - Kleines Einblend-Fenster beim Wechsel

final class HUD {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(title: String, symbol: String) {
        let view = NSHostingView(rootView: HUDView(title: title, symbol: symbol))
        view.frame = NSRect(x: 0, y: 0, width: 220, height: 140)

        let panel = self.panel ?? {
            let p = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .statusBar
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            return p
        }()
        self.panel = panel
        panel.contentView = view
        panel.setContentSize(view.frame.size)
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - 110, y: f.minY + f.height * 0.22))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak panel] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                panel?.animator().alphaValue = 0
            }, completionHandler: { panel?.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }
}

private struct HUDView: View {
    let title: String
    let symbol: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 40, weight: .medium))
            Text(title).font(.system(size: 17, weight: .semibold))
        }
        .frame(width: 220, height: 140)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
