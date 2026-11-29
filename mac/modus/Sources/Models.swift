import Foundation

/// Eine App im Dock eines Modus.
struct DockApp: Codable, Hashable, Identifiable {
    var path: String
    var name: String
    var id: String { path }
}

/// Dock-Autohide pro Modus: unverändert lassen, an oder aus.
enum AutohideSetting: String, Codable, CaseIterable, Identifiable {
    case unchanged, on, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .unchanged: return "Unverändert"
        case .on: return "Automatisch ausblenden"
        case .off: return "Immer zeigen"
        }
    }
}

/// Ein Modus = ein Dock-Profil plus optionale Aktionen beim Wechsel.
struct Mode: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var symbol: String = "square.grid.2x2"
    var apps: [DockApp] = []
    /// Apps dieses Modus beim Wechsel starten (im Hintergrund).
    var launchApps: Bool = false
    /// Alle anderen laufenden Apps beim Wechsel ausblenden (Cmd+H), nicht beenden.
    var hideOthers: Bool = false
    var autohide: AutohideSetting = .unchanged
    /// Name eines Apple-Kurzbefehls, der beim Wechsel läuft (z. B. Fokus „Trading“ an).
    var shortcutName: String = ""
    /// Alle anderen Apps beim Wechsel beenden (normal, mit Speichern-Dialog). Nur so verschwinden sie aus dem Dock.
    var quitOthers: Bool = false
    /// Apps, die beim Beenden nie angefasst werden (zusätzlich zu den Modus-Apps, Finder und Modus).
    var keepRunning: [DockApp] = []

    static var defaultKeep: [DockApp] {
        ["/Applications/Claude.app"].filter { FileManager.default.fileExists(atPath: $0) }
            .map { DockApp(path: $0, name: ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")) }
    }

    init(name: String, symbol: String, apps: [DockApp]) {
        self.name = name
        self.symbol = symbol
        self.apps = apps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Modus"
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "square.grid.2x2"
        apps = try c.decodeIfPresent([DockApp].self, forKey: .apps) ?? []
        launchApps = try c.decodeIfPresent(Bool.self, forKey: .launchApps) ?? false
        hideOthers = try c.decodeIfPresent(Bool.self, forKey: .hideOthers) ?? false
        autohide = try c.decodeIfPresent(AutohideSetting.self, forKey: .autohide) ?? .unchanged
        shortcutName = try c.decodeIfPresent(String.self, forKey: .shortcutName) ?? ""
        // Trading: beim ersten Laden mit 0.1.3 andere Apps beenden, Claude bleibt offen.
        quitOthers = try c.decodeIfPresent(Bool.self, forKey: .quitOthers) ?? (name == "Trading")
        keepRunning = try c.decodeIfPresent([DockApp].self, forKey: .keepRunning)
            ?? (name == "Trading" ? Mode.defaultKeep : [])
    }
}

/// Womit der Switcher geöffnet wird.
enum SwitcherTrigger: String, Codable, CaseIterable, Identifiable {
    case commandTab, optionTab, controlTab
    var id: String { rawValue }
    var label: String {
        switch self {
        case .commandTab: return "⌘ Tab (ersetzt Apples Switcher)"
        case .optionTab: return "⌥ Tab"
        case .controlTab: return "⌃ Tab"
        }
    }
}

struct SwitcherSettings: Codable, Hashable {
    var enabled: Bool = true
    var trigger: SwitcherTrigger = .commandTab
    /// Apps ohne offenes Fenster mit anzeigen.
    var showWindowless: Bool = true
    /// Apps des aktiven Modus zuerst.
    var modeAppsFirst: Bool = true
    /// Nur Apps des aktiven Modus zeigen.
    var onlyModeApps: Bool = false
    /// Große Vorschau des gewählten Fensters (braucht Bildschirmaufnahme-Freigabe).
    var showPreview: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        trigger = try c.decodeIfPresent(SwitcherTrigger.self, forKey: .trigger) ?? .commandTab
        showWindowless = try c.decodeIfPresent(Bool.self, forKey: .showWindowless) ?? true
        modeAppsFirst = try c.decodeIfPresent(Bool.self, forKey: .modeAppsFirst) ?? true
        onlyModeApps = try c.decodeIfPresent(Bool.self, forKey: .onlyModeApps) ?? false
        showPreview = try c.decodeIfPresent(Bool.self, forKey: .showPreview) ?? true
    }
}

struct Config: Codable {
    var modes: [Mode] = []
    var activeModeID: UUID?
    var switcher = SwitcherSettings()
    /// Das Dock, wie es vor der ersten Nutzung von Modus war.
    var originalDock: [DockApp]?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modes = try c.decodeIfPresent([Mode].self, forKey: .modes) ?? []
        activeModeID = try c.decodeIfPresent(UUID.self, forKey: .activeModeID)
        switcher = try c.decodeIfPresent(SwitcherSettings.self, forKey: .switcher) ?? SwitcherSettings()
        originalDock = try c.decodeIfPresent([DockApp].self, forKey: .originalDock)
    }
}
