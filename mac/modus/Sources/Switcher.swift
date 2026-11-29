import Foundation
import AppKit
import SwiftUI
import ApplicationServices

// MARK: - Datenmodell

struct SwitchItem: Identifiable {
    let id = UUID()
    let app: NSRunningApplication
    let appName: String
    let icon: NSImage
    let title: String          // Fenstertitel, leer bei Apps ohne Fenster
    let window: AXUIElement?   // nil = App ohne Fenster
    let minimized: Bool
    let inMode: Bool

    var searchText: String { (appName + " " + title).lowercased() }
}

/// Merkt sich die Reihenfolge, in der Apps zuletzt aktiv waren (MRU).
final class AppTracker {
    static let shared = AppTracker()
    private(set) var order: [pid_t] = []

    func start() {
        if let front = NSWorkspace.shared.frontmostApplication { order = [front.processIdentifier] }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.touch(app.processIdentifier)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.order.removeAll { $0 == app.processIdentifier }
        }
    }

    func touch(_ pid: pid_t) {
        order.removeAll { $0 == pid }
        order.insert(pid, at: 0)
    }

    func rank(_ pid: pid_t) -> Int { order.firstIndex(of: pid) ?? Int.max }
}

// MARK: - Fenster einsammeln (Bedienungshilfen-API, keine Bildschirmaufnahme nötig)

enum WindowCollector {
    static func collect(settings: SwitcherSettings, mode: Mode?) -> [SwitchItem] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let modePaths = Set(mode?.apps.map { $0.path } ?? [])

        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated }
            .sorted { AppTracker.shared.rank($0.processIdentifier) < AppTracker.shared.rank($1.processIdentifier) }

        var items: [SwitchItem] = []
        for app in apps {
            let inMode = app.bundleURL.map { modePaths.contains($0.path) } ?? false
            if settings.onlyModeApps && mode != nil && !inMode { continue }

            let name = app.localizedName ?? "App"
            let icon = app.icon ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
            let windows = axWindows(of: app.processIdentifier)

            if windows.isEmpty {
                if settings.showWindowless {
                    items.append(SwitchItem(app: app, appName: name, icon: icon, title: "",
                                            window: nil, minimized: false, inMode: inMode))
                }
                continue
            }
            for (win, title, minimized) in windows {
                items.append(SwitchItem(app: app, appName: name, icon: icon, title: title,
                                        window: win, minimized: minimized, inMode: inMode))
            }
        }

        if settings.modeAppsFirst && mode != nil {
            // Stabil sortieren: Modus-Apps nach vorne, Rest dahinter, MRU bleibt erhalten.
            // Die aktuell aktive App bleibt ganz vorne, damit ein Tab zur vorherigen springt.
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let front = items.filter { $0.app.processIdentifier == frontPID }
            let rest = items.filter { $0.app.processIdentifier != frontPID }
            items = front + rest.filter { $0.inMode } + rest.filter { !$0.inMode }
        }
        return items
    }

    private static func axWindows(of pid: pid_t) -> [(AXUIElement, String, Bool)] {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
              let wins = value as? [AXUIElement] else { return [] }

        var result: [(AXUIElement, String, Bool)] = []
        for w in wins {
            let subrole = attr(w, kAXSubroleAttribute) as? String
            // Nur echte Fenster, keine Paletten/Popover.
            if let s = subrole, s != (kAXStandardWindowSubrole as String) && s != (kAXDialogSubrole as String) { continue }
            let title = (attr(w, kAXTitleAttribute) as? String) ?? ""
            let minimized = (attr(w, kAXMinimizedAttribute) as? Bool) ?? false
            result.append((w, title, minimized))
        }
        return result
    }

    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    static func focus(_ item: SwitchItem) {
        let app = item.app
        if app.isHidden { app.unhide() }
        if let w = item.window {
            if item.minimized {
                AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
        // Über die Bedienungshilfen nach vorne holen: klappt auch aus einer Hintergrund-App
        // (NSRunningApplication.activate wird seit macOS 14 oft ignoriert).
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        _ = app.activate(options: [])
        if let w = item.window {
            // Nach dem Aktivieren nochmal nach vorne holen (manche Apps holen sonst ihr letztes Fenster).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            }
        }
        AppTracker.shared.touch(app.processIdentifier)
    }
}

// MARK: - Zustand des offenen Switchers

final class SwitcherModel: ObservableObject {
    @Published var all: [SwitchItem] = []
    @Published var query: String = ""
    @Published var selection: Int = 0
    /// Höhe der Liste, beim Öffnen aus der Anzahl berechnet (bleibt beim Suchen gleich).
    var listHeight: CGFloat = 44

    var visible: [SwitchItem] {
        let q = query.lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { fuzzy(q, $0.searchText) }
    }

    func move(_ delta: Int) {
        let n = visible.count
        guard n > 0 else { return }
        selection = ((selection + delta) % n + n) % n
    }

    var selected: SwitchItem? {
        let v = visible
        return v.indices.contains(selection) ? v[selection] : nil
    }

    /// Buchstaben müssen in der Reihenfolge vorkommen („tv“ findet „TradingView“).
    private func fuzzy(_ needle: String, _ hay: String) -> Bool {
        if hay.contains(needle) { return true }
        var it = hay.makeIterator()
        for ch in needle where ch != " " {
            var found = false
            while let h = it.next() { if h == ch { found = true; break } }
            if !found { return false }
        }
        return true
    }
}

// MARK: - Oberfläche

struct SwitcherView: View {
    @ObservedObject var model: SwitcherModel
    let modeName: String?

    var body: some View {
        let items = model.visible
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text(model.query.isEmpty ? "Tippen zum Suchen …" : model.query)
                    .foregroundStyle(model.query.isEmpty ? .secondary : .primary)
                Spacer()
                if let m = modeName {
                    Text(m).font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                }
            }
            .font(.system(size: 14))
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)

            if items.isEmpty {
                Text("Nichts gefunden").foregroundStyle(.secondary).padding(14)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                row(item, idx: idx, selected: idx == model.selection).id(idx)
                            }
                        }
                    }
                    .frame(height: model.listHeight)
                    .onChange(of: model.selection) { new in
                        proxy.scrollTo(new, anchor: .center)
                    }
                }
            }

            Text("Tab/Pfeile: wählen · Loslassen: wechseln · Tippen: suchen · Esc: abbrechen")
                .font(.caption2).foregroundStyle(.tertiary)
                .padding(.horizontal, 10).padding(.bottom, 4)
        }
        .padding(8)
        .frame(width: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
    }

    private func row(_ item: SwitchItem, idx: Int, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: item.icon).resizable().frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title.isEmpty ? item.appName : item.title)
                    .font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Text(item.window == nil ? "\(item.appName) · kein Fenster" : item.appName)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if item.minimized { Image(systemName: "minus.square").foregroundStyle(.secondary) }
            if item.app.isHidden { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
            if item.inMode { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
            if idx < 9 {
                Text("\(idx + 1)").font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary).frame(width: 16)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(selected ? Color.accentColor.opacity(0.85) : .clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .foregroundStyle(selected ? Color.white : Color.primary)
    }
}

// MARK: - Steuerung: Tastatur abfangen, Panel zeigen

final class Switcher {
    static let shared = Switcher()

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var panel: NSPanel?
    private let model = SwitcherModel()
    private(set) var isOpen = false
    private var retryTimer: Timer?

    var isRunning: Bool { tap != nil }

    func start() {
        stop()
        let settings = Store.shared.config.switcher
        guard settings.enabled else { NativeSwitcher.setEnabled(true); return }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        guard let t = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                let me = Unmanaged<Switcher>.fromOpaque(refcon!).takeUnretainedValue()
                return me.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            // Noch keine Bedienungshilfen-Freigabe: regelmäßig neu versuchen.
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in self?.start() }
            return
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)

        // Apples eigenen Cmd+Tab nur abschalten, wenn wir ihn ersetzen.
        NativeSwitcher.setEnabled(settings.trigger != .commandTab)
    }

    func stop() {
        retryTimer?.invalidate(); retryTimer = nil
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; source = nil
        NativeSwitcher.setEnabled(true)
    }

    private var triggerFlag: CGEventFlags {
        switch Store.shared.config.switcher.trigger {
        case .commandTab: return .maskCommand
        case .optionTab: return .maskAlternate
        case .controlTab: return .maskControl
        }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let modifierHeld = flags.contains(triggerFlag)

        if type == .flagsChanged {
            if isOpen && !modifierHeld { commit() }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            if keyCode == 48 && modifierHeld { // Tab
                let back = flags.contains(.maskShift)
                if isOpen { model.move(back ? -1 : 1) } else { open(back: back) }
                return nil
            }
            guard isOpen else { return Unmanaged.passUnretained(event) }

            switch keyCode {
            case 53: cancel()                                  // Esc
            case 36, 76: commit()                              // Return
            case 123, 126: model.move(-1)                      // ← ↑
            case 124, 125: model.move(1)                       // → ↓
            case 51:                                           // Backspace
                if !model.query.isEmpty { model.query.removeLast(); model.selection = 0 }
            default:
                if let ch = chars(event), let c = ch.first {
                    if model.query.isEmpty, let d = Int(String(c)), d >= 1, d <= 9 {
                        model.selection = d - 1
                        commit()
                    } else if c.isLetter || c.isNumber || c == " " || c == "." || c == "-" {
                        model.query.append(contentsOf: ch.lowercased())
                        model.selection = 0
                    }
                }
            }
            return nil
        }

        if type == .keyUp && isOpen { return nil }
        return Unmanaged.passUnretained(event)
    }

    private func chars(_ event: CGEvent) -> String? {
        var len = 0
        var buf = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &len, unicodeString: &buf)
        guard len > 0 else { return nil }
        return String(utf16CodeUnits: buf, count: len)
    }

    // MARK: Panel

    private func open(back: Bool) {
        let settings = Store.shared.config.switcher
        let mode = Store.shared.activeMode
        model.all = WindowCollector.collect(settings: settings, mode: mode)
        model.query = ""
        let n = model.all.count
        model.listHeight = CGFloat(max(1, min(n, 11))) * 44
        model.selection = n > 1 ? (back ? n - 1 : 1) : 0
        isOpen = true

        let host = NSHostingView(rootView: SwitcherView(model: model, modeName: mode?.name))
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = host
        let size = host.fittingSize
        if let screen = screenWithMouse() {
            let f = screen.visibleFrame
            panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2 + f.height * 0.08,
                                  width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.hidesOnDeactivate = false
        return p
    }

    private func screenWithMouse() -> NSScreen? {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(loc, $0.frame, false) } ?? NSScreen.main
    }

    private func close() {
        isOpen = false
        panel?.orderOut(nil)
    }

    private func commit() {
        let item = model.selected
        close()
        if let item { WindowCollector.focus(item) }
    }

    private func cancel() { close() }
}

// MARK: - Apples Cmd+Tab ein-/ausschalten (gleiche Methode wie AltTab)

enum NativeSwitcher {
    private typealias SetFn = @convention(c) (Int32, Bool) -> Int32
    private static let fn: SetFn? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let s = dlsym(h, "CGSSetSymbolicHotKeyEnabled") else { return nil }
        return unsafeBitCast(s, to: SetFn.self)
    }()

    /// 1 = Cmd+Tab, 2 = Cmd+Shift+Tab
    static func setEnabled(_ on: Bool) {
        guard let f = fn else { return }
        _ = f(1, on)
        _ = f(2, on)
    }
}
