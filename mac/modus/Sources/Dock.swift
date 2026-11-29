import Foundation
import AppKit

/// Liest und schreibt das Dock (com.apple.dock / persistent-apps) und startet das Dock neu.
/// Der rechte Bereich (Ordner, Downloads, Papierkorb) bleibt unangetastet.
enum DockController {
    private static let domain = "com.apple.dock" as CFString

    static func currentApps() -> [DockApp] {
        CFPreferencesAppSynchronize(domain)
        guard let tiles = CFPreferencesCopyAppValue("persistent-apps" as CFString, domain) as? [[String: Any]] else {
            return []
        }
        return tiles.compactMap { tile -> DockApp? in
            guard let data = tile["tile-data"] as? [String: Any],
                  let file = data["file-data"] as? [String: Any],
                  let urlString = file["_CFURLString"] as? String else { return nil }
            let url: URL?
            if urlString.hasPrefix("file://") {
                url = URL(string: urlString)
            } else {
                url = URL(fileURLWithPath: urlString)
            }
            guard let u = url else { return nil }
            let label = (data["file-label"] as? String) ?? u.deletingPathExtension().lastPathComponent
            var path = u.path
            if path.hasSuffix("/") { path.removeLast() }
            return DockApp(path: path, name: label)
        }
    }

    static func apply(apps: [DockApp], autohide: AutohideSetting, onlyPinned: Bool = false) {
        let tiles: [[String: Any]] = apps
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .map { app in
                let url = URL(fileURLWithPath: app.path, isDirectory: true)
                var data: [String: Any] = [
                    "file-data": ["_CFURLString": url.absoluteString, "_CFURLStringType": 15],
                    "file-label": app.name,
                    "file-type": 41,
                ]
                if let bid = Bundle(url: url)?.bundleIdentifier {
                    data["bundle-identifier"] = bid
                }
                return ["tile-data": data, "tile-type": "file-tile"]
            }

        CFPreferencesSetAppValue("persistent-apps" as CFString, tiles as CFArray, domain)
        switch autohide {
        case .on: CFPreferencesSetAppValue("autohide" as CFString, kCFBooleanTrue, domain)
        case .off: CFPreferencesSetAppValue("autohide" as CFString, kCFBooleanFalse, domain)
        case .unchanged: break
        }
        // static-only: Dock zeigt nur angeheftete Apps, laufende Apps tauchen nicht zusätzlich auf.
        CFPreferencesSetAppValue("static-only" as CFString, onlyPinned ? kCFBooleanTrue : kCFBooleanFalse, domain)
        let synced = CFPreferencesAppSynchronize(domain)
        Log.write("Dock gesetzt: \(tiles.count) Apps (\(apps.map { $0.name }.joined(separator: ", "))), onlyPinned=\(onlyPinned), sync=\(synced)")
        restartDock()
    }

    static func restartDock() {
        let docks = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
        Log.write("Dock neu starten: \(docks.count) Dock-Prozess(e) gefunden")
        // 1. Weg: killall (wie im Terminal)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Dock"]
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = pipe
        do {
            try p.run()
            p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            Log.write("killall Dock → Status \(p.terminationStatus) \(out.trimmingCharacters(in: .whitespacesAndNewlines))")
            if p.terminationStatus == 0 { return }
        } catch {
            Log.write("killall Dock fehlgeschlagen: \(error.localizedDescription)")
        }
        // 2. Weg: direkt über AppKit beenden (launchd startet das Dock sofort neu)
        for d in docks {
            let ok = d.forceTerminate()
            Log.write("forceTerminate Dock (pid \(d.processIdentifier)) → \(ok)")
        }
    }
}

/// Einfaches Log unter ~/Library/Logs/Modus.log (auch über die Konsole-App lesbar).
enum Log {
    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("Modus.log")
    }()
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func write(_ msg: String) {
        let line = "\(fmt.string(from: Date())) \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}
