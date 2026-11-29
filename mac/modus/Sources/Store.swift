import Foundation
import AppKit

/// Lädt und speichert die Konfiguration als JSON unter
/// ~/Library/Application Support/Modus/config.json
final class Store: ObservableObject {
    static let shared = Store()

    @Published var config: Config {
        didSet { save() }
    }

    let fileURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Modus", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("config.json")

        if let data = try? Data(contentsOf: fileURL),
           let cfg = try? JSONDecoder().decode(Config.self, from: data) {
            config = cfg
        } else {
            config = Store.firstRunConfig()
            save()
        }
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(config) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    var activeMode: Mode? {
        guard let id = config.activeModeID else { return nil }
        return config.modes.first { $0.id == id }
    }

    /// Erststart: aktuelles Dock sichern, daraus „Normal“ machen,
    /// „Trading“ als schlanke Vorlage mit gefundenen Trading-Apps.
    private static func firstRunConfig() -> Config {
        var cfg = Config()
        let current = DockController.currentApps()
        cfg.originalDock = current

        var normal = Mode(name: "Normal", symbol: "house", apps: current)
        normal.autohide = .unchanged

        var trading = Mode(name: "Trading", symbol: "chart.line.uptrend.xyaxis", apps: tradingGuess(current))
        trading.hideOthers = true
        trading.quitOthers = true
        trading.keepRunning = Mode.defaultKeep
        trading.launchApps = false

        cfg.modes = [normal, trading]
        cfg.activeModeID = normal.id
        return cfg
    }

    /// Sucht typische Trading-Apps (Parallels/CrossOver für ATAS, TradingView, Journal …).
    private static func tradingGuess(_ current: [DockApp]) -> [DockApp] {
        let keywords = ["atas", "rithmic", "tradingview", "parallels", "crossover", "trading journal", "journal", "whisky"]
        var found: [DockApp] = []
        let dirs = ["/Applications", NSHomeDirectory() + "/Applications"]
        for dir in dirs {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let lower = item.lowercased()
                if keywords.contains(where: { lower.contains($0) }) {
                    let path = dir + "/" + item
                    found.append(DockApp(path: path, name: (item as NSString).deletingPathExtension))
                }
            }
        }
        // Browser aus dem aktuellen Dock mitnehmen (Charts, News).
        let browsers = ["zen", "safari", "chrome", "arc", "brave", "firefox"]
        for app in current where browsers.contains(where: { app.name.lowercased().contains($0) }) {
            if !found.contains(app) { found.insert(app, at: 0) }
        }
        if found.isEmpty { found = Array(current.prefix(3)) }
        return found
    }
}
