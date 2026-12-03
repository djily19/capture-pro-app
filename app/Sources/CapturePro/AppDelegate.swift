import AppKit
import Carbon.HIToolbox
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    /// Empêche l'App Nap : au repos, macOS ralentit une app en arrière-plan et le raccourci répond en retard.
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                        reason: "raccourcis de capture instantanés")
        Permissions.refreshCache()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Permissions.refreshCache()
        }
        buildMainMenu()
        buildStatusItem()
        HotkeyManager.shared.onFire = { [weak self] a in self?.fire(a) }
        HotkeyManager.shared.registerAll()
        RecordingController.shared.onTick = { [weak self] text in
            self?.statusItem.button?.title = text.map { " " + $0 } ?? ""
            self?.statusItem.button?.image = NSImage(systemSymbolName: text == nil ? "camera.viewfinder" : "record.circle", accessibilityDescription: "capture-pro")
        }
        LocalServer.shared.start()
        ExtensionInstaller.prepare()
        if !AppSettings.shared.onboardingDone { OnboardingWindow.show() }
        QuickOverlay.restore()
        // overlays et curseurs préparés tout de suite : le premier raccourci est aussi rapide que les suivants
        DispatchQueue.main.async {
            OverlayPool.prewarm()
            preloadSounds()
            ScreenCapture.prefetchContent()
            ScreenCapture.prewarm()
            Self.prewarmSwiftUI()
        }
        log("capture-pro démarré")
        handleLaunchArguments()
    }

    /// Monte une vue SwiftUI minuscule hors écran : la première fenêtre SwiftIU (historique,
    /// réglages, annotation) s'ouvrait sinon avec plusieurs centaines de millisecondes de retard.
    /// Fenêtre gardée en vie : la fermer alors qu'ARC la retient encore la libérerait deux fois.
    private static var swiftUIWarmup: NSWindow?

    private static func prewarmSwiftUI() {
        let w = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 1, height: 1),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.alphaValue = 0
        w.contentView = NSHostingView(rootView: Text("").frame(width: 1, height: 1))
        w.orderFrontRegardless()
        w.contentView?.displayIfNeeded()
        swiftUIWarmup = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            w.orderOut(nil)
            w.contentView = nil
            swiftUIWarmup = nil
        }
    }

    /// Ouvre directement une fenêtre (utile pour tester l'interface depuis le terminal).
    private func handleLaunchArguments() {
        let a = CommandLine.arguments
        guard a.count >= 2 else { return }
        switch a[1] {
        case "--ui-editor": if a.count > 2, let p = Project.load(folder: URL(fileURLWithPath: a[2])) { VideoEditorWindow.show(project: p) }
        case "--ui-annotate": if a.count > 2, let i = NSImage(contentsOfFile: a[2]) { AnnotationWindowController.show(image: i) }
        case "--ui-prefs": PreferencesWindow.show()
        case "--ui-history": HistoryWindow.show()
        case "--ui-overlays":
            let n = Int(CommandLine.arguments.first { Int($0) != nil } ?? "") ?? 7
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cp-overlays-test", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 1...n {
                let img = NSImage(size: NSSize(width: 600, height: 400), flipped: false) { r in
                    NSColor(hue: CGFloat(i) / 10, saturation: 0.5, brightness: 0.8, alpha: 1).setFill(); r.fill(); return true
                }
                let u = dir.appendingPathComponent("t\(i).png")
                try? img.pngData()?.write(to: u)
                QuickOverlay.show(image: img, fileURL: u)
            }
            if CommandLine.arguments.contains("expand") { QuickOverlay.expandForTest() }
        case "--ui-onboarding": OnboardingWindow.show()
        case "--bench-exclusion":
            // vérifie que le réticule et le voile n'apparaissent pas dans une capture
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                SelectionController.run(mode: .area, initial: nil, hint: "vérification") { _ in }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    Task { @MainActor in
                        let s = NSScreen.underMouse
                        if let img = try? await ScreenCapture.image(of: .display(s), hideDesktopIcons: false, windowShadow: true),
                           let out = CommandLine.arguments.first(where: { $0.hasSuffix(".png") }) {
                            try? img.pngData()?.write(to: URL(fileURLWithPath: out))
                            log("banc d'essai : image écrite dans \(out)")
                        }
                        SelectionController.cancelCurrent()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
                    }
                }
            }
        case "--bench-edit":
            // banc d'essai : capture, édition (un rectangle rouge), puis clic sur « Enregistrer »
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                Task { @MainActor in
                    let scr = NSScreen.underMouse
                    guard let img = try? await ScreenCapture.image(of: .display(scr), hideDesktopIcons: false, windowShadow: true) else {
                        log("banc d'essai : capture impossible"); return
                    }
                    CaptureFlow.shared.finish(image: img, prefix: "Banc d'essai édition")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        guard let overlay = QuickOverlay.newest else { log("banc d'essai : pas d'aperçu"); return }
                        let before = overlay.fileURL
                        log("banc d'essai : aperçu 1 fichier = \(before?.lastPathComponent ?? "aucun"), aperçus ouverts = \(QuickOverlay.count)")
                        guard let editor = AnnotationWindowController.show(image: overlay.image, sourceURL: before, origin: overlay) else { return }
                        editor.doc.annotations.append(Annotation(kind: .rect, p1: CGPoint(x: 40, y: 40),
                                                                p2: CGPoint(x: 400, y: 300), color: .red, lineWidth: 8, filled: true))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            let sizeBefore = (try? FileManager.default.attributesOfItem(atPath: before?.path ?? ""))?[.size] as? Int ?? 0
                            editor.saveEdits()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                let after = QuickOverlay.newest
                                let sizeAfter = (try? FileManager.default.attributesOfItem(atPath: after?.fileURL?.path ?? ""))?[.size] as? Int ?? 0
                                log("banc d'essai : aperçus ouverts = \(QuickOverlay.count), fichier = \(after?.fileURL?.lastPathComponent ?? "aucun"), taille \(sizeBefore) -> \(sizeAfter)")
                                if let out = CommandLine.arguments.first(where: { $0.hasSuffix(".png") }), let a = after {
                                    try? a.image.pngData()?.write(to: URL(fileURLWithPath: out))
                                }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
                            }
                        }
                    }
                }
            }
        case "--bench-capture":
            // banc d'essai : mesure une capture plein écran complète, trois fois de suite
            func shot(_ i: Int) {
                guard i < 3 else { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSApp.terminate(nil) }; return }
                Task { @MainActor in
                    let t0 = CFAbsoluteTimeGetCurrent()
                    let s = NSScreen.underMouse
                    do {
                        let img = try await ScreenCapture.image(of: .display(s), hideDesktopIcons: false, windowShadow: true)
                        log(String(format: "banc d'essai : capture %d en %.0f ms (%.0f × %.0f)", i + 1,
                                   (CFAbsoluteTimeGetCurrent() - t0) * 1000, img.size.width, img.size.height))
                        CaptureFlow.shared.finish(image: img, prefix: "Banc d'essai")
                    } catch {
                        log("banc d'essai : capture impossible (\(error.localizedDescription))")
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { shot(i + 1) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { shot(0) }
        case "--bench-selection":
            // banc d'essai : mesure le délai d'affichage du réticule, trois fois de suite
            func round(_ i: Int) {
                guard i < 3 else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }; return }
                SelectionController.requestedAt = CFAbsoluteTimeGetCurrent()
                log("banc d'essai : tour \(i + 1), écran autorisé = \(Permissions.screenRecording)")
                SelectionController.run(mode: .area, initial: nil, hint: "banc d'essai") { _ in }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    SelectionController.cancelCurrent()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { round(i + 1) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { round(0) }
        default: break
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: - Actions

    private func fire(_ a: HotkeyAction) {
        let rc = RecordingController.shared
        if rc.isRecording, [.recordArea, .recordScreen, .recordWindow, .gif].contains(a) { rc.stop(); return }
        switch a {
        case .area: CaptureFlow.shared.area()
        case .window: CaptureFlow.shared.window()
        case .fullscreen: CaptureFlow.shared.fullscreen()
        case .ocr: CaptureFlow.shared.ocr()
        case .scrolling: CaptureFlow.shared.scrolling()
        case .repeatArea: CaptureFlow.shared.repeatLastArea()
        case .timer: CaptureFlow.shared.timed()
        case .recordArea: rc.start(kind: .area, gif: false)
        case .recordScreen: rc.start(kind: .display, gif: false)
        case .recordWindow: rc.start(kind: .window, gif: false)
        case .gif: rc.start(kind: .area, gif: true)
        case .history: HistoryWindow.show()
        case .pause: rc.togglePause()
        }
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        if raw == "recordWindow" { RecordingController.shared.start(kind: .window, gif: false); return }
        if raw == "stop" { RecordingController.shared.stop(); return }
        if raw == "discard" { RecordingController.shared.discard(); return }
        if raw == "pause" { RecordingController.shared.togglePause(); return }
        if raw == "prefs" { PreferencesWindow.show(); return }
        if raw == "perms" { OnboardingWindow.show(); return }
        if raw == "quit" { NSApp.terminate(nil); return }
        if raw == "openProject" { openProject(); return }
        if raw == "openImage" { openImage(); return }
        if raw == "extension" { NSWorkspace.shared.activateFileViewerSelecting([ExtensionInstaller.prepare()]); return }
        if let a = HotkeyAction(rawValue: raw) { fire(a) }
    }

    private func openProject() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = true
        p.directoryURL = AppSettings.shared.projectsFolder
        p.message = "Choisis un projet vidéo (.cpproj)"
        p.begin { r in
            guard r == .OK, let u = p.url, let pr = Project.load(folder: u) else { return }
            VideoEditorWindow.show(project: pr)
        }
    }

    private func openImage() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.begin { r in
            guard r == .OK, let u = p.url, let i = NSImage(contentsOf: u) else { return }
            AnnotationWindowController.show(image: i, sourceURL: u)
        }
    }

    // MARK: - Barre de menu

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "capture-pro")
        statusItem.button?.imagePosition = .imageLeading
        let m = NSMenu()
        m.delegate = self
        statusItem.menu = m
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let rc = RecordingController.shared
        func add(_ title: String, _ id: String, _ symbol: String? = nil, shortcutOf a: HotkeyAction? = nil) {
            let it = NSMenuItem(title: title, action: #selector(menuAction(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = id
            if let s = symbol { it.image = NSImage(systemSymbolName: s, accessibilityDescription: nil) }
            if let a = a {
                let sc = HotkeyManager.shared.shortcut(for: a)
                if !sc.isNone { it.title = title + "    " + sc.display }
            }
            menu.addItem(it)
        }
        if rc.isRecording {
            add("Arrêter l'enregistrement", "stop", "stop.circle")
            add(rc.isPaused ? "Reprendre l'enregistrement" : "Mettre en pause", "pause", rc.isPaused ? "play.circle" : "pause.circle", shortcutOf: .pause)
            add("Supprimer l'enregistrement", "discard", "trash")
            menu.addItem(.separator())
        }
        add("Capturer une zone", "area", "viewfinder", shortcutOf: .area)
        add("Capturer une fenêtre", "window", "macwindow", shortcutOf: .window)
        add("Capturer l'écran entier", "fullscreen", "display", shortcutOf: .fullscreen)
        add("Recapturer la dernière zone", "repeatArea", "arrow.counterclockwise", shortcutOf: .repeatArea)
        add("Capture avec minuteur (\(AppSettings.shared.timerSeconds) s)", "timer", "timer", shortcutOf: .timer)
        menu.addItem(.separator())
        add("Copier le texte d'une zone (OCR)", "ocr", "text.viewfinder", shortcutOf: .ocr)
        add("Capture défilante", "scrolling", "arrow.up.and.down.text.horizontal", shortcutOf: .scrolling)
        menu.addItem(.separator())
        add("Enregistrer une zone (vidéo)", "recordArea", "record.circle", shortcutOf: .recordArea)
        add("Enregistrer l'écran (vidéo)", "recordScreen", "display.and.arrow.down", shortcutOf: .recordScreen)
        add("Enregistrer une fenêtre (vidéo)", "recordWindow", "macwindow.badge.plus", shortcutOf: .recordWindow)
        add("Enregistrer un GIF", "gif", "photo.on.rectangle.angled", shortcutOf: .gif)
        menu.addItem(.separator())
        add("Historique", "history", "clock", shortcutOf: .history)
        add("Ouvrir une image…", "openImage", "photo")
        add("Ouvrir un projet vidéo…", "openProject", "film")
        menu.addItem(.separator())
        add("Réglages…", "prefs", "gearshape")
        add("Autorisations…", "perms", "lock.shield")
        add("Extension Chrome…", "extension", "globe")
        menu.addItem(.separator())
        add("Quitter capture-pro", "quit")
    }

    // MARK: - Menu principal (Édition : annuler, copier, coller dans les fenêtres)

    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let app = NSMenu()
        app.addItem(withTitle: "Réglages…", action: #selector(openPrefs), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Masquer capture-pro", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Quitter capture-pro", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app

        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Édition")
        edit.addItem(withTitle: "Annuler", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Rétablir", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Couper", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copier", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Coller", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tout sélectionner", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let winItem = NSMenuItem(); main.addItem(winItem)
        let win = NSMenu(title: "Fenêtre")
        win.addItem(withTitle: "Réduire", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Fermer", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = win
        NSApp.mainMenu = main
        NSApp.windowsMenu = win
    }

    @objc private func openPrefs() { PreferencesWindow.show() }
}
