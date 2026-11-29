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

    static func apply(apps: [DockApp], autohide: AutohideSetting) {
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
        CFPreferencesAppSynchronize(domain)
        restartDock()
    }

    static func restartDock() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Dock"]
        try? p.run()
    }
}
