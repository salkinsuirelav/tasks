import Foundation
import AppKit
import SwiftUI
import ApplicationServices
import ScreenCaptureKit
import ImageIO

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
    var windowID: CGWindowID? = nil
    /// Name des Bildschirms (nur gesetzt, wenn mehrere Bildschirme da sind, z. B. iPad/Sidecar).
    var screenName: String? = nil

    var searchText: String { (appName + " " + title).lowercased() }
}

/// Merkt sich die Reihenfolge, in der Apps zuletzt aktiv waren (MRU).
final class AppTracker {
    static let shared = AppTracker()
    private(set) var order: [pid_t] = []
    /// Zeitpunkt der letzten Aktivierung pro App.
    private(set) var lastActive: [pid_t: TimeInterval] = [:]

    func start() {
        if let front = NSWorkspace.shared.frontmostApplication { touch(front.processIdentifier) }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.touch(app.processIdentifier)
            // Fokussiertes Fenster merken, sobald die App vorne ist (zweiter Versuch für langsame Apps).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { WindowMRU.shared.touchFocused() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { WindowMRU.shared.touchFocused() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.order.removeAll { $0 == app.processIdentifier }
            self?.lastActive[app.processIdentifier] = nil
        }
    }

    func touch(_ pid: pid_t) {
        order.removeAll { $0 == pid }
        order.insert(pid, at: 0)
        lastActive[pid] = Date().timeIntervalSinceReferenceDate
    }

    func rank(_ pid: pid_t) -> Int { order.firstIndex(of: pid) ?? Int.max }
    func time(_ pid: pid_t) -> TimeInterval { lastActive[pid] ?? 0 }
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
            for w in windows {
                items.append(SwitchItem(app: app, appName: name, icon: icon, title: w.title,
                                        window: w.element, minimized: w.minimized, inMode: inMode,
                                        windowID: w.id, screenName: w.minimized ? nil : screenName(for: w.frame)))
            }
        }

        // Reihenfolge = zuletzt benutzt. Jedes Element bekommt einen Zeitpunkt:
        // - Fenster, die Modus fokussiert gesehen hat: dieser Zeitpunkt.
        // - Wurde die App danach erneut aktiviert, ohne dass Modus das Fenster lesen konnte
        //   (z. B. ATAS über CrossOver/Wine, langsame Apps, Apps ohne lesbare Fenster),
        //   bekommt ihr vorderstes Fenster bzw. der App-Eintrag den Aktivierungszeitpunkt.
        // Gleichstand: Stapelreihenfolge auf dem Bildschirm, dann zuletzt aktive App.
        let z = zOrder()
        let mru = WindowMRU.shared
        var newestWin: [pid_t: TimeInterval] = [:]
        for it in items {
            let pid = it.app.processIdentifier
            newestWin[pid] = max(newestWin[pid] ?? 0, mru.time(it.windowID))
        }
        var seenApp: Set<pid_t> = []
        var times: [TimeInterval] = []
        for it in items {
            let pid = it.app.processIdentifier
            var t = mru.time(it.windowID)
            if !seenApp.contains(pid) {
                // Erstes (vorderstes) Element der App.
                seenApp.insert(pid)
                let appT = AppTracker.shared.time(pid)
                if appT > (newestWin[pid] ?? 0) + 0.5 { t = max(t, appT) }
            }
            times.append(t)
        }
        func key(_ i: Int) -> (TimeInterval, Int, Int) {
            let it = items[i]
            return (-times[i],
                    it.windowID.flatMap { z[$0] } ?? Int.max,
                    AppTracker.shared.rank(it.app.processIdentifier))
        }
        let order = items.indices.sorted { a, b in
            let ka = key(a), kb = key(b)
            return ka != kb ? ka < kb : a < b
        }
        return order.map { items[$0] }
    }

    struct AXWin {
        let element: AXUIElement
        let title: String
        let minimized: Bool
        let id: CGWindowID?
        let frame: CGRect?
    }

    /// Fenster-Stapel auf dem Bildschirm, vorderstes zuerst.
    private static func zOrder() -> [CGWindowID: Int] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [:] }
        var map: [CGWindowID: Int] = [:]
        for (i, w) in list.enumerated() {
            if let n = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value { map[n] = i }
        }
        return map
    }

    private static func axWindows(of pid: pid_t) -> [AXWin] {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
              let wins = value as? [AXUIElement] else { return [] }

        var result: [AXWin] = []
        for w in wins {
            let subrole = attr(w, kAXSubroleAttribute) as? String
            // Nur echte Fenster, keine Paletten/Popover.
            if let s = subrole, s != (kAXStandardWindowSubrole as String) && s != (kAXDialogSubrole as String) { continue }
            let title = (attr(w, kAXTitleAttribute) as? String) ?? ""
            let minimized = (attr(w, kAXMinimizedAttribute) as? Bool) ?? false
            result.append(AXWin(element: w, title: title, minimized: minimized, id: windowID(w), frame: frame(w)))
        }
        return result
    }

    /// Fenster-Nummer des Fensterservers (für die Vorschau), über die private, stabile AX-Funktion.
    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindowFn: GetWindowFn? = {
        guard let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let s = dlsym(h, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(s, to: GetWindowFn.self)
    }()

    static func windowID(_ w: AXUIElement) -> CGWindowID? {
        guard let f = getWindowFn else { return nil }
        var id: CGWindowID = 0
        return f(w, &id) == .success && id != 0 ? id : nil
    }

    private static func frame(_ w: AXUIElement) -> CGRect? {
        guard let p = attr(w, kAXPositionAttribute), let z = attr(w, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(z) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(z as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    /// AX-Koordinaten (oben links) → Bildschirm. Nur bei mehreren Bildschirmen interessant.
    private static func screenName(for frame: CGRect?) -> String? {
        let screens = NSScreen.screens
        guard screens.count > 1, let f = frame, let primary = screens.first else { return nil }
        let center = CGPoint(x: f.midX, y: f.midY)
        for s in screens {
            let r = s.frame
            let ax = CGRect(x: r.minX, y: primary.frame.maxY - r.maxY, width: r.width, height: r.height)
            if ax.contains(center) { return s == primary ? nil : s.localizedName }
        }
        return nil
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
        if let id = item.windowID { WindowMRU.shared.touch(id) }
    }
}

/// Reihenfolge, in der Fenster zuletzt benutzt wurden (vorderstes zuerst).
final class WindowMRU {
    static let shared = WindowMRU()
    private var lastUsed: [CGWindowID: TimeInterval] = [:]

    func touch(_ id: CGWindowID) {
        lastUsed[id] = Date().timeIntervalSinceReferenceDate
        if lastUsed.count > 500, let oldest = lastUsed.min(by: { $0.value < $1.value })?.key {
            lastUsed[oldest] = nil
        }
    }

    func time(_ id: CGWindowID?) -> TimeInterval {
        guard let id else { return 0 }
        return lastUsed[id] ?? 0
    }

    /// Das gerade fokussierte Fenster der vordersten App als „zuletzt benutzt“ merken.
    func touchFocused() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.4)
        guard let raw = WindowCollector.attr(el, kAXFocusedWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID(),
              let id = WindowCollector.windowID(raw as! AXUIElement) else { return }
        touch(id)
    }
}

// MARK: - Zustand des offenen Switchers

final class SwitcherModel: ObservableObject {
    @Published var all: [SwitchItem] = []
    @Published var query: String = ""
    @Published var selection: Int = 0
    @Published var previews: [CGWindowID: NSImage] = [:]
    var showPreview = true
    var previewAllowed = true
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
        HStack(alignment: .top, spacing: 10) {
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

            Text("Tab/Pfeile: wählen · 1–9, 0: direkt springen · Tippen: suchen · Esc: abbrechen")
                .font(.caption2).foregroundStyle(.tertiary)
                .padding(.horizontal, 10).padding(.bottom, 4)
        }
        .frame(width: 520)
        if model.showPreview {
            preview.frame(width: 460, height: max(model.listHeight + 60, 300))
        }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
    }

    @ViewBuilder private var preview: some View {
        let item = model.selected
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.18))
            if let item, let id = item.windowID, let img = model.previews[id] {
                Image(nsImage: img).resizable().interpolation(.high).antialiased(true).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(10)
            } else if let item {
                VStack(spacing: 10) {
                    Image(nsImage: item.icon).resizable().frame(width: 72, height: 72)
                    if !model.previewAllowed {
                        Text("Vorschau braucht die Freigabe\n„Screen & System Audio Recording“")
                            .font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    } else if item.minimized {
                        Text("Minimiert").font(.caption).foregroundStyle(.secondary)
                    } else if item.window == nil {
                        Text("Kein Fenster offen").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let item {
                VStack {
                    Spacer()
                    HStack(spacing: 6) {
                        Text(item.title.isEmpty ? item.appName : item.title).lineLimit(1)
                        if let s = item.screenName {
                            Label(s, systemImage: "display").labelStyle(.titleAndIcon)
                        }
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(10)
                }
            }
        }
    }

    private func row(_ item: SwitchItem, idx: Int, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: item.icon).resizable().frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title.isEmpty ? item.appName : item.title)
                    .font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Text(item.window == nil ? "\(item.appName) · kein Fenster"
                     : item.screenName.map { "\(item.appName) · \($0)" } ?? item.appName)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if item.minimized { Image(systemName: "minus.square").foregroundStyle(.secondary) }
            if item.app.isHidden { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
            if item.inMode { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
            if item.screenName != nil { Image(systemName: "ipad.landscape").foregroundStyle(.secondary) }
            if idx < 10 {
                Text(idx == 9 ? "0" : "\(idx + 1)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .frame(width: 20, height: 20)
                    .background((selected ? Color.white : Color.primary).opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous))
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
                    if let d = Int(String(c)), d >= 0, d <= 9 {
                        let idx = d == 0 ? 9 : d - 1
                        if idx < model.visible.count {
                            model.selection = idx
                            commit()
                        }
                    } else if c.isLetter || c == " " || c == "." || c == "-" {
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
        WindowMRU.shared.touchFocused()
        model.all = WindowCollector.collect(settings: settings, mode: mode)
        model.query = ""
        let n = model.all.count
        model.listHeight = CGFloat(max(1, min(n, 11))) * 44
        model.selection = n > 1 ? (back ? n - 1 : 1) : 0
        model.showPreview = settings.showPreview
        // Apples Statusabfrage ist bei selbst signierten Apps oft falsch → einfach probieren.
        model.previewAllowed = PreviewCache.shared.lastOK ?? true
        model.previews = PreviewCache.shared.cached
        isOpen = true
        if model.showPreview { loadPreviews() }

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

    /// Vorschaubilder holen: zuerst das gewählte Fenster, dann der Rest.
    private func loadPreviews() {
        let selectedID = model.selected?.windowID
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Mit Stage Manager liefert macOS Fenster aus der Seitenleiste gekippt und winzig.
        // Live nur, was sicher „normal“ auf einem Bildschirm liegt; sonst das scharfe Bild von der letzten Benutzung.
        var trusted: [CGWindowID: Bool] = [:]
        for it in model.all {
            guard let id = it.windowID else { continue }
            trusted[id] = !PreviewCache.stageManagerOn || it.app.processIdentifier == frontPID || it.screenName != nil
        }
        let ids = model.all.compactMap { $0.minimized ? nil : $0.windowID }
        let ordered = (selectedID.map { [$0] } ?? []) + ids.filter { $0 != selectedID }
        Task { @MainActor in
            let ok = await PreviewCache.shared.refreshContent()
            self.model.previewAllowed = ok
            guard ok else { return }
            for id in ordered.prefix(24) {
                guard self.isOpen else { return }
                if let img = await PreviewCache.shared.capture(id, live: trusted[id] ?? true) {
                    self.model.previews[id] = img
                }
            }
        }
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

// MARK: - Vorschau (ScreenCaptureKit, braucht „Screen & System Audio Recording“)

/// Läuft praktisch nur vom Hauptthread aus (Switcher öffnet auf dem Main-Runloop).
final class PreviewCache {
    static let shared = PreviewCache()
    private(set) var cached: [CGWindowID: NSImage] = [:]
    private var windows: [CGWindowID: SCWindow] = [:]

    /// nil = noch nie probiert, true/false = letzter Versuch.
    private(set) var lastOK: Bool?
    private var loggedError = false

    @discardableResult
    func refreshContent() async -> Bool {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        } catch {
            if !loggedError {
                Log.write("Vorschau: SCShareableContent fehlgeschlagen (preflight=\(CGPreflightScreenCaptureAccess())): \(error)")
                loggedError = true
            }
            lastOK = false
            return false
        }
        if lastOK != true { Log.write("Vorschau: Bildschirmaufnahme funktioniert (\(content.windows.count) Fenster)") }
        lastOK = true
        loggedError = false
        var map: [CGWindowID: SCWindow] = [:]
        for w in content.windows { map[w.windowID] = w }
        windows = map
        return true
    }

    static var stageManagerOn: Bool {
        (CFPreferencesCopyAppValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString) as? Bool) ?? false
    }

    /// Nimmt das aktive Fenster der vordersten App scharf auf (läuft im Hintergrund alle paar Sekunden
    /// und nach jedem App-Wechsel). Das ist die Quelle für Fenster, die Stage Manager gerade kippt.
    func captureFocused() async {
        WindowMRU.shared.touchFocused()
        guard lastOK != false, Store.shared.config.switcher.showPreview, !Switcher.shared.isOpen,
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        guard let raw = WindowCollector.attr(appEl, kAXFocusedWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID(),
              let id = WindowCollector.windowID(raw as! AXUIElement) else { return }
        if windows[id] == nil { await refreshContent() }
        _ = await capture(id, live: true)
    }

    private var timer: Timer?
    func startBackground() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
            Task { @MainActor in await PreviewCache.shared.captureFocused() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { _ in
            // Kurz warten, bis die Wechsel-Animation (Stage Manager) vorbei ist.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                Task { @MainActor in await PreviewCache.shared.captureFocused() }
            }
        }
    }

    func capture(_ id: CGWindowID, live: Bool) async -> NSImage? {
        if !live { return cached[id] }
        guard let w = windows[id], w.frame.width > 1, w.frame.height > 1 else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let cfg = SCStreamConfiguration()
        // Retina-scharf: bis zu 2 Pixel pro Punkt, max. ~1800×1400 px.
        // Breite auf ein Vielfaches von 16 runden, Höhe exakt aus dem Seitenverhältnis →
        // sonst passt die Zeilenlänge nicht und das Bild wird schräg verzerrt.
        let aspect = w.frame.height / w.frame.width
        let pxScale = min(2, 1800 / w.frame.width, 1400 / w.frame.height)
        let width = max(16, Int(w.frame.width * pxScale) / 16 * 16)
        let height = max(2, Int((CGFloat(width) * aspect).rounded()) / 2 * 2)
        cfg.width = width
        cfg.height = height
        cfg.scalesToFit = true
        cfg.preservesAspectRatio = true
        cfg.captureResolution = .best
        cfg.ignoreShadowsSingleWindow = true
        cfg.showsCursor = false
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else { return nil }
        // Größe in Punkten (Pixel / 2), damit SwiftUI das Bild Retina-scharf zeichnet.
        let img = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        cached[id] = img
        return img
    }
}
