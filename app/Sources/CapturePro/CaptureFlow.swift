import AppKit
import ScreenCaptureKit
import SwiftUI

/// Commandes de capture d'image : zone, fenêtre, écran, OCR, défilante, minuteur.
final class CaptureFlow {
    static let shared = CaptureFlow()
    private var busy = false
    private var scrollSession: ScrollCaptureSession?

    private func ready() -> Bool {
        guard Permissions.screenRecording else {
            Permissions.requestScreen()
            OnboardingWindow.show()
            return false
        }
        if RecordingController.shared.isBusy { Toast.show("Un enregistrement est en cours"); return false }
        return !busy
    }

    // MARK: - Zone / fenêtre / écran

    func area(delay: Int = 0, thenOCR: Bool = false) {
        guard ready() else { return }
        busy = true
        let initial = (AppSettings.shared.rememberLastArea && !thenOCR) ? AppSettings.shared.lastArea : nil
        let hint = thenOCR ? "Sélectionne le texte à copier · Échap : annuler"
            : "Dessine la zone · Tab : fenêtre · Entrée : dernière zone · Échap : annuler"
        SelectionController.run(mode: .area, initial: initial, hint: hint) { [weak self] r in
            guard let self = self else { return }
            guard let r = r else { self.busy = false; return }
            self.handle(selection: r, delay: delay, ocr: thenOCR)
        }
    }

    func window(delay: Int = 0) {
        guard ready() else { return }
        busy = true
        SelectionController.run(mode: .window, initial: nil, hint: "Clique sur une fenêtre · Tab : zone · Échap : annuler") { [weak self] r in
            guard let self = self else { return }
            guard let r = r else { self.busy = false; return }
            self.handle(selection: r, delay: delay, ocr: false)
        }
    }

    func fullscreen(delay: Int = 0) {
        guard ready() else { return }
        busy = true
        let s = NSScreen.underMouse
        run(target: .display(s), screen: s, delay: delay, ocr: false)
    }

    func ocr() { area(thenOCR: true) }

    func timed() { area(delay: AppSettings.shared.timerSeconds) }

    func repeatLastArea() {
        guard ready(), let r = AppSettings.shared.lastArea,
              let s = NSScreen.screens.first(where: { $0.frame.intersects(r) }) else { Toast.show("Aucune zone mémorisée"); return }
        busy = true
        run(target: .area(s, r.intersection(s.frame)), screen: s, delay: 0, ocr: false)
    }

    private func handle(selection: SelectionResult, delay: Int, ocr: Bool) {
        switch selection {
        case .area(let s, let r):
            AppSettings.shared.lastArea = r
            run(target: .area(s, r), screen: s, delay: delay, ocr: ocr)
        case .window(let w):
            let primaryH = NSScreen.screens.first?.frame.height ?? 0
            let region = CGRect(x: w.frame.minX, y: primaryH - w.frame.maxY, width: w.frame.width, height: w.frame.height)
            let s = NSScreen.screens.first { $0.frame.intersects(region) } ?? NSScreen.underMouse
            run(target: .window(w), screen: s, delay: delay, ocr: ocr)
        }
    }

    private func run(target: CaptureTarget, screen: NSScreen, delay: Int, ocr: Bool) {
        let go = { [weak self] in
            Task { @MainActor in
                guard let self = self else { return }
                defer { self.busy = false }
                // nos fenêtres sont exclues de la capture par l'application, plus besoin d'attendre
                // qu'elles quittent l'écran : une seule image d'écran suffit (les icônes du bureau
                // restent l'exception, l'exclusion y porte sur des fenêtres précises)
                let settle: UInt64 = AppSettings.shared.hideDesktopIcons ? 120_000_000 : 20_000_000
                try? await Task.sleep(nanoseconds: settle)
                do {
                    let s = AppSettings.shared
                    let img = try await ScreenCapture.image(of: target, hideDesktopIcons: s.hideDesktopIcons, windowShadow: s.windowShadow)
                    if ocr { await self.finishOCR(img) } else { self.finish(image: img) }
                } catch {
                    alert("Capture impossible", error.localizedDescription)
                }
            }
        }
        if delay > 0 { Countdown.run(seconds: delay, on: screen) { _ in go() } } else { go() }
    }

    /// L'aperçu doit apparaître immédiatement : l'encodage et l'écriture du fichier se font
    /// en arrière-plan, le chemin est transmis à l'aperçu dès qu'il est prêt.
    func finish(image: NSImage, prefix: String = "Capture") {
        let t0 = CFAbsoluteTimeGetCurrent()
        playSound("Pop")
        if AppSettings.shared.copyAfterCapture { CaptureStore.copyToPasteboard(image) }
        if AppSettings.shared.showQuickOverlay {
            let overlay = QuickOverlay.show(image: image, fileURL: nil, awaitingSave: true)
            CaptureStore.saveAsync(image, prefix: prefix) { url in overlay?.setFileURL(url) }
        } else {
            let controller = AnnotationWindowController.show(image: image, sourceURL: nil)
            CaptureStore.saveAsync(image, prefix: prefix) { url in controller?.setSourceURL(url) }
        }
        log(String(format: "après-capture : %.0f ms jusqu'à l'aperçu", (CFAbsoluteTimeGetCurrent() - t0) * 1000))
    }

    private func finishOCR(_ img: NSImage) async {
        guard let cg = img.cgRep else { return }
        let text = await OCR.recognize(cg, keepLineBreaks: AppSettings.shared.ocrKeepLineBreaks)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            playSound("Basso")
            Toast.show("Aucun texte trouvé dans la zone")
        } else {
            CaptureStore.copyText(text)       // directement dans le presse-papiers, sans image ni aperçu
            playSound("Tink")                 // bruitage de copie de texte (distinct du « Pop » des captures)
            Toast.show("Texte copié (\(text.count) caractères)")
        }
    }

    // MARK: - Capture défilante

    func scrolling() {
        guard ready() else { return }
        // d'abord le mode : manuel (je défile moi-même) ou automatique (l'app défile toute la page)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Capture défilante"
        a.informativeText = "Manuelle : tu fais défiler la page toi-même.\nAutomatique : l'app fait défiler la page et capture tout, du haut jusqu'en bas."
        a.addButton(withTitle: "Automatique")
        a.addButton(withTitle: "Manuelle")
        a.addButton(withTitle: "Annuler")
        let answer = a.runModal()
        guard answer != .alertThirdButtonReturn else { return }
        let auto = answer == .alertFirstButtonReturn
        if auto && !Permissions.accessibility {
            // faire défiler une autre application demande l'autorisation « Accessibilité »
            Permissions.requestAccessibility()
            Toast.show("Autorise l'accessibilité pour que l'app puisse faire défiler la page", seconds: 4)
            return
        }
        busy = true
        SelectionController.run(mode: .area, initial: nil,
                                hint: auto ? "Choisis la zone de la page à capturer (elle défilera toute seule)" : "Choisis la zone, puis fais défiler toi-même") { [weak self] r in
            guard let self = self else { return }
            guard case .area(let s, let rect)? = r else { self.busy = false; return }
            let sess = ScrollCaptureSession(screen: s, rect: rect, auto: auto)
            self.scrollSession = sess
            sess.onFinish = { [weak self] imgs in
                self?.busy = false
                self?.scrollSession = nil
                // une page trop longue ou impossible à suivre d'un trait donne plusieurs images, dans l'ordre de la page
                for (i, img) in imgs.enumerated() {
                    self?.finish(image: img, prefix: imgs.count > 1 ? "Capture défilante \(i + 1) sur \(imgs.count)" : "Capture défilante")
                }
            }
            sess.start()
        }
    }
}

/// Une capture défilante : prend des images de la zone et les assemble.
final class ScrollCaptureSession {
    let screen: NSScreen
    let rect: CGRect
    let auto: Bool
    var onFinish: (([NSImage]) -> Void)?
    private var stitcher = ScrollStitcher()
    private var parts: [CGImage] = []
    private var noMatchStreak = 0
    private var panel: FloatingPanel?
    private var label: NSTextField!
    private var startButton: NSButton!
    private var doneButton: NSButton!
    private var previewView: NSImageView!
    private var stopped = false
    private var task: Task<Void, Never>?
    private let grabber = AreaGrabber()
    private var useStream = false

    init(screen: NSScreen, rect: CGRect, auto: Bool) { self.screen = screen; self.rect = rect; self.auto = auto }

    /// Affiche le panneau : la capture ne démarre qu'au clic sur « Démarrer ».
    func start() { buildPanel() }

    @objc private func startTap() {
        startButton.isHidden = true
        doneButton.isHidden = false
        label.stringValue = auto ? "Capture automatique : ne touche pas à la souris" : "Fais défiler la page vers le bas"
        task = Task { await self.loop() }
    }

    private func buildPanel() {
        let vf = screen.visibleFrame
        let w: CGFloat = 260
        let h = min(vf.height - 20, max(rect.height, 380))
        let p = FloatingPanel(size: NSSize(width: w, height: h), level: .screenSaver)
        p.ignoresMouseEvents = false
        let bg = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.94).cgColor
        bg.layer?.cornerRadius = 14
        label = NSTextField(wrappingLabelWithString: auto ? "Clique sur Démarrer : la page remonte, puis défile toute seule jusqu'en bas" : "Place la page au début, clique sur Démarrer, puis fais défiler")
        label.textColor = .white
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.frame = NSRect(x: 16, y: h - 62, width: w - 32, height: 48)
        let cancel = NSButton(title: "Annuler", target: self, action: #selector(cancelTap))
        cancel.bezelStyle = .rounded
        cancel.frame = NSRect(x: 16, y: h - 100, width: 100, height: 28)
        startButton = NSButton(title: "Démarrer", target: self, action: #selector(startTap))
        startButton.bezelStyle = .rounded
        startButton.bezelColor = .controlAccentColor
        startButton.frame = NSRect(x: w - 116, y: h - 100, width: 100, height: 28)
        doneButton = NSButton(title: "Terminer", target: self, action: #selector(doneTap))
        doneButton.bezelStyle = .rounded
        doneButton.bezelColor = .controlAccentColor
        doneButton.frame = startButton.frame
        doneButton.isHidden = true
        previewView = NSImageView(frame: NSRect(x: 12, y: 12, width: w - 24, height: h - 120))
        previewView.imageScaling = .scaleProportionallyUpOrDown
        previewView.imageAlignment = .alignTop
        previewView.wantsLayer = true
        previewView.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
        previewView.layer?.cornerRadius = 8
        previewView.layer?.masksToBounds = true
        [label, cancel, startButton, doneButton, previewView].forEach { bg.addSubview($0) }
        p.contentView = bg
        // à droite de la zone si possible, sinon à gauche ; jamais dans la zone capturée
        var x = rect.maxX + 14
        if x + w > vf.maxX { x = rect.minX - w - 14 }
        if x < vf.minX { x = vf.maxX - w - 14 }
        p.setFrameOrigin(NSPoint(x: x, y: min(max(vf.minY + 10, rect.maxY - h), vf.maxY - h - 10)))
        p.orderFrontRegardless()
        panel = p
    }

    @objc private func doneTap() { stopped = true }
    @objc private func cancelTap() {
        stopped = true; cancelled = true
        if task == nil {   // annulé avant « Démarrer »
            panel?.orderOut(nil)
            onFinish?([])
        }
    }
    private var cancelled = false

    /// Image de la zone. Flux continu (images fraîches en quelques ms) : le défilement manuel rapide reste suivi.
    /// `fresh` : seulement une image nouvelle depuis le dernier appel ; sinon la dernière image connue.
    private func frame(fresh: Bool) async -> CGImage? {
        if useStream { return fresh ? grabber.takeNew() : grabber.latest() }
        guard let img = try? await ScreenCapture.image(of: .area(screen, rect)) else { return nil }
        return img.cgRep
    }

    private func status(_ s: String) { DispatchQueue.main.async { self.label.stringValue = s } }

    /// Met à jour l'aperçu à droite : tout ce qui est capturé jusqu'ici, le bas étant la position actuelle.
    private var lastPreview = Date.distantPast
    private func refreshPreview() {
        guard Date().timeIntervalSince(lastPreview) > 0.12 else { return }   // fluide sans saturer pendant un défilement rapide
        lastPreview = Date()
        guard let cg = stitcher.preview(width: 480) else { return }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
        DispatchQueue.main.async { self.previewView.image = img }
    }

    private func loop() async {
        do { try await grabber.start(screen: screen, rect: rect); useStream = true }
        catch { log("flux de capture indisponible, capture image par image : \(error)") }
        if auto {
            await runAuto()
        } else {
            while !stopped {
                guard let f = await frame(fresh: true) else {
                    try? await Task.sleep(nanoseconds: useStream ? 15_000_000 : 300_000_000); continue
                }
                _ = handle(f)
                try? await Task.sleep(nanoseconds: useStream ? 20_000_000 : 120_000_000)
            }
        }
        await grabber.stop()
        if !cancelled, let cg = stitcher.result(), stitcher.pieceCount > 1 || parts.isEmpty { parts.append(cg) }   // pas de partie réduite à une seule image
        let result = cancelled ? [] : parts
        await MainActor.run {
            self.panel?.orderOut(nil)
            let scale = self.screen.backingScaleFactor
            self.onFinish?(result.map { NSImage(cgImage: $0, size: NSSize(width: CGFloat($0.width) / scale, height: CGFloat($0.height) / scale)) })
        }
    }

    /// Assemble une image et met à jour l'affichage. Retourne le résultat de l'assemblage.
    private func handle(_ f: CGImage) -> ScrollStitcher.Result {
        let r = stitcher.add(f)
        switch r {
        case .first: status("Partie \(parts.count + 1) · \(stitcher.totalHeight) px"); refreshPreview()
        case .appended:
            noMatchStreak = 0
            status("Partie \(parts.count + 1) · hauteur \(stitcher.totalHeight) px"); refreshPreview()
        case .noChange: noMatchStreak = 0
        case .noMatch:
            noMatchStreak += 1
            status(auto ? "Raccord perdu : une nouvelle partie démarre ici" : "Raccord perdu : si ça continue, une nouvelle partie démarre ici")
            // le défilement ne peut plus être suivi : cette partie est terminée, la suivante commence à l'image actuelle
            if noMatchStreak >= 6 { splitPart(seed: [f]) }
        case .limit:
            // hauteur maximale : la partie suivante repart de la dernière image assemblée, donc exactement où celle-ci s'arrête
            splitPart(seed: [stitcher.lastFrame, f].compactMap { $0 })
        }
        return r
    }

    // MARK: Mode automatique

    /// Fait défiler la page par petits pas (comme un trackpad) : `dy` > 0 monte, < 0 descend, en points.
    private func scrollWheel(dy: Int32) {
        let parts = 8
        for _ in 0..<parts {
            let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy / Int32(parts), wheel2: 0, wheel3: 0)
            ev?.post(tap: .cghidEventTap)
            usleep(10_000)
        }
    }

    private func sameFrames(_ a: CGImage?, _ b: CGImage?) -> Bool {
        guard let a = a, let b = b, let ga = GrayImage(a), let gb = GrayImage(b), ga.h == gb.h, ga.w == gb.w else { return false }
        var y = 0
        while y < ga.h { if ga.rowDiff(y, gb, y) > 0.8 { return false }; y += 5 }
        return true
    }

    /// Le système fait tout : remonte en haut de la page, la fait défiler pas à pas jusqu'en bas en assemblant ce qui défile.
    private func runAuto() async {
        guard useStream else {
            Toast.show("Capture automatique indisponible : flux d'écran non démarré", seconds: 4)
            return
        }
        // curseur au centre de la zone : c'est là que la molette agit
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: rect.midX, y: primaryH - rect.midY))
        try? await Task.sleep(nanoseconds: 300_000_000)
        status("Retour en haut de la page…")
        // 1) en haut de la page
        var last = grabber.latest()
        for _ in 0..<80 where !stopped {
            scrollWheel(dy: 4000)
            try? await Task.sleep(nanoseconds: 220_000_000)
            let now = grabber.latest()
            if sameFrames(last, now) { break }
            last = now
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        _ = grabber.takeNew()
        // 2) descente pas à pas jusqu'à ce que la page ne bouge plus
        let step = Int32(rect.height * 0.3)
        var idleRounds = 0
        if let f = grabber.latest() { _ = handle(f) }
        let started = Date()
        while !stopped && idleRounds < 3 {
            // garde-fou : page sans fin (défilement infini) ou qui ne se termine jamais
            if Date().timeIntervalSince(started) > 180 {
                Toast.show("Capture arrêtée après 3 minutes (page très longue)", seconds: 3)
                break
            }
            scrollWheel(dy: -step)
            var progressed = false
            let until = Date().addingTimeInterval(0.55)
            while Date() < until && !stopped {
                if let f = grabber.takeNew() {
                    if case .appended = handle(f) { progressed = true }
                } else { try? await Task.sleep(nanoseconds: 15_000_000) }
            }
            idleRounds = progressed ? 0 : idleRounds + 1
        }
        if !stopped { Toast.show("Bas de la page atteint", seconds: 1.5) }
    }

    /// Ferme la partie en cours (si elle contient du défilement) et en démarre une nouvelle avec les images `seed`.
    private func splitPart(seed: [CGImage]) {
        if stitcher.pieceCount > 1, let cg = stitcher.result() {
            parts.append(cg)
            let n = parts.count
            Toast.show("Partie \(n) enregistrée, la suivante continue ici", seconds: 2.5)
        }
        stitcher = ScrollStitcher()
        for fr in seed { _ = stitcher.add(fr) }
        noMatchStreak = 0
        lastPreview = .distantPast
        status("Partie \(parts.count + 1) · hauteur \(stitcher.totalHeight) px")
        refreshPreview()
    }

}

// MARK: - Historique

struct HistoryItem: Identifiable, Hashable {
    let id: URL
    let url: URL
    let date: Date
    let isProject: Bool
    var isGIF: Bool { url.pathExtension.lowercased() == "gif" }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

final class HistoryModel: ObservableObject {
    @Published var items: [HistoryItem] = []
    @Published var thumbs: [URL: NSImage] = [:]

    func reload() {
        let fm = FileManager.default
        var out: [HistoryItem] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let imgExt = ["png", "jpg", "jpeg", "gif"]
        for u in (try? fm.contentsOfDirectory(at: AppSettings.shared.saveFolder, includingPropertiesForKeys: keys)) ?? [] where imgExt.contains(u.pathExtension.lowercased()) {
            let d = (try? u.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            out.append(HistoryItem(id: u, url: u, date: d, isProject: false))
        }
        for u in (try? fm.contentsOfDirectory(at: AppSettings.shared.projectsFolder, includingPropertiesForKeys: keys)) ?? [] where u.pathExtension == "cpproj" {
            let d = (try? u.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            out.append(HistoryItem(id: u, url: u, date: d, isProject: true))
        }
        items = out.sorted { $0.date > $1.date }
        for it in items.prefix(120) where thumbs[it.url] == nil { loadThumb(it) }
    }

    private func loadThumb(_ it: HistoryItem) {
        DispatchQueue.global(qos: .utility).async {
            var img: NSImage?
            if it.isProject {
                if let p = Project.load(folder: it.url) {
                    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: p.screenURL))
                    gen.appliesPreferredTrackTransform = true
                    gen.maximumSize = CGSize(width: 480, height: 480)
                    if let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil) {
                        img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    }
                }
            } else if let src = CGImageSourceCreateWithURL(it.url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                            kCGImageSourceThumbnailMaxPixelSize: 480,
                                                                            kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) {
                img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            if let i = img { DispatchQueue.main.async { self.thumbs[it.url] = i } }
        }
    }
}

import AVFoundation
import ImageIO

struct HistoryView: View {
    @StateObject private var model = HistoryModel()
    @State private var confirmDelete: HistoryItem?
    private let cols = [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Historique").font(.title3.bold())
                Spacer()
                Button { NSWorkspace.shared.open(AppSettings.shared.saveFolder) } label: { Label("Captures", systemImage: "folder") }
                Button { NSWorkspace.shared.open(AppSettings.shared.projectsFolder) } label: { Label("Vidéos", systemImage: "film") }
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
            }.padding(12)
            Divider()
            if model.items.isEmpty {
                Spacer(); Text("Rien pour l'instant. Fais une capture avec ⌃⇧4.").foregroundStyle(.secondary); Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: cols, spacing: 14) {
                        ForEach(model.items) { it in
                            card(it)
                        }
                    }.padding(14)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .onAppear { model.reload() }
        .confirmationDialog("Mettre à la corbeille ?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            presenting: confirmDelete) { it in
            Button("Mettre « \(it.name) » à la corbeille", role: .destructive) {
                NSWorkspace.shared.recycle([it.url]) { _, _ in DispatchQueue.main.async { model.reload() } }
            }
        } message: { _ in Text("Le fichier ira dans la corbeille, tu pourras le récupérer.") }
    }

    private func card(_ it: HistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                Rectangle().fill(Color.primary.opacity(0.06))
                if let t = model.thumbs[it.url] { Image(nsImage: t).resizable().scaledToFit() }
                else { ProgressView().controlSize(.small) }
                if it.isProject { Label("Vidéo", systemImage: "video.fill").font(.caption2).padding(4).background(.black.opacity(0.65), in: Capsule()).foregroundStyle(.white).padding(6) }
                if it.isGIF { Text("GIF").font(.caption2.bold()).padding(4).background(.black.opacity(0.65), in: Capsule()).foregroundStyle(.white).padding(6) }
            }
            .frame(height: 130).clipShape(RoundedRectangle(cornerRadius: 8))
            Text(it.name).font(.caption).lineLimit(1)
            Text(it.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { open(it) }
        .contextMenu {
            Button("Ouvrir") { open(it) }
            if !it.isProject {
                Button("Copier") { if let i = NSImage(contentsOf: it.url) { CaptureStore.copyToPasteboard(i) } }
                Button("Épingler") { if let i = NSImage(contentsOf: it.url) { PinWindow.pin(i) } }
            }
            Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([it.url]) }
            Divider()
            Button("Mettre à la corbeille…", role: .destructive) { confirmDelete = it }
        }
    }

    private func open(_ it: HistoryItem) {
        if it.isProject { if let p = Project.load(folder: it.url) { VideoEditorWindow.show(project: p) } }
        else if it.isGIF { NSWorkspace.shared.open(it.url) }
        else if let i = NSImage(contentsOf: it.url) { AnnotationWindowController.show(image: i, sourceURL: it.url) }
    }
}

enum HistoryWindow {
    private static var window: NSWindow?
    static func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 600), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        win.title = "Historique capture-pro"
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: HistoryView())
        win.center()
        window = win
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { _ in window = nil }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}


/// Flux d'images d'une zone d'écran (ScreenCaptureKit), copiées pour rester valides après le recyclage des tampons.
final class AreaGrabber: NSObject, SCStreamOutput {
    private var stream: SCStream?
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var seq = 0, taken = 0
    private let queue = DispatchQueue(label: "capturepro.areagrabber", qos: .userInteractive)

    func start(screen: NSScreen, rect: CGRect, excludeOwn: Bool = true) async throws {
        guard Permissions.screenRecording else { throw CaptureError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = content.displays.first(where: { $0.displayID == ScreenCapture.displayID(screen) }) ?? content.displays.first else {
            throw CaptureError.failed("Écran introuvable")
        }
        let cfg = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        let f = screen.frame
        cfg.sourceRect = CGRect(x: rect.minX - f.minX, y: f.maxY - rect.maxY, width: rect.width, height: rect.height)
        cfg.width = max(1, Int((rect.width * scale).rounded()))
        cfg.height = max(1, Int((rect.height * scale).rounded()))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = false
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.queueDepth = 4
        let filter = SCContentFilter(display: d, excludingWindows: excludeOwn ? ScreenCapture.ownWindows(content) : [])
        let st = SCStream(filter: filter, configuration: cfg, delegate: nil)
        try st.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await st.startCapture()
        stream = st
    }

    func stop() async {
        if let s = stream { try? await s.stopCapture() }
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let a = arr.first, let raw = a[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let px = CMSampleBufferGetImageBuffer(sb) else { return }
        lock.lock(); buffer = px; seq += 1; lock.unlock()
    }

    /// Image reçue depuis le dernier appel, nil s'il n'y en a pas de nouvelle.
    func takeNew() -> CGImage? {
        lock.lock(); let b = buffer; let isNew = seq != taken; taken = seq; lock.unlock()
        guard isNew, let b = b else { return nil }
        return Self.copy(b)
    }

    /// Dernière image connue (même si l'écran n'a pas changé).
    func latest() -> CGImage? {
        lock.lock(); let b = buffer; taken = seq; lock.unlock()
        return b.flatMap { Self.copy($0) }
    }

    private static func copy(_ b: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(b) else { return nil }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
        let bpr = CVPixelBufferGetBytesPerRow(b)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        // une seule recopie (mémoire à nous) : le tampon de ScreenCaptureKit est recyclé dès qu'on le relâche
        let data = Data(bytes: base, count: bpr * h)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
