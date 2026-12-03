import AppKit
import AVFoundation
import ScreenCaptureKit
import Combine
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

enum RecordKind { case display, area, window }

/// Pilote le cycle d'un enregistrement : sélection, décompte, démarrage, pause, arrêt, ouverture de l'éditeur.
final class RecordingController {
    static let shared = RecordingController()
    enum State { case idle, selecting, countdown, recording, finishing }
    private(set) var state: State = .idle { didSet { onChange?() } }
    var onChange: (() -> Void)?
    var onTick: ((String?) -> Void)?
    var isBusy: Bool { state != .idle }
    var isRecording: Bool { state == .recording }
    var isPaused: Bool { session?.isPaused ?? gif?.isPaused ?? false }

    private var session: RecordingSession?
    private var gif: GIFRecorder?
    private var asGIF = false
    private var bar: RecordingBar?
    private var preview: CameraPreviewPanel?
    private var keys: KeysOverlay?
    private var dim: DimOverlay?
    private var frameOverlay: RegionFrame?
    private var ticker: Timer?
    private var dndWasOn = false
    private var currentKind: RecordKind = .area
    private var recordingWindow = false
    private var setupRegion = CGRect.zero
    private var setupObserver: AnyCancellable?
    private var regionObserver: AnyCancellable?
    private var focusStart: Double?
    private var focusRanges: [CutRange] = []
    private var bubbleKeys: [BubbleKey] = []
    private var startBubble: (x: Double, y: Double, size: Double) = (0.88, 0.8, 0.24)

    // MARK: - Démarrage

    func start(kind: RecordKind, gif: Bool) {
        guard state == .idle else { if state == .recording { stop() }; return }
        guard Permissions.screenRecording else {
            Permissions.requestScreen()
            OnboardingWindow.show()
            return
        }
        asGIF = gif
        state = .selecting
        currentKind = kind
        chooseTarget(kind)
    }

    /// Après le choix de la zone : barre d'options (réglages, micro, caméra…), puis l'enregistrement démarre sur clic.
    private func confirm(target: CaptureTarget, region: CGRect, screen: NSScreen) {
        guard AppSettings.shared.recSetupAlways, !asGIF else {
            begin(target: target, region: region, screen: screen); return
        }
        // une fenêtre choisie reste une fenêtre quand on change la résolution (le fond comble le reste)
        let model = RegionModel(rect: region, canResize: true, screenFrame: screen.frame)
        if case .window = target { model.isWindow = true }
        var currentTarget = target
        // contour de la zone pendant le réglage : on voit ce qui sera filmé, y compris après un changement de résolution
        var outline: RegionFrame? = RegionFrame(region: region)
        startSetupPreview(region: region)
        regionObserver = model.$rect.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] r in
            guard let self = self else { return }
            currentTarget = .area(screen, r)
            AppSettings.shared.lastArea = r
            outline?.close(); outline = RegionFrame(region: r)
            // l'aperçu du sujet est recalé sur la nouvelle zone
            self.endSetupPreview()
            self.startSetupPreview(region: r)
        }
        RecordToolbarPanel.show(model: model, screen: screen) { [weak self] choice in
            guard let self = self else { return }
            self.setupObserver = nil
            self.regionObserver = nil
            outline?.close(); outline = nil
            let rect = model.rect
            switch choice {
            case .video: self.asGIF = false; self.begin(target: currentTarget, region: rect, screen: screen)
            case .gif: self.asGIF = true; self.endSetupPreview(); self.begin(target: currentTarget, region: rect, screen: screen)
            case .reselect: self.endSetupPreview(); self.chooseTarget(self.currentKind)
            case .cancel: self.endSetupPreview(); self.state = .idle
            }
        }
    }

    // MARK: - Aperçu du sujet avant l'enregistrement

    /// Affiche le sujet à l'écran dès qu'une source est choisie : on règle place, taille et forme avant de démarrer.
    private func startSetupPreview(region: CGRect) {
        setupRegion = region
        refreshSetupPreview()
        setupObserver = AppSettings.shared.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.refreshSetupPreview()
        }
    }

    private func refreshSetupPreview() {
        let s = AppSettings.shared
        let st = s.recStyle
        let wants = s.recCamera && (st.avatarSource == .camera || (st.avatarSource == .image && st.avatarImagePath != nil))
        guard wants else { endSetupPreview(); return }
        if preview == nil { preview = CameraPreviewPanel(near: setupRegion, style: st) }
        preview?.apply(style: st)
        if st.avatarSource == .camera {
            let id = s.cameraDeviceID
            Task { @MainActor in
                if await Permissions.ensure(.video) { self.preview?.startLocalPreview(deviceID: id) }
            }
        } else {
            preview?.stopLocalPreview()
        }
    }

    private func endSetupPreview() {
        setupObserver = nil
        preview?.close(); preview = nil
    }

    private func chooseTarget(_ kind: RecordKind) {
        switch kind {
        case .display:
            let s = NSScreen.underMouse
            confirm(target: .display(s), region: s.frame, screen: s)
        case .area:
            let initial = AppSettings.shared.rememberLastArea ? AppSettings.shared.lastArea : nil
            SelectionController.run(mode: .area, initial: initial, hint: "Dessine la zone à enregistrer · Tab : fenêtre · Échap : annuler") { [weak self] r in
                self?.afterSelection(r)
            }
        case .window:
            SelectionController.run(mode: .window, initial: nil, hint: "Clique sur la fenêtre à enregistrer · Tab : zone · Échap : annuler") { [weak self] r in
                self?.afterSelection(r)
            }
        }
    }

    private func afterSelection(_ r: SelectionResult?) {
        guard let r = r else { state = .idle; return }
        switch r {
        case .area(let screen, let rect):
            AppSettings.shared.lastArea = rect
            confirm(target: .area(screen, rect), region: rect, screen: screen)
        case .window(let w):
            let primaryH = NSScreen.screens.first?.frame.height ?? 0
            let region = CGRect(x: w.frame.minX, y: primaryH - w.frame.maxY, width: w.frame.width, height: w.frame.height)
            let screen = NSScreen.screens.first { $0.frame.intersects(region) } ?? NSScreen.underMouse
            confirm(target: .window(w), region: region, screen: screen)
        }
    }

    private func begin(target: CaptureTarget, region: CGRect, screen: NSScreen) {
        let s = AppSettings.shared
        // Permissions caméra et micro demandées avant de commencer
        Task { @MainActor in
            var useCam = s.recCamera && s.recStyle.avatarSource == .camera && !asGIF
            var useMic = s.recMic && !asGIF
            if useCam, !(await Permissions.ensure(.video)) { useCam = false; Toast.show("Caméra non autorisée : enregistrement sans caméra") }
            if useMic, !(await Permissions.ensure(.audio)) { useMic = false; Toast.show("Micro non autorisé : enregistrement sans micro") }
            self.state = .countdown
            Countdown.run(seconds: s.recCountdown, on: screen) { [weak self] _ in
                self?.launch(target: target, region: region, screen: screen, camera: useCam, mic: useMic)
            }
        }
    }

    private func launch(target: CaptureTarget, region: CGRect, screen: NSScreen, camera: Bool, mic: Bool) {
        let s = AppSettings.shared
        var excluded: [CGWindowID] = []
        if case .window = target { recordingWindow = true } else { recordingWindow = false }
        let b = RecordingBar(near: region, onScreen: screen)
        b.onStop = { [weak self] in self?.stop() }
        b.onPause = { [weak self] in self?.togglePause() }
        b.onDiscard = { [weak self] in self?.discard() }
        bar = b
        excluded.append(b.windowID)
        if s.recDimOutside {
            let d = DimOverlay(hole: region)
            dim = d
            excluded += d.windowIDs
        }
        if s.recShowFrame {
            let f = RegionFrame(region: region)
            frameOverlay = f
            excluded.append(f.windowID)
        }
        focusStart = nil; focusRanges = []; bubbleKeys = []
        let avatarImage = s.recStyle.avatarSource == .image && s.recStyle.avatarImagePath != nil
        if (camera || (s.recCamera && avatarImage)) && !asGIF {
            // la fenêtre du sujet choisie avant l'enregistrement est reprise telle quelle (place, taille, forme)
            let p = preview ?? CameraPreviewPanel(near: region, style: s.recStyle)
            if p.isFullscreen { p.toggleFullscreen() }
            p.commit()
            p.stopLocalPreview(wait: true)
            startBubble = p.currentBubble()
            p.onFocusChange = { [weak self] on in self?.focusChanged(on) }
            p.onMoved = { [weak self] in self?.bubbleMoved() }
            p.onSettled = { [weak self] in self?.bubbleMoved(force: true) }
            preview = p
            excluded.append(p.windowID)
        } else {
            preview?.close(); preview = nil
        }
        var opts = RecordingOptions()
        opts.excludedWindowIDs = excluded
        opts.fps = asGIF ? s.gifFPS : s.recFPS
        opts.showCursor = s.recShowCursor
        opts.systemAudio = s.recSystemAudio && !asGIF
        opts.mic = mic
        opts.camera = camera
        opts.micDeviceID = s.micDeviceID
        opts.cameraDeviceID = s.cameraDeviceID
        opts.hideDesktopIcons = s.hideDesktopIcons
        opts.maxHeight = s.recMaxHeight
        if s.recShowKeys && !asGIF {
            if Permissions.inputMonitoring { let k = KeysOverlay(region: region); k.start(); keys = k }
            else { Toast.show("Touches non affichées : autorise la surveillance du clavier dans Réglages Système") }
        }
        if s.recDoNotDisturb && !asGIF { DoNotDisturb.set(true) }

        Task { @MainActor in
            do {
                // laisse le système voir les nouvelles fenêtres avant de définir les exclusions
                try? await Task.sleep(nanoseconds: 250_000_000)
                if self.asGIF {
                    let g = GIFRecorder(target: target, fps: s.gifFPS, maxWidth: s.gifMaxWidth, quality: s.gifQuality, excluded: excluded)
                    try await g.start()
                    self.gif = g
                } else {
                    let rs = RecordingSession(target: target, options: opts)
                    rs.onError = { [weak self] msg in DispatchQueue.main.async { self?.failed(msg) } }
                    // aperçu caméra (exclu de la vidéo)
                    try await rs.start()
                    self.session = rs
                    if let cs = rs.captureSession { self.preview?.attach(cs); self.preview?.follow(rs) }
                }
                self.state = .recording
                playSound("Tink")
                self.startTicker()
            } catch {
                self.cleanupOverlays()
                self.state = .idle
                self.onTick?(nil)
                alert("L'enregistrement n'a pas démarré", error.localizedDescription)
            }
        }
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let s = self else { return }
            let t = s.session?.elapsed ?? s.gif?.elapsed ?? 0
            let paused = s.isPaused
            s.bar?.update(seconds: t, paused: paused)
            s.onTick?((paused ? "⏸ " : "● ") + Fmt.duration(t))
        }
        RunLoop.main.add(ticker!, forMode: .common)
    }

    /// Le sujet est déplacé ou redimensionné pendant l'enregistrement : on garde la trajectoire pour le montage.
    private func bubbleMoved(force: Bool = false) {
        guard state == .recording, let rs = session, let p = preview, !p.isFullscreen else { return }
        let t = rs.effectiveTime()
        // `force` : position finale d'un mouvement, toujours gardée (sinon un mouvement rapide perdrait sa taille finale)
        if !force, let last = bubbleKeys.last, t - last.t < 0.03 { return }
        if bubbleKeys.isEmpty { bubbleKeys.append(BubbleKey(t: 0, x: startBubble.x, y: startBubble.y, size: startBubble.size)) }
        let b = p.currentBubble()
        bubbleKeys.append(BubbleKey(t: t, x: b.x, y: b.y, size: b.size))
    }

    /// Double clic sur le sujet : ouvre ou ferme une plage plein écran (temps écran effectif).
    private func focusChanged(_ on: Bool) {
        guard let rs = session else { return }
        let t = rs.effectiveTime()
        if on { focusStart = t }
        else if let a = focusStart {
            if t - a > 0.05 { focusRanges.append(CutRange(start: a, end: t)) }
            focusStart = nil
        }
    }

    func togglePause() {
        guard state == .recording else { return }
        if let s = session {
            if s.isPaused { s.resume() } else { s.pause() }
        } else if let g = gif {
            if g.isPaused { g.resume() } else { g.pause() }
        } else { return }
        let t = session?.elapsed ?? gif?.elapsed ?? 0
        let paused = isPaused
        bar?.update(seconds: t, paused: paused)
        onTick?((paused ? "⏸ " : "● ") + Fmt.duration(t))
        playSound(paused ? "Pop" : "Tink")
    }

    /// Supprime l'enregistrement en cours sans l'enregistrer, après confirmation. La vidéo part à la corbeille.
    func discard() {
        guard state == .recording else { return }
        // l'enregistrement se met en pause pendant la question
        let wasPaused = isPaused
        if !wasPaused { session?.pause(); gif?.pause() }
        let confirmed = ConfirmDialog.ask(title: "Supprimer cet enregistrement ?",
                                          message: "Il ne sera pas enregistré. La vidéo sera placée dans la corbeille.",
                                          confirm: "Supprimer", cancel: "Continuer l'enregistrement")
        guard confirmed else {
            if !wasPaused { session?.resume(); gif?.resume() }
            return
        }
        state = .finishing
        ticker?.invalidate()
        onTick?("…")
        cleanupOverlays()
        Task { @MainActor in
            defer { self.state = .idle; self.onTick?(nil) }
            if let g = self.gif { self.gif = nil; await g.cancel() }
            else if let rs = self.session { self.session = nil; await rs.discard() }
            playSound("Funk")
            Toast.show("Enregistrement supprimé")
        }
    }

    private func failed(_ msg: String) {
        guard state == .recording else { return }
        alert("Enregistrement interrompu", msg + "\nCe qui a été enregistré est conservé.")
        stop()
    }

    // MARK: - Arrêt

    func stop() {
        guard state == .recording else { return }
        state = .finishing
        ticker?.invalidate()
        onTick?("…")
        if preview?.isFullscreen == true { focusChanged(false) }   // plage ouverte : fermée à l'arrêt
        cleanupOverlays()
        Task { @MainActor in
            defer { self.state = .idle; self.onTick?(nil) }
            if let g = self.gif {
                self.gif = nil
                do {
                    let url = try await g.stop()
                    playSound("Glass")
                    if let img = NSImage(contentsOf: url) {
                        QuickOverlay.show(image: img, fileURL: url, title: "GIF")
                    }
                    Toast.show("GIF enregistré")
                } catch { alert("GIF impossible", error.localizedDescription) }
                return
            }
            guard let rs = self.session else { return }
            self.session = nil
            do {
                let p = try await rs.stop()
                if AppSettings.shared.recCamera && AppSettings.shared.recStyle.avatarSource == .camera && !p.hasCamera {
                    Toast.show("La caméra n'a envoyé aucune image : le sujet n'est pas dans la vidéo", seconds: 5)
                }
                p.style = self.projectStyle(for: p)
                p.save()
                playSound("Glass")
                if AppSettings.shared.showQuickOverlay {
                    QuickOverlay.show(project: p)            // aperçu en bas à gauche : éditer, enregistrer, supprimer
                    if AppSettings.shared.openEditorAfterRecording { VideoEditorWindow.show(project: p) }
                } else {
                    VideoEditorWindow.show(project: p)
                }
            } catch { alert("Enregistrement impossible", error.localizedDescription) }
        }
    }

    /// Style du nouveau projet : réglages du panneau d'enregistrement + plages plein écran du sujet.
    private func projectStyle(for p: Project) -> Style {
        let s = AppSettings.shared
        var st = s.recStyle
        st.highlightClicks = s.recHighlightClicks
        st.sourceWidth = p.meta.screenWidth; st.sourceHeight = p.meta.screenHeight
        if recordingWindow {
            // fenêtre : vidéo à la résolution choisie, le fond défini comble le reste
            if st.aspect == .source { st.aspect = .r16x9 }
            st.outputHeight = Double(s.recMaxHeight)
        } else {
            // la zone filmée telle quelle : pas de fond, de marge, d'arrondi ni d'ombre autour de la vidéo
            st.aspect = .source
            st.padding = 0; st.cornerRadius = 0; st.shadow = 0
        }
        st.focusRanges = focusRanges
        if bubbleKeys.count > 1 {
            st.bubbleTrack = bubbleKeys
            st.bubbleX = bubbleKeys[0].x; st.bubbleY = bubbleKeys[0].y; st.bubbleSize = bubbleKeys[0].size
        }
        // le prochain enregistrement repart de la dernière place du sujet
        if let last = bubbleKeys.last {
            s.recStyle.bubbleX = last.x; s.recStyle.bubbleY = last.y; s.recStyle.bubbleSize = last.size
        }
        // l'image d'avatar est copiée dans le projet pour qu'il ne dépende pas de son emplacement d'origine
        if st.avatarSource == .image, let src = st.avatarImagePath {
            let dir = p.folder.appendingPathComponent("assets", isDirectory: true)
            let dst = dir.appendingPathComponent("avatar." + (URL(fileURLWithPath: src).pathExtension.isEmpty ? "png" : URL(fileURLWithPath: src).pathExtension))
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dst)
            if (try? FileManager.default.copyItem(atPath: src, toPath: dst.path)) != nil { st.avatarImagePath = dst.path }
        }
        if !s.recCamera || (st.avatarSource == .camera && !p.hasCamera) {
            st.avatarSource = .none; st.layout = .screenOnly; st.focusRanges = []
        } else {
            st.layout = .bubble
        }
        return st
    }

    private func cleanupOverlays() {
        bar?.close(); bar = nil
        preview?.close(); preview = nil
        keys?.stop(); keys = nil
        dim?.close(); dim = nil
        frameOverlay?.close(); frameOverlay = nil
        if AppSettings.shared.recDoNotDisturb { DoNotDisturb.set(false) }
    }
}

/// Active ou coupe « Ne pas déranger » via un raccourci Apple (macOS n'offre pas d'API publique).
enum DoNotDisturb {
    static func set(_ on: Bool) {
        let name = on ? AppSettings.shared.dndShortcutOn : AppSettings.shared.dndShortcutOff
        DispatchQueue.global().async {
            let (code, out) = runProcess("/usr/bin/shortcuts", ["run", name])
            if code != 0 {
                log("Ne pas déranger : raccourci « \(name) » introuvable ou en échec (\(out))")
                if on { Toast.show("Ne pas déranger : crée le raccourci « \(name) » dans l'app Raccourcis") }
            }
        }
    }
}

// MARK: - GIF

/// Enregistre l'écran en GIF animé.
final class GIFRecorder: NSObject, SCStreamOutput {
    private var stream: SCStream?
    private let target: CaptureTarget
    private let fps: Int
    private let maxWidth: Int
    private let quality: Double
    private let excluded: [CGWindowID]
    private var frames: [Data] = []
    private var lastKept = 0.0
    private var started = Date()
    private let queue = DispatchQueue(label: "capturepro.gif")
    private let lock = NSLock()
    private var outSize = CGSize.zero
    private var pausedSince: Date?
    private var pausedTotal = 0.0
    /// Durée enregistrée, pauses retranchées.
    var elapsed: Double {
        lock.lock(); defer { lock.unlock() }
        return max(0, Date().timeIntervalSince(started) - pausedTotal - (pausedSince.map { Date().timeIntervalSince($0) } ?? 0))
    }
    var isPaused: Bool { lock.lock(); defer { lock.unlock() }; return pausedSince != nil }
    func pause() { lock.lock(); if pausedSince == nil { pausedSince = Date() }; lock.unlock() }
    func resume() {
        lock.lock()
        if let p = pausedSince { pausedTotal += Date().timeIntervalSince(p); pausedSince = nil }
        lock.unlock()
    }

    init(target: CaptureTarget, fps: Int, maxWidth: Int, quality: Double, excluded: [CGWindowID]) {
        self.target = target; self.fps = max(1, fps); self.maxWidth = max(100, maxWidth); self.quality = quality; self.excluded = excluded
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ex = content.windows.filter { excluded.contains($0.windowID) }
        let cfg = SCStreamConfiguration()
        var filter: SCContentFilter
        var pts = CGSize.zero
        var scale: CGFloat = 2
        switch target {
        case .display(let s):
            guard let d = content.displays.first(where: { $0.displayID == ScreenCapture.displayID(s) }) ?? content.displays.first else { throw RecorderError.noDisplay }
            filter = SCContentFilter(display: d, excludingWindows: ex); pts = s.frame.size; scale = s.backingScaleFactor
        case .area(let s, let r):
            guard let d = content.displays.first(where: { $0.displayID == ScreenCapture.displayID(s) }) ?? content.displays.first else { throw RecorderError.noDisplay }
            filter = SCContentFilter(display: d, excludingWindows: ex)
            let f = s.frame
            cfg.sourceRect = CGRect(x: r.minX - f.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
            pts = r.size; scale = s.backingScaleFactor
        case .window(let w):
            guard let (d, r) = content.area(of: w) else { throw RecorderError.noDisplay }
            filter = SCContentFilter(display: d, excludingWindows: ex)
            cfg.sourceRect = CGRect(x: r.minX - d.frame.minX, y: r.minY - d.frame.minY, width: r.width, height: r.height)
            pts = r.size
            scale = NSScreen.screens.first(where: { ScreenCapture.displayID($0) == d.displayID })?.backingScaleFactor ?? 2
        }
        let wpx = min(CGFloat(maxWidth) * CGFloat(0.55 + 0.45 * quality), pts.width * scale)
        let k = wpx / (pts.width * scale)
        outSize = CGSize(width: floor(pts.width * scale * k), height: floor(pts.height * scale * k))
        cfg.width = Int(outSize.width); cfg.height = Int(outSize.height)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = AppSettings.shared.recShowCursor
        let s = SCStream(filter: filter, configuration: cfg, delegate: nil)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        stream = s
        started = Date()
        try await s.startCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let a = arr.first, let raw = a[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let px = CMSampleBufferGetImageBuffer(sb) else { return }
        if isPaused { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        if t - lastKept < 1.0 / Double(fps) * 0.9 { return }
        lastKept = t
        var cg: CGImage?
        VTCreateCGImageFromCVPixelBuffer(px, options: nil, imageOut: &cg)
        guard let img = cg else { return }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return }
        lock.lock(); frames.append(data as Data); lock.unlock()
    }

    /// Arrête la capture sans rien encoder.
    func cancel() async {
        if let s = stream { try? await s.stopCapture() }
        stream = nil
        lock.lock(); frames = []; lock.unlock()
    }

    func stop() async throws -> URL {
        if let s = stream { try? await s.stopCapture() }
        stream = nil
        lock.lock(); let fr = frames; frames = []; lock.unlock()
        guard !fr.isEmpty else { throw RecorderError.failed("Aucune image reçue pour le GIF.") }
        let url = AppSettings.shared.saveFolder.appendingPathComponent("GIF \(Fmt.stamp()).gif")
        try GIFEncoder.encode(frames: fr, fps: fps, to: url)
        return url
    }
}

enum GIFEncoder {
    static func encode(frames: [Data], fps: Int, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else {
            throw RecorderError.failed("Création du GIF impossible.")
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / Double(fps)]] as CFDictionary
        for d in frames {
            guard let src = CGImageSourceCreateWithData(d as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            CGImageDestinationAddImage(dest, img, props)
        }
        guard CGImageDestinationFinalize(dest) else { throw RecorderError.failed("Écriture du GIF impossible.") }
    }
}
