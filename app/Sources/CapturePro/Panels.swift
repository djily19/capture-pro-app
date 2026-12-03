import AppKit
import SwiftUI
import AVFoundation

/// Panneau flottant sans bordure, ne prend pas le focus.
class FloatingPanel: NSPanel {
    init(size: NSSize, level: NSWindow.Level = .statusBar) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }
    override var canBecomeKey: Bool { false }
}

/// Message bref en bas de l'écran.
enum Toast {
    private static var panel: FloatingPanel?
    static func show(_ text: String, seconds: Double = 2.2) {
        DispatchQueue.main.async {
            panel?.orderOut(nil)
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 14, weight: .medium)
            label.textColor = .white
            label.sizeToFit()
            let w = label.frame.width + 40, h: CGFloat = 40
            let p = FloatingPanel(size: NSSize(width: w, height: h), level: .screenSaver)
            let bg = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            bg.wantsLayer = true
            bg.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.92).cgColor
            bg.layer?.cornerRadius = 20
            label.frame.origin = NSPoint(x: 20, y: (h - label.frame.height) / 2)
            bg.addSubview(label)
            p.contentView = bg
            let vf = NSScreen.underMouse.visibleFrame
            p.setFrameOrigin(NSPoint(x: vf.midX - w / 2, y: vf.minY + 60))
            p.orderFrontRegardless()
            panel = p
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { if panel === p { p.orderOut(nil) } }
        }
    }

    /// Retire tout de suite le message affiché (utile avant d'ouvrir une fenêtre modale).
    static func hide() {
        DispatchQueue.main.async {
            panel?.orderOut(nil)
            panel = nil
        }
    }
}

/// Décompte plein écran avant une capture ou un enregistrement.
enum Countdown {
    static func run(seconds: Int, on screen: NSScreen, completion: @escaping (Bool) -> Void) {
        guard seconds > 0 else { completion(true); return }
        let size: CGFloat = 160
        let p = FloatingPanel(size: NSSize(width: size, height: size), level: .screenSaver)
        let label = NSTextField(labelWithString: "\(seconds)")
        label.font = .systemFont(ofSize: 88, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 28, width: size, height: 110)
        let bg = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.05, alpha: 0.82).cgColor
        bg.layer?.cornerRadius = 32
        bg.addSubview(label)
        p.contentView = bg
        p.setFrameOrigin(NSPoint(x: screen.frame.midX - size / 2, y: screen.frame.midY - size / 2))
        p.orderFrontRegardless()
        var n = seconds
        let t = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            n -= 1
            if n <= 0 {
                t.invalidate(); p.orderOut(nil)
                // laisse le temps à la fenêtre de disparaître de l'écran avant la capture
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { completion(true) }
            } else { label.stringValue = "\(n)" }
        }
        RunLoop.main.add(t, forMode: .common)
    }
}

/// Assombrit l'écran autour de la zone filmée.
final class DimOverlay {
    private var panels: [FloatingPanel] = []
    var windowIDs: [CGWindowID] { panels.map { CGWindowID($0.windowNumber) } }

    init(hole: CGRect) {
        for screen in NSScreen.screens where screen.frame.intersects(hole) || true {
            let p = FloatingPanel(size: screen.frame.size, level: .floating)
            p.ignoresMouseEvents = true
            let v = DimView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.hole = hole.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            p.contentView = v
            p.setFrame(screen.frame, display: true)
            p.orderFrontRegardless()
            panels.append(p)
        }
    }
    func close() { panels.forEach { $0.orderOut(nil) }; panels = [] }
}

final class DimView: NSView {
    var hole: CGRect = .zero
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.45).setFill()
        let p = NSBezierPath(rect: bounds)
        p.append(NSBezierPath(rect: hole))
        p.windingRule = .evenOdd
        p.fill()
    }
}

/// Affiche les touches pressées (ex. ⌘ C) pendant l'enregistrement.
final class KeysOverlay {
    private var panel: FloatingPanel?
    private var label: NSTextField!
    private var monitor: Any?
    private var local: Any?
    private var hideTimer: Timer?
    private let region: CGRect

    init(region: CGRect) { self.region = region }

    func start() {
        let p = FloatingPanel(size: NSSize(width: 100, height: 52), level: .screenSaver)
        let bg = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 52))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.88).cgColor
        bg.layer?.cornerRadius = 12
        bg.autoresizingMask = [.width, .height]
        label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 24, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.autoresizingMask = [.width]
        label.frame = NSRect(x: 0, y: 10, width: 100, height: 32)
        bg.addSubview(label)
        p.contentView = bg
        panel = p
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.handle(e) }
        local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.handle(e); return e }
    }

    private func handle(_ e: NSEvent) {
        let text = KeysOverlay.describe(e)
        guard !text.isEmpty, let p = panel else { return }
        label.stringValue = text
        label.sizeToFit()
        let w = max(80, label.frame.width + 40)
        p.setContentSize(NSSize(width: w, height: 52))
        label.frame = NSRect(x: 0, y: 10, width: w, height: 32)
        p.setFrameOrigin(NSPoint(x: region.midX - w / 2, y: region.minY + 40))
        p.orderFrontRegardless()
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak p] _ in p?.orderOut(nil) }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        if let m = local { NSEvent.removeMonitor(m) }
        hideTimer?.invalidate()
        panel?.orderOut(nil)
    }

    static func describe(_ e: NSEvent) -> String {
        var s = ""
        let f = e.modifierFlags
        if f.contains(.control) { s += "⌃ " }
        if f.contains(.option) { s += "⌥ " }
        if f.contains(.shift) { s += "⇧ " }
        if f.contains(.command) { s += "⌘ " }
        let special: [UInt16: String] = [36: "↩", 48: "⇥", 49: "Espace", 51: "⌫", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑", 117: "⌦", 76: "↩"]
        if let sp = special[e.keyCode] { return s + sp }
        guard let c = e.charactersIgnoringModifiers?.uppercased(), !c.isEmpty else { return "" }
        // une lettre seule sans modificateur est montrée aussi (démo de frappe)
        return s + c
    }
}

/// Correspondance entre la fenêtre du sujet (à l'écran, dans la zone filmée) et sa place dans la vidéo finale.
struct SubjectMapping {
    let region: CGRect
    let canvas: CGSize
    let fit: CGRect          // écran filmé dans le canvas (origine bas gauche)
    let minSide: CGFloat
    /// pixels du canvas par point d'écran
    var k: CGFloat { fit.width / max(1, region.width) }

    init(region: CGRect, style: Style) {
        self.region = region
        canvas = style.canvasSize
        minSide = min(canvas.width, canvas.height)
        let pad = CGFloat(style.padding) * minSide
        fit = CGRect(origin: .zero, size: canvas).insetBy(dx: pad, dy: pad).aspectFit(region.size)
    }

    /// Hauteur de la fenêtre (points) pour une taille de bulle donnée.
    func panelHeight(size: Double) -> CGFloat { CGFloat(size) * minSide / k }

    /// Centre de la fenêtre (coordonnées écran AppKit) depuis la position de la bulle dans la vidéo.
    func panelCenter(x: Double, y: Double) -> CGPoint {
        let relX = (CGFloat(x) * canvas.width - fit.minX) / fit.width
        let topOffset = canvas.height - fit.maxY
        let relY = (CGFloat(y) * canvas.height - topOffset) / fit.height
        return CGPoint(x: region.minX + relX * region.width, y: region.maxY - relY * region.height)
    }

    /// Réglages de bulle à partir de la fenêtre du sujet.
    func bubble(from frame: CGRect) -> (x: Double, y: Double, size: Double) {
        let relX = (frame.midX - region.minX) / region.width
        let relY = (region.maxY - frame.midY) / region.height
        let topOffset = canvas.height - fit.maxY
        let cx = fit.minX + relX * fit.width
        let cy = topOffset + relY * fit.height
        return (Double(min(max(cx / canvas.width, 0), 1)), Double(min(max(cy / canvas.height, 0), 1)),
                Double(min(max(frame.height * k / minSide, 0.08), 0.8)))
    }
}

/// Hôte de l'aperçu du sujet : déplacement et redimensionnement à la souris, double clic = plein écran.
final class SubjectHostView: NSView {
    var cornerRadiusFor: ((CGSize) -> CGFloat)?
    var onDoubleClick: (() -> Void)?
    var onGeometryChanged: (() -> Void)?
    var onGeometryLive: (() -> Void)?
    var ratio: CGFloat = 1
    var fullscreen = false { didSet { grip.isHidden = fullscreen; needsLayout = true } }
    let grip = NSImageView()
    private var startMouse = NSPoint.zero
    private var startFrame = NSRect.zero
    private var resizing = false
    private var moved = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        grip.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right.circle.fill", accessibilityDescription: "Redimensionner")?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .semibold))
        grip.contentTintColor = .white
        grip.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
        addSubview(grip)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.sublayers?.forEach { if $0 !== grip.layer { $0.frame = bounds } }   // pas la poignée : sa position est gérée plus bas
        layer?.cornerRadius = fullscreen ? 0 : (cornerRadiusFor?(bounds.size) ?? 0)
        layer?.borderWidth = fullscreen ? 0 : 3
        // la poignée est placée DANS la forme, au bas à droite : sur un cercle ou un carré arrondi, le coin du cadre est
        // vide (transparent) et un clic y traverserait la fenêtre
        let r = layer?.cornerRadius ?? 0
        let inset = r * 0.293 + 16
        grip.frame = NSRect(x: bounds.maxX - inset - 12, y: inset - 12, width: 24, height: 24)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with e: NSEvent) {
        guard let w = window else { return }
        startMouse = NSEvent.mouseLocation; startFrame = w.frame; moved = false
        let p = convert(e.locationInWindow, from: nil)
        resizing = !fullscreen && hypot(p.x - grip.frame.midX, p.y - grip.frame.midY) < 22
        if e.clickCount == 2 { onDoubleClick?() }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let w = window, !fullscreen else { return }
        let m = NSEvent.mouseLocation
        let dx = m.x - startMouse.x, dy = m.y - startMouse.y
        if abs(dx) + abs(dy) > 2 { moved = true }
        if resizing {
            let h = max(56, startFrame.height + (dx / ratio - dy) / 2)
            w.setFrame(NSRect(x: startFrame.minX, y: startFrame.maxY - h, width: h * ratio, height: h), display: true)
        } else {
            w.setFrameOrigin(NSPoint(x: startFrame.minX + dx, y: startFrame.minY + dy))
        }
        onGeometryLive?()
    }

    override func mouseUp(with e: NSEvent) { if moved { onGeometryChanged?() } }

    /// Molette ou pincement du trackpad sur le sujet : agrandit (haut) ou réduit (bas), autour de son centre.
    private var scrollTimer: Timer?
    override func scrollWheel(with e: NSEvent) {
        guard let w = window, !fullscreen else { return }
        let step = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 6
        let h = min(max(56, w.frame.height + step), 1400)
        let c = NSPoint(x: w.frame.midX, y: w.frame.midY)
        w.setFrame(NSRect(x: c.x - h * ratio / 2, y: c.y - h / 2, width: h * ratio, height: h), display: true)
        onGeometryLive?()
        scrollTimer?.invalidate()
        scrollTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in self?.onGeometryChanged?() }
    }

    override func magnify(with e: NSEvent) {
        guard let w = window, !fullscreen else { return }
        let h = min(max(56, w.frame.height * (1 + e.magnification)), 1400)
        let c = NSPoint(x: w.frame.midX, y: w.frame.midY)
        w.setFrame(NSRect(x: c.x - h * ratio / 2, y: c.y - h / 2, width: h * ratio, height: h), display: true)
        onGeometryLive?()
        if e.phase == .ended { onGeometryChanged?() }
    }
}

/// Fenêtre du sujet : visible dès le choix de la source, avant même l'enregistrement, pour régler sa place, sa taille
/// et sa forme. Exclue de la vidéo (le sujet est rendu au montage). Double clic : plein écran, puis retour.
final class CameraPreviewPanel {
    private(set) var panel: FloatingPanel
    private var layer: AVCaptureVideoPreviewLayer?
    private var imageLayer: CALayer?
    private let host: SubjectHostView
    private var shape: AvatarShape
    private var style: Style
    private let region: CGRect
    private var smallFrame = NSRect.zero
    private var ownSession: AVCaptureSession?
    private var ownDeviceID: String?
    private let live = LiveCameraRenderer()
    private var liveLayer: CALayer?
    private weak var recordingSession: RecordingSession?
    private(set) var isFullscreen = false
    /// Appelé à chaque bascule, avec le nouvel état plein écran.
    var onFocusChange: ((Bool) -> Void)?
    /// Appelé en continu pendant un déplacement ou un redimensionnement (pour enregistrer le mouvement).
    var onMoved: (() -> Void)? { didSet { host.onGeometryLive = onMoved } }
    /// Appelé quand le mouvement est terminé (relâchement de la souris, fin de molette) : enregistre la position finale.
    var onSettled: (() -> Void)?

    /// Place et taille actuelles du sujet, en réglages de bulle.
    func currentBubble() -> (x: Double, y: Double, size: Double) {
        SubjectMapping(region: region, style: style).bubble(from: isFullscreen ? smallFrame : panel.frame)
    }

    init(near region: CGRect, style: Style) {
        self.region = region
        self.style = style
        shape = style.shape
        let map = SubjectMapping(region: region, style: style)
        let h = map.panelHeight(size: style.bubbleSize)
        let w = h * CGFloat(style.shape.ratio)
        panel = FloatingPanel(size: NSSize(width: w, height: h), level: .floating)
        panel.ignoresMouseEvents = false
        host = SubjectHostView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        host.layer?.masksToBounds = true
        host.layer?.borderColor = NSColor.white.cgColor
        host.layer?.backgroundColor = NSColor(white: 0.1, alpha: 1).cgColor
        host.ratio = CGFloat(style.shape.ratio)
        host.cornerRadiusFor = { [weak self] size in
            self?.shape == .circle ? size.height / 2 : size.height * 0.22
        }
        panel.contentView = host
        let c = map.panelCenter(x: style.bubbleX, y: style.bubbleY)
        panel.setFrameOrigin(NSPoint(x: c.x - w / 2, y: c.y - h / 2))
        host.onDoubleClick = { [weak self] in self?.toggleFullscreen() }
        host.onGeometryChanged = { [weak self] in self?.commit(); self?.onSettled?() }
        let ll = CALayer()
        ll.contentsGravity = .resizeAspectFill
        ll.frame = host.bounds
        ll.isHidden = true
        host.layer?.insertSublayer(ll, at: 0)
        liveLayer = ll
        live.onImage = { [weak ll] img in ll?.contents = img }
        showImageIfNeeded()
        syncLive()
        panel.orderFrontRegardless()
    }

    /// Retouche ou fond à montrer en direct : l'aperçu passe par le même rendu que le montage.
    private var needsLive: Bool {
        style.avatarSource == .camera && (style.camBackground != .none || style.hasCamAdjustments)
    }

    private func syncLive() {
        live.update(style: style, enabled: needsLive)
        liveLayer?.isHidden = !needsLive
        layer?.isHidden = needsLive || style.avatarSource == .image
    }

    /// Branche l'aperçu retouché sur les images de la session d'enregistrement.
    func follow(_ rs: RecordingSession) {
        recordingSession = rs
        rs.onCameraFrame = { [weak live] sb in live?.submit(sb) }
    }

    /// Reporte la place et la taille choisies dans les réglages d'enregistrement (utilisés pour la vidéo finale).
    func commit() {
        guard !isFullscreen else { return }
        let b = SubjectMapping(region: region, style: style).bubble(from: isFullscreen ? smallFrame : panel.frame)
        var st = AppSettings.shared.recStyle
        st.bubbleX = b.x; st.bubbleY = b.y; st.bubbleSize = b.size
        style = st
        AppSettings.shared.recStyle = st
    }

    /// Applique forme, taille et source modifiées dans les menus.
    func apply(style new: Style) {
        guard !isFullscreen else { style = new; return }
        let oldSource = style.avatarSource, oldImage = style.avatarImagePath
        style = new
        let map = SubjectMapping(region: region, style: new)
        let h = map.panelHeight(size: new.bubbleSize)
        let w = h * CGFloat(new.shape.ratio)
        if abs(h - panel.frame.height) > 1 || abs(w - panel.frame.width) > 1 || new.shape != shape {
            shape = new.shape
            host.ratio = CGFloat(new.shape.ratio)
            let c = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
            panel.setFrame(NSRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), display: true)
            host.needsLayout = true
        }
        if oldSource != new.avatarSource || oldImage != new.avatarImagePath { showImageIfNeeded() }
        syncLive()
    }

    private func showImageIfNeeded() {
        imageLayer?.removeFromSuperlayer(); imageLayer = nil
        if style.avatarSource == .image, let path = style.avatarImagePath, let img = NSImage(contentsOfFile: path) {
            let l = CALayer()
            l.contents = img
            l.contentsGravity = .resizeAspectFill
            l.frame = host.bounds
            host.layer?.insertSublayer(l, at: 0)
            imageLayer = l
            layer?.isHidden = true
            liveLayer?.isHidden = true
        } else {
            layer?.isHidden = needsLive
        }
    }

    /// Aperçu direct de la caméra avant l'enregistrement (session propre, arrêtée au démarrage).
    func startLocalPreview(deviceID: String) {
        if ownSession != nil, ownDeviceID == deviceID { return }
        stopLocalPreview()
        guard let dev = RecordingSession.videoDevice(id: deviceID), let input = try? AVCaptureDeviceInput(device: dev) else { return }
        let s = AVCaptureSession()
        guard s.canAddInput(input) else { return }
        s.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(live, queue: live.queue)
        if s.canAddOutput(out) { s.addOutput(out) }
        ownSession = s; ownDeviceID = deviceID
        attach(s)
        DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
    }

    /// `wait` : attend l'arrêt complet, pour libérer la caméra (iPhone compris) avant que l'enregistrement la reprenne.
    func stopLocalPreview(wait: Bool = false) {
        guard let s = ownSession else { return }
        ownSession = nil; ownDeviceID = nil
        if wait { s.stopRunning(); s.inputs.forEach { s.removeInput($0) } }
        else { DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() } }
    }

    func toggleFullscreen() {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        if isFullscreen {
            panel.setFrame(smallFrame, display: true)
        } else {
            smallFrame = panel.frame
            panel.setFrame(screen.frame, display: true)
        }
        isFullscreen.toggle()
        host.fullscreen = isFullscreen
        host.layoutSubtreeIfNeeded()
        onFocusChange?(isFullscreen)
    }

    func attach(_ session: AVCaptureSession) {
        layer?.removeFromSuperlayer()
        let l = AVCaptureVideoPreviewLayer(session: session)
        l.videoGravity = .resizeAspectFill
        l.frame = host.bounds
        l.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))   // aperçu en miroir
        host.layer?.insertSublayer(l, at: 0)
        layer = l
        l.isHidden = style.avatarSource == .image || needsLive
    }
    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }
    func close() {
        recordingSession?.onCameraFrame = nil
        stopLocalPreview()
        panel.orderOut(nil)
    }
}

/// Contour permanent de la zone filmée pendant l'enregistrement (exclu de la vidéo).
final class RegionFrame {
    private let panel: FloatingPanel
    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }

    init(region: CGRect) {
        panel = FloatingPanel(size: region.size, level: .floating)
        panel.ignoresMouseEvents = true
        panel.contentView = RegionFrameView(frame: NSRect(origin: .zero, size: region.size))
        panel.setFrame(region, display: true)
        panel.orderFrontRegardless()
    }
    func close() { panel.orderOut(nil) }
}

private final class RegionFrameView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1.5, dy: 1.5)
        // trait blanc sous le trait rouge : visible sur fond clair comme sur fond sombre
        for (color, width) in [(NSColor.white.withAlphaComponent(0.85), 3.0), (NSColor.systemRed, 1.5)] {
            color.setStroke()
            let p = NSBezierPath(rect: r)
            p.lineWidth = width
            p.setLineDash([8, 5], count: 2, phase: 0)
            p.stroke()
        }
    }
}

/// Barre de contrôle pendant l'enregistrement : durée, pause, arrêt.
final class RecordingBar {
    let panel: FloatingPanel
    private let timeLabel = NSTextField(labelWithString: "00:00")
    private let pauseButton = NSButton()
    private let dot = NSView()
    var onStop: (() -> Void)?
    var onPause: (() -> Void)?
    var onDiscard: (() -> Void)?
    private var blink: Timer?

    init(near region: CGRect, onScreen screen: NSScreen) {
        let w: CGFloat = 272, h: CGFloat = 46
        panel = FloatingPanel(size: NSSize(width: w, height: h), level: .screenSaver)
        panel.ignoresMouseEvents = false
        panel.isMovableByWindowBackground = true
        let bg = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.94).cgColor
        bg.layer?.cornerRadius = 23
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 5
        dot.frame = NSRect(x: 18, y: 18, width: 10, height: 10)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.frame = NSRect(x: 38, y: 12, width: 64, height: 22)
        pauseButton.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "Pause")
        pauseButton.isBordered = false
        pauseButton.contentTintColor = .white
        pauseButton.target = self; pauseButton.action = #selector(pauseTap)
        pauseButton.frame = NSRect(x: 146, y: 8, width: 36, height: 30)
        let trash = NSButton()
        trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Supprimer l'enregistrement")
        trash.isBordered = false
        trash.contentTintColor = .white
        trash.toolTip = "Supprimer l'enregistrement sans le garder"
        trash.target = self; trash.action = #selector(discardTap)
        trash.frame = NSRect(x: 108, y: 8, width: 36, height: 30)
        let stop = NSButton(title: "Arrêter", target: self, action: #selector(stopTap))
        stop.bezelStyle = .rounded
        stop.contentTintColor = .white
        stop.bezelColor = .systemRed
        stop.frame = NSRect(x: 188, y: 8, width: 72, height: 30)
        [dot, timeLabel, trash, pauseButton, stop].forEach { bg.addSubview($0) }
        panel.contentView = bg
        // sous la zone si possible, sinon à l'intérieur en bas
        let vf = screen.visibleFrame
        var y = region.minY - h - 12
        if y < vf.minY + 4 { y = region.minY + 14 }
        let x = min(max(vf.minX + 8, region.midX - w / 2), vf.maxX - w - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        panel.orderFrontRegardless()
        startBlink()
    }
    private func startBlink() {
        blink?.invalidate()
        blink = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            guard let s = self else { return }
            s.dot.layer?.opacity = s.dot.layer?.opacity == 1 ? 0.25 : 1
        }
    }
    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }
    @objc private func stopTap() { onStop?() }
    @objc private func pauseTap() { onPause?() }
    @objc private func discardTap() { onDiscard?() }
    func update(seconds: Double, paused: Bool) {
        timeLabel.stringValue = Fmt.duration(seconds)
        pauseButton.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: "Pause")
        pauseButton.toolTip = paused ? "Reprendre" : "Mettre en pause"
        timeLabel.textColor = paused ? .systemOrange : .white
        dot.layer?.backgroundColor = (paused ? NSColor.systemOrange : NSColor.systemRed).cgColor
        if paused { dot.layer?.opacity = 1; blink?.invalidate(); blink = nil }
        else if blink == nil { startBlink() }
    }
    func close() { blink?.invalidate(); panel.orderOut(nil) }
}

/// Fenêtre de confirmation à fond opaque (l'alerte système est translucide et se lit mal sur un écran chargé).
final class ConfirmDialog: NSPanel {
    private var result = false

    override var canBecomeKey: Bool { true }

    /// Affiche la question en modal. Retourne true si l'utilisateur choisit l'action destructive.
    static func ask(title: String, message: String, confirm: String, cancel: String, on screen: NSScreen? = nil) -> Bool {
        let d = ConfirmDialog(title: title, message: message, confirm: confirm, cancel: cancel)
        let f = (screen ?? NSScreen.underMouse).frame
        d.setFrameOrigin(NSPoint(x: f.midX - d.frame.width / 2, y: f.midY - d.frame.height / 2 + 60))
        NSApp.activate(ignoringOtherApps: true)
        d.makeKeyAndOrderFront(nil)
        NSApp.runModal(for: d)
        d.orderOut(nil)
        return d.result
    }

    private init(title: String, message: String, confirm: String, cancel: String) {
        let w: CGFloat = 380, h: CGFloat = 170
        super.init(contentRect: NSRect(x: 0, y: 0, width: w, height: h), styleMask: [.borderless],
                   backing: .buffered, defer: false)
        level = .screenSaver + 1
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
        bg.layer?.cornerRadius = 16
        bg.layer?.borderWidth = 1
        bg.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor

        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 16, weight: .semibold)
        t.textColor = .white
        t.frame = NSRect(x: 24, y: h - 48, width: w - 48, height: 22)

        let m = NSTextField(wrappingLabelWithString: message)
        m.font = .systemFont(ofSize: 13)
        m.textColor = NSColor(white: 0.85, alpha: 1)
        m.frame = NSRect(x: 24, y: 64, width: w - 48, height: 52)

        let ok = NSButton(title: confirm, target: self, action: #selector(okTap))
        ok.bezelStyle = .rounded
        ok.bezelColor = .systemRed
        ok.contentTintColor = .white
        ok.frame = NSRect(x: w - 24 - 110, y: 20, width: 110, height: 30)
        let no = NSButton(title: cancel, target: self, action: #selector(cancelTap))
        no.bezelStyle = .rounded
        no.keyEquivalent = "\r"
        no.frame = NSRect(x: w - 24 - 110 - 8 - 190, y: 20, width: 190, height: 30)

        [t, m, ok, no].forEach { bg.addSubview($0) }
        contentView = bg
    }

    @objc private func okTap() { result = true; NSApp.stopModal() }
    @objc private func cancelTap() { result = false; NSApp.stopModal() }
    override func cancelOperation(_ sender: Any?) { cancelTap() }
}
