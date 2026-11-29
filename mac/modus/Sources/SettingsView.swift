import SwiftUI
import AppKit
import ServiceManagement
import ApplicationServices

struct SettingsView: View {
    var body: some View {
        TabView {
            ModesTab().tabItem { Label("Modi", systemImage: "dock.rectangle") }
            SwitcherTab().tabItem { Label("Switcher", systemImage: "rectangle.stack") }
            GeneralTab().tabItem { Label("Allgemein", systemImage: "gearshape") }
        }
        .frame(width: 720, height: 520)
        .padding(12)
    }
}

// MARK: - Modi

private struct ModesTab: View {
    @ObservedObject var store = Store.shared
    @ObservedObject private var ui = UIState.shared

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $ui.selectedID) {
                    ForEach(Array(store.config.modes.enumerated()), id: \.element.id) { idx, mode in
                        HStack {
                            Image(systemName: mode.symbol).frame(width: 18)
                            Text(mode.name)
                            Spacer()
                            if store.config.activeModeID == mode.id {
                                Image(systemName: "checkmark").foregroundStyle(.secondary)
                            }
                            if idx < 9 { Text("⌃⌥\(idx + 1)").font(.caption).foregroundStyle(.secondary) }
                        }
                        .tag(mode.id)
                    }
                    .onMove { store.config.modes.move(fromOffsets: $0, toOffset: $1) }
                }
                HStack {
                    Button { addMode() } label: { Image(systemName: "plus") }
                    Button { deleteMode() } label: { Image(systemName: "minus") }
                        .disabled(ui.selectedID == nil || store.config.modes.count <= 1)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(6)
            }
            .frame(minWidth: 190, maxWidth: 230)

            Group {
                if let id = ui.selectedID, let idx = store.config.modes.firstIndex(where: { $0.id == id }) {
                    ModeDetail(mode: $store.config.modes[idx])
                } else {
                    Text("Modus links auswählen").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 420)
        }
        .onAppear { if ui.selectedID == nil { ui.selectedID = store.config.activeModeID ?? store.config.modes.first?.id } }
    }

    private func addMode() {
        let m = Mode(name: "Neuer Modus", symbol: "square.grid.2x2", apps: DockController.currentApps())
        store.config.modes.append(m)
        ui.selectedID = m.id
    }

    private func deleteMode() {
        guard let id = ui.selectedID else { return }
        ui.selectedID = store.config.modes.first { $0.id != id }?.id
        DispatchQueue.main.async { store.config.modes.removeAll { $0.id == id } }
    }
}

private struct ModeDetail: View {
    @Binding var mode: Mode
    @ObservedObject private var ui = UIState.shared

    private let symbols = ["house", "chart.line.uptrend.xyaxis", "briefcase", "book", "gamecontroller",
                           "dumbbell", "paintbrush", "hammer", "moon", "music.note", "globe", "square.grid.2x2"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Name", text: $mode.name).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Picker("", selection: $mode.symbol) {
                    ForEach(symbols, id: \.self) { Image(systemName: $0).tag($0) }
                }
                .frame(width: 70)
                Spacer()
                Button("Jetzt aktivieren") { ModeController.shared.activate(mode) }
                    .keyboardShortcut(.defaultAction)
            }

            Text("Apps im Dock (ziehen zum Sortieren)").font(.headline)
            List(selection: $ui.appSelection) {
                ForEach(mode.apps) { app in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 20, height: 20)
                        Text(app.name)
                        if !FileManager.default.fileExists(atPath: app.path) {
                            Text("nicht gefunden").font(.caption).foregroundStyle(.red)
                        }
                    }
                    .tag(app.path)
                }
                .onMove { mode.apps.move(fromOffsets: $0, toOffset: $1) }
            }
            .frame(minHeight: 170)

            HStack {
                Button("App hinzufügen …") { addApps() }
                Button("Entfernen") {
                    mode.apps.removeAll { ui.appSelection.contains($0.path) }
                    ui.appSelection = []
                }
                .disabled(ui.appSelection.isEmpty)
                Spacer()
                Button("Aktuelles Dock übernehmen") { mode.apps = DockController.currentApps() }
                    .help("Dock von Hand einrichten, dann hier klicken.")
            }

            Divider()

            Toggle("Andere Apps beim Wechsel beenden (nur so verschwinden sie aus dem Dock)", isOn: $mode.quitOthers)
            if mode.quitOthers {
                HStack(alignment: .top) {
                    Text("Nie beenden:").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(mode.keepRunning) { app in
                            HStack(spacing: 6) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 16, height: 16)
                                Text(app.name)
                                Button { mode.keepRunning.removeAll { $0 == app } } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                            }
                        }
                        Button("App hinzufügen …") { addKeepApps() }
                    }
                }
            }
            Toggle("Apps dieses Modus beim Wechsel starten", isOn: $mode.launchApps)
            Toggle("Andere Apps beim Wechsel ausblenden (bleiben im Dock sichtbar)", isOn: $mode.hideOthers)
                .disabled(mode.quitOthers)
            Picker("Dock", selection: $mode.autohide) {
                ForEach(AutohideSetting.allCases) { Text($0.label).tag($0) }
            }
            .frame(maxWidth: 320)
            HStack {
                TextField("Kurzbefehl beim Wechsel (optional, z. B. „Fokus Trading“)", text: $mode.shortcutName)
                    .textFieldStyle(.roundedBorder)
            }
            Text("Tipp: In der Kurzbefehle-App einen Kurzbefehl „Fokus Trading“ mit der Aktion „Fokus einstellen“ anlegen, dann hier den Namen eintragen.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func addKeepApps() {
        for app in pickApps() where !mode.keepRunning.contains(app) { mode.keepRunning.append(app) }
    }

    private func pickApps() -> [DockApp] {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Hinzufügen"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.map { DockApp(path: $0.path, name: $0.deletingPathExtension().lastPathComponent) }
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Hinzufügen"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK {
            for url in panel.urls {
                let app = DockApp(path: url.path, name: url.deletingPathExtension().lastPathComponent)
                if !mode.apps.contains(app) { mode.apps.append(app) }
            }
        }
    }
}

// MARK: - Switcher

private struct SwitcherTab: View {
    @ObservedObject var store = Store.shared
    @ObservedObject private var ui = UIState.shared

    var body: some View {
        Form {
            Section {
                Toggle("Eigenen App-/Fenster-Switcher verwenden", isOn: $store.config.switcher.enabled)
                Picker("Öffnen mit", selection: $store.config.switcher.trigger) {
                    ForEach(SwitcherTrigger.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Liste") {
                Toggle("Apps ohne offenes Fenster anzeigen", isOn: $store.config.switcher.showWindowless)
                Toggle("Apps des aktiven Modus zuerst", isOn: $store.config.switcher.modeAppsFirst)
                Toggle("Nur Apps des aktiven Modus", isOn: $store.config.switcher.onlyModeApps)
                Toggle("Große Vorschau des gewählten Fensters", isOn: $store.config.switcher.showPreview)
            }
            Section("Bedienung") {
                Text("Halten + Tab: nächstes Fenster · Shift: zurück · Pfeile: wählen\nTippen: suchen (z. B. „tv“ → TradingView) · 1–9 und 0: direkt springen · Esc: abbrechen")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Rechte") {
                HStack {
                    Image(systemName: ui.trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(ui.trusted ? .green : .orange)
                    Text(ui.trusted ? "Bedienungshilfen freigegeben" : "Bedienungshilfen fehlen: Switcher ist aus")
                    Spacer()
                    Button("Systemeinstellungen öffnen") { Permissions.openAccessibility() }
                    Button("Neu prüfen") { ui.trusted = AXIsProcessTrusted(); Switcher.shared.start() }
                }
                HStack {
                    let rec = PreviewCache.shared.lastOK ?? CGPreflightScreenCaptureAccess()
                    Image(systemName: rec ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(rec ? .green : .orange)
                    Text(rec ? "Bildschirmaufnahme freigegeben (Vorschau)" : "Bildschirmaufnahme fehlt: keine Vorschau")
                    Spacer()
                    Button("Freigabe anfragen") {
                        _ = CGRequestScreenCaptureAccess()
                        Permissions.openScreenRecording()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: store.config.switcher) { _ in Switcher.shared.start() }
    }
}

// MARK: - Allgemein

private struct GeneralTab: View {
    @ObservedObject var store = Store.shared
    @ObservedObject private var ui = UIState.shared

    var body: some View {
        Form {
            Section {
                Toggle("Bei der Anmeldung starten", isOn: $ui.loginItem)
                    .onChange(of: ui.loginItem) { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            ui.loginError = nil
                        } catch {
                            ui.loginError = error.localizedDescription
                        }
                    }
                if let e = ui.loginError { Text(e).font(.caption).foregroundStyle(.red) }
            }
            Section("Kurzbefehle") {
                Text("⌃⌥1 … ⌃⌥9: Modus 1–9 · ⌃⌥0: zwischen den letzten zwei Modi")
                    .foregroundStyle(.secondary)
            }
            Section("Notfall") {
                HStack {
                    Button("Original-Dock wiederherstellen") { ModeController.shared.restoreOriginalDock() }
                        .disabled(store.config.originalDock == nil)
                    Button("Apples ⌘Tab wieder einschalten") { NativeSwitcher.setEnabled(true) }
                }
                Text("Das Original-Dock wurde beim ersten Start gesichert. Einstellungen liegen in:\n\(Store.shared.fileURL.path)")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section {
                Text("Modus \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

enum Permissions {
    static func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openScreenRecording() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Fragt einmal nach der Freigabe (zeigt Apples Dialog).
    static func promptIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}

/// UI-Zustand der Einstellungen. Bewusst ohne @State: Ab dem macOS-27-SDK ist @State ein Makro,
/// dessen Plugin in den Command Line Tools fehlt (nur in Xcode). ObservableObject geht überall.
final class UIState: ObservableObject {
    static let shared = UIState()
    @Published var selectedID: UUID?
    @Published var appSelection: Set<String> = []
    @Published var trusted = AXIsProcessTrusted()
    @Published var loginItem = SMAppService.mainApp.status == .enabled
    @Published var loginError: String?
}
