import AppKit
import SwiftUI
import ServiceManagement
import AVFoundation

struct ShortcutRecorder: View {
    let action: HotkeyAction
    @State private var current: Shortcut
    @State private var recording = false
    @State private var monitor: Any?

    init(action: HotkeyAction) {
        self.action = action
        _current = State(initialValue: HotkeyManager.shared.shortcut(for: action))
    }

    var body: some View {
        HStack {
            Text(action.title)
            Spacer()
            Button(recording ? "Combinaison, ou ⌫ pour supprimer…" : current.display) { toggle() }
                .frame(minWidth: 230)
        }
    }

    private func toggle() {
        if recording { stop(); return }
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); return nil }
            if e.keyCode == 51 || e.keyCode == 117 {     // retour arrière / suppr : retire le raccourci
                current = .none
                HotkeyManager.shared.set(.none, for: action)
                stop()
                return nil
            }
            let mods = Shortcut.carbonMods(e.modifierFlags)
            guard mods != 0 else { return nil }
            let s = Shortcut(keyCode: UInt32(e.keyCode), mods: mods)
            current = s
            HotkeyManager.shared.set(s, for: action)
            stop()
            return nil
        }
    }
    private func stop() {
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
}

struct PreferencesView: View {
    @ObservedObject var s = AppSettings.shared
    @StateObject private var perms = PermissionsModel()
    @State private var shortcutsRefresh = 0
    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    @State private var cams: [AVCaptureDevice] = RecordingSession.videoDevices()
    @State private var mics: [AVCaptureDevice] = RecordingSession.audioDevices()

    var body: some View {
        TabView {
            general.tabItem { Label("Général", systemImage: "gearshape") }
            shortcuts.tabItem { Label("Raccourcis", systemImage: "keyboard") }
            captures.tabItem { Label("Captures", systemImage: "camera.viewfinder") }
            video.tabItem { Label("Vidéo", systemImage: "video") }
            gif.tabItem { Label("GIF", systemImage: "photo.on.rectangle") }
            permissions.tabItem { Label("Autorisations", systemImage: "lock.shield") }
            chrome.tabItem { Label("Chrome", systemImage: "globe") }
        }
        .padding(18)
        .frame(width: 640, height: 520)
    }

    private var general: some View {
        Form {
            folderRow("Captures, GIF et vidéos exportées", path: s.saveFolderPath,
                      defaultPath: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/capture-pro").path) { s.saveFolderPath = $0 }
            folderRow("Enregistrements vidéo (projets)", path: s.projectsFolderPath,
                      defaultPath: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/capture-pro").path) { s.projectsFolderPath = $0 }
            Picker("Format des images", selection: $s.imageFormat) {
                Text("PNG").tag("png"); Text("JPEG").tag("jpg")
            }.pickerStyle(.segmented)
            Toggle("Copier automatiquement chaque capture", isOn: $s.copyAfterCapture)
            Toggle("Afficher l'aperçu flottant après une capture", isOn: $s.showQuickOverlay)
            Toggle("Sons", isOn: $s.playSounds)
            Toggle("Lancer capture-pro à l'ouverture de session", isOn: Binding(get: { launchAtLogin }, set: { v in
                do { if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; launchAtLogin = v }
                catch { CapturePro.alert("Réglage impossible", "\(error.localizedDescription)") }
            }))
            Text("Un changement de dossier s'applique aux prochains enregistrements. Les fichiers déjà enregistrés ne sont pas déplacés.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var shortcuts: some View {
        VStack(alignment: .leading) {
            Form { ForEach(HotkeyAction.allCases, id: \.self) { ShortcutRecorder(action: $0) } }.id(shortcutsRefresh)
            HStack {
                Text("Pendant un enregistrement, le raccourci de début l'arrête. ⌫ supprime un raccourci.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Réinitialiser") { HotkeyManager.shared.reset(); shortcutsRefresh += 1 }
            }
        }
    }

    private var captures: some View {
        Form {
            Toggle("Garder l'ombre autour des fenêtres capturées", isOn: $s.windowShadow)
            Toggle("Masquer les icônes du bureau", isOn: $s.hideDesktopIcons)
            Toggle("Mémoriser la dernière zone (Entrée pour la reprendre)", isOn: $s.rememberLastArea)
            Stepper("Minuteur : \(s.timerSeconds) s", value: $s.timerSeconds, in: 1...30)
            Toggle("OCR : garder les retours à la ligne", isOn: $s.ocrKeepLineBreaks)
        }
    }

    private var video: some View {
        Form {
            Picker("Images par seconde", selection: $s.recFPS) { Text("24").tag(24); Text("30").tag(30); Text("60").tag(60) }.pickerStyle(.segmented)
            Stepper("Décompte : \(s.recCountdown) s", value: $s.recCountdown, in: 0...10)
            Picker("Résolution maximale", selection: $s.recMaxHeight) {
                Text("Auto (jusqu'à 4K)").tag(0); Text("1080p").tag(1080); Text("1440p").tag(1440); Text("2160p").tag(2160)
            }
            Toggle("Enregistrer le curseur", isOn: $s.recShowCursor)
            Toggle("Surligner les clics (réglable ensuite dans l'éditeur)", isOn: $s.recHighlightClicks)
            Toggle("Enregistrer le micro", isOn: $s.recMic)
            if s.recMic {
                Picker("Micro", selection: $s.micDeviceID) {
                    Text("Par défaut").tag("")
                    ForEach(mics, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                }
            }
            Toggle("Enregistrer la caméra", isOn: $s.recCamera)
            if s.recCamera {
                Picker("Caméra", selection: $s.cameraDeviceID) {
                    Text("Par défaut").tag("")
                    ForEach(cams, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                }
            }
            Toggle("Enregistrer le son du Mac", isOn: $s.recSystemAudio)
            Toggle("Afficher les touches pressées", isOn: $s.recShowKeys)
            Toggle("Afficher le contour de la zone pendant l'enregistrement", isOn: $s.recShowFrame)
            Toggle("Assombrir l'écran autour de la zone", isOn: $s.recDimOutside)
            Toggle("Activer « Ne pas déranger » pendant l'enregistrement", isOn: $s.recDoNotDisturb)
            if s.recDoNotDisturb {
                TextField("Raccourci Apple pour activer", text: $s.dndShortcutOn)
                TextField("Raccourci Apple pour désactiver", text: $s.dndShortcutOff)
                Text("macOS n'a pas d'accès direct : crée deux raccourcis dans l'app Raccourcis (Mode de concentration) avec ces noms.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Ouvrir l'éditeur après l'enregistrement", isOn: $s.openEditorAfterRecording)
        }
    }

    private var gif: some View {
        Form {
            Picker("Images par seconde", selection: $s.gifFPS) { Text("8").tag(8); Text("12").tag(12); Text("15").tag(15); Text("20").tag(20) }.pickerStyle(.segmented)
            HStack { Text("Largeur maximale"); Slider(value: Binding(get: { Double(s.gifMaxWidth) }, set: { s.gifMaxWidth = Int($0) }), in: 240...1600, step: 40); Text("\(s.gifMaxWidth) px").monospacedDigit() }
            HStack { Text("Qualité (taille du fichier)"); Slider(value: $s.gifQuality, in: 0.3...1) }
            Text("Plus la largeur, la fréquence et la qualité sont basses, plus le GIF est léger.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var permissions: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(perms.rows) { r in
                    HStack {
                        Image(systemName: r.granted ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(r.granted ? .green : .red)
                        VStack(alignment: .leading) { Text(r.title).font(.headline); Text(r.detail).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button(r.granted ? "Ouvrir les réglages" : "Autoriser", action: r.action)
                    }
                    .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                }
            }
        }
    }

    private var chrome: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Extension Chrome").font(.headline)
            Text("Elle envoie à capture-pro la capture d'une page entière ou l'enregistrement d'un onglet (avec fond, avatar et micro). Tout reste sur ton Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("1. Ouvre chrome://extensions et active le mode développeur.\n2. Clique « Charger l'extension non empaquetée ».\n3. Choisis le dossier ci-dessous.")
                .font(.callout)
            HStack {
                Button("Ouvrir le dossier de l'extension") { NSWorkspace.shared.activateFileViewerSelecting([ExtensionInstaller.prepare()]) }
                Button("Copier chrome://extensions") { CaptureStore.copyText("chrome://extensions") }
            }
            Text(LocalServer.shared.isRunning ? "Liaison avec l'extension : active (127.0.0.1:\(LocalServer.port))" : "Liaison avec l'extension : arrêtée")
                .font(.caption).foregroundStyle(LocalServer.shared.isRunning ? .green : .red)
            Spacer()
        }
    }

    private func folderRow(_ title: String, path: String, defaultPath: String, set: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            HStack {
                Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Choisir…") { chooseFolder(start: path, set: set) }
                Button("Afficher") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                Button("Par défaut") { set(defaultPath) }.disabled(path == defaultPath)
            }
        }
    }

    private func chooseFolder(start: String, set: @escaping (String) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = URL(fileURLWithPath: start)
        p.prompt = "Choisir ce dossier"
        p.begin { r in if r == .OK, let u = p.url { set(u.path) } }
    }
}

enum PreferencesWindow {
    private static var window: NSWindow?
    static func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Réglages capture-pro"
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: PreferencesView())
        win.center()
        window = win
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { _ in window = nil }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}
