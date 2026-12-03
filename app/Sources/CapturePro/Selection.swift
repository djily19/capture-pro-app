import AppKit
import ScreenCaptureKit

enum SelectionResult {
    case area(NSScreen, CGRect)      // rect global AppKit
    case window(SCWindow)
}

enum SelectionMode { case area, window }

/// Autorise le curseur de l'app (réticule) même quand une autre app est active.
@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSSetConnectionProperty") private func CGSSetConnectionProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32

/// Fenêtre plein écran sans bordure. Elle prend le clavier, sauf en mode « passif » :
/// l'app qui était devant garde alors le focus, donc ses menus et popups (extension Chrome…) restent ouverts.
final class OverlayWindow: NSPanel {
    var takesKey = true
    /// Cadre de l'écran pour lequel l'overlay a été créé, et réservation en cours.
    var poolFrame: CGRect = .zero
    var inUse = false
    override var canBecomeKey: Bool { takesKey }
    override var canBecomeMain: Bool { false }
}


/// Overlays gardés en vie entre deux sélections : les recréer coûte des dizaines de millisecondes
/// et le premier dessin d'une fenêtre neuve se voit. Ils sont simplement masqués après usage.
enum OverlayPool {
    private static var cache: [OverlayWindow] = []

    static func window(for screen: NSScreen) -> OverlayWindow {
        if let w = cache.first(where: { $0.poolFrame == screen.frame && !$0.inUse }) {
            w.inUse = true
            return w
        }
        let w = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false, screen: screen)
        w.hidesOnDeactivate = false
        w.level = .screenSaver
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = false
        w.acceptsMouseMovedEvents = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let v = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
        v.screen = screen
        w.contentView = v
        w.setFrame(screen.frame, display: false)
        w.poolFrame = screen.frame
        w.inUse = true
        cache.append(w)
        return w
    }

    static func release(_ w: OverlayWindow) {
        w.orderOut(nil)
        (w.contentView as? SelectionView)?.reset()
        w.inUse = false
        // écran débranché ou résolution changée : l'overlay correspondant n'a plus lieu d'être
        let frames = NSScreen.screens.map(\.frame)
        cache.removeAll { !$0.inUse && !frames.contains($0.poolFrame) }
    }

    /// Prépare les overlays au démarrage : AppKit, polices et curseurs sont chargés hors du chemin critique.
    static func prewarm() {
        for screen in NSScreen.screens {
            let w = window(for: screen)
            w.alphaValue = 0
            w.orderFrontRegardless()
            (w.contentView as? SelectionView)?.display()
            DispatchQueue.main.async {
                w.orderOut(nil)
                w.alphaValue = 1
                release(w)
            }
        }
        _ = NSCursor.invisible
    }
}

/// Sélection d'une zone ou d'une fenêtre à l'écran, sur tous les écrans.
final class SelectionController {
    private var windows: [OverlayWindow] = []
    private var completion: ((SelectionResult?) -> Void)?
    private var finished = false
    /// Mode passif : l'overlay ne prend ni le focus ni le clavier (les touches viennent d'un moniteur global).
    private var passive = false
    private var keyMonitors: [Any] = []
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var watchdog: Timer?
    var windowList: [(frame: CGRect, window: SCWindow)] = []   // frames AppKit globales
    private(set) var mode: SelectionMode

    private static var current: SelectionController?
    /// Instant où la sélection a été déclenchée, pour mesurer le délai jusqu'au premier dessin.
    static var requestedAt: CFAbsoluteTime = 0
    static var firstPaintLogged = false

    static func run(mode: SelectionMode, initial: CGRect?, hint: String, completion: @escaping (SelectionResult?) -> Void) {
        if requestedAt == 0 { requestedAt = CFAbsoluteTimeGetCurrent() }
        firstPaintLogged = false
        current?.finish(nil)
        let c = SelectionController(mode: mode)
        current = c
        c.start(initial: initial, hint: hint, completion: completion)
    }

    private init(mode: SelectionMode) { self.mode = mode }

    /// Annule la sélection en cours (banc d'essai).
    static func cancelCurrent() { current?.finish(nil) }

    private func start(initial: CGRect?, hint: String, completion: @escaping (SelectionResult?) -> Void) {
        self.completion = completion
        // valeur en cache : interroger TCC coûte une quinzaine de millisecondes, hors de question sur ce chemin
        passive = Permissions.inputMonitoring
        // overlays repris au pool : rien à allouer, le réticule n'attend aucun appel système
        for screen in NSScreen.screens {
            let w = OverlayPool.window(for: screen)
            w.takesKey = !passive
            guard let v = w.contentView as? SelectionView else { continue }
            v.reset()
            v.controller = self
            v.screen = screen
            v.hint = hint
            v.mode = mode
            if let i = initial, screen.frame.intersects(i) {
                v.rememberedRect = i.intersection(screen.frame).offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            }
            windows.append(w)
        }
        // dessin dans le tour de boucle courant : le réticule est à l'écran avant tout le reste
        for w in windows {
            w.orderFrontRegardless()
            w.contentView?.displayIfNeeded()
        }
        (mode == .area ? NSCursor.invisible : NSCursor.crosshair).set()
        if passive {
            let cid = CGSMainConnectionID()
            _ = CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
            // clics et touches interceptés : ils n'atteignent jamais l'app de dessous, donc son menu reste ouvert
            if !installTap() { installKeyMonitors() }
        } else {
            // activation différée d'un tour : elle coûte une vingtaine de millisecondes, le réticule ne l'attend pas
            let mouse = NSEvent.mouseLocation
            let key = windows.first { $0.frame.contains(mouse) } ?? windows.first
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.finished else { return }
                NSApp.activate(ignoringOtherApps: true)
                key?.makeKeyAndOrderFront(nil)
                key?.makeFirstResponder(key?.contentView)
                (self.mode == .area ? NSCursor.invisible : NSCursor.crosshair).set()
            }
        }
        loadWindowList()
        // l'inventaire des fenêtres sera demandé juste après par la capture : autant l'avoir déjà
        ScreenCapture.prefetchContent()
    }

    /// Liste des fenêtres (mode fenêtre et bascule Tab) : chargée après l'affichage, car
    /// SCShareableContent met parfois plusieurs centaines de millisecondes à répondre.
    private func loadWindowList() {
        Task { @MainActor in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
                  !self.finished else { return }
            let primaryH = NSScreen.screens.first?.frame.height ?? 0
            let me = getpid()
            self.windowList = content.windows.filter {
                $0.windowLayer == 0 && $0.isOnScreen && $0.frame.width > 40 && $0.frame.height > 40
                    && $0.owningApplication?.processID != me
                    && ($0.owningApplication?.bundleIdentifier != "com.apple.dock")
            }.map { w in
                (CGRect(x: w.frame.minX, y: primaryH - w.frame.maxY, width: w.frame.width, height: w.frame.height), w)
            }
            if self.mode == .window {
                for w in self.windows { (w.contentView as? SelectionView)?.refreshHover() }
            }
        }
    }

    /// Intercepte souris et touches de la sélection avant toute app (demande l'autorisation Accessibilité).
    /// Retourne false si impossible : on retombe sur le moniteur global, où un clic ferme le menu de l'autre app.
    private func installTap() -> Bool {
        func bit(_ t: CGEventType) -> CGEventMask { 1 << CGEventMask(t.rawValue) }
        let mask = bit(.leftMouseDown) | bit(.leftMouseUp) | bit(.leftMouseDragged)
            | bit(.rightMouseDown) | bit(.rightMouseUp) | bit(.rightMouseDragged)
            | bit(.otherMouseDown) | bit(.otherMouseUp) | bit(.otherMouseDragged)
            | bit(.keyDown) | bit(.keyUp)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            let c = Unmanaged<SelectionController>.fromOpaque(refcon).takeUnretainedValue()
            return c.handleTap(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: callback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log("sélection : interception impossible (autorisation Accessibilité ?)")
            return false
        }
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t; tapSource = src
        // garde-fou : la souris est captée tant que la sélection dure, elle ne doit jamais rester bloquée
        watchdog = Timer.scheduledTimer(withTimeInterval: 180, repeats: false) { [weak self] _ in self?.finish(nil) }
        return true
    }

    /// Retourne true pour avaler l'événement.
    fileprivate func handleTap(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return false
        }
        if type == .keyDown || type == .keyUp {
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            guard [53, 36, 76, 48, 49].contains(code) else { return false }
            let p = NSEvent.mouseLocation
            guard let v = (windows.first { $0.frame.contains(p) } ?? windows.first)?.contentView as? SelectionView else { return false }
            v.keyed(code, down: type == .keyDown)
            return true
        }
        // position globale (origine haut gauche) -> AppKit (origine bas gauche)
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let g = CGPoint(x: event.location.x, y: primaryH - event.location.y)
        guard let w = windows.first(where: { $0.frame.contains(g) }), let v = w.contentView as? SelectionView else { return true }
        let p = CGPoint(x: g.x - w.frame.minX, y: g.y - w.frame.minY)
        switch type {
        case .leftMouseDown: v.pressed(at: p)
        case .leftMouseDragged: v.dragged(to: p, shift: event.flags.contains(.maskShift))
        case .leftMouseUp: v.released()
        default: break
        }
        return true
    }

    private func removeTap() {
        watchdog?.invalidate(); watchdog = nil
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; tapSource = nil
    }

    /// Mode passif : relaie Échap, Entrée, Tab et Espace à la vue sous la souris.
    private func installKeyMonitors() {
        let handler: (NSEvent) -> Void = { [weak self] e in
            guard let self = self, [53, 36, 76, 48, 49].contains(e.keyCode) else { return }
            let p = NSEvent.mouseLocation
            let w = self.windows.first { $0.frame.contains(p) } ?? self.windows.first
            guard let v = w?.contentView as? SelectionView else { return }
            if e.type == .keyDown { v.keyDown(with: e) } else { v.keyUp(with: e) }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp], handler: handler) { keyMonitors.append(m) }
    }

    func setMode(_ m: SelectionMode) {
        mode = m
        for w in windows { (w.contentView as? SelectionView)?.mode = m; w.contentView?.needsDisplay = true }
        if m == .window, windowList.isEmpty { loadWindowList() }
    }

    func windowAt(_ p: CGPoint) -> (CGRect, SCWindow)? {
        windowList.first { $0.frame.contains(p) }.map { ($0.frame, $0.window) }
    }

    func finish(_ r: SelectionResult?) {
        guard !finished else { return }
        finished = true
        removeTap()
        keyMonitors.forEach { NSEvent.removeMonitor($0) }
        keyMonitors = []
        windows.forEach { w in
            (w.contentView as? SelectionView)?.controller = nil
            OverlayPool.release(w)
        }
        windows = []
        NSCursor.arrow.set()
        SelectionController.current = nil
        let c = completion
        completion = nil
        DispatchQueue.main.async { c?(r) }
    }
}

final class SelectionView: NSView {
    weak var controller: SelectionController?
    var screen: NSScreen!
    var hint = ""
    var mode: SelectionMode = .area { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var rememberedRect: CGRect?
    private var start: CGPoint?
    private var current: CGPoint?
    private var rect: CGRect?
    private var hover: (CGRect, SCWindow)?
    private var spaceDown = false
    private var mouse: CGPoint = .zero
    private var mouseKnown = false

    /// Remet la vue à neuf avant réutilisation depuis le pool.
    func reset() {
        start = nil; current = nil; rect = nil; hover = nil
        spaceDown = false; mouseKnown = false; mouse = .zero
        rememberedRect = nil
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: mode == .area ? .invisible : .crosshair) }

    private func globalPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + screen.frame.minX, y: p.y + screen.frame.minY) }

    override func mouseMoved(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil); mouseKnown = true
        (mode == .area ? NSCursor.invisible : NSCursor.crosshair).set()
        if mode == .window { hover = controller?.windowAt(globalPoint(mouse)) }
        needsDisplay = true
    }

    /// Recalcule la fenêtre survolée sans attendre un mouvement de souris (liste arrivée après coup).
    func refreshHover() {
        guard mode == .window else { return }
        if !mouseKnown {
            let m = NSEvent.mouseLocation
            mouse = CGPoint(x: m.x - screen.frame.minX, y: m.y - screen.frame.minY)
            mouseKnown = true
        }
        hover = controller?.windowAt(globalPoint(mouse))
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) { pressed(at: convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { dragged(to: convert(event.locationInWindow, from: nil), shift: event.modifierFlags.contains(.shift)) }
    override func mouseUp(with event: NSEvent) { released() }

    func pressed(at p: CGPoint) {
        mouse = p; mouseKnown = true
        if mode == .window {
            if let h = controller?.windowAt(globalPoint(p)) { controller?.finish(.window(h.1)) }
            return
        }
        start = p; current = p; rect = nil; rememberedRect = nil
        needsDisplay = true
    }

    func dragged(to p: CGPoint, shift: Bool) {
        mouse = p; mouseKnown = true
        guard let s = start else { return }
        if spaceDown, let r = rect {
            let dx = p.x - (current?.x ?? p.x), dy = p.y - (current?.y ?? p.y)
            rect = r.offsetBy(dx: dx, dy: dy)
            start = CGPoint(x: s.x + dx, y: s.y + dy)
        } else {
            var q = p
            if shift {
                let d = max(abs(p.x - s.x), abs(p.y - s.y))
                q = CGPoint(x: s.x + (p.x >= s.x ? d : -d), y: s.y + (p.y >= s.y ? d : -d))
            }
            rect = CGRect(x: min(s.x, q.x), y: min(s.y, q.y), width: abs(q.x - s.x), height: abs(q.y - s.y))
        }
        current = p
        needsDisplay = true
    }

    func released() {
        guard mode == .area else { return }
        if let r = rect, r.width > 4, r.height > 4 {
            let g = CGRect(origin: globalPoint(r.origin), size: r.size)
            controller?.finish(.area(screen, g))
        } else { rect = nil; start = nil; needsDisplay = true }
    }

    override func keyDown(with event: NSEvent) {
        if [53, 36, 76, 48, 49].contains(event.keyCode) { keyed(event.keyCode, down: true) } else { super.keyDown(with: event) }
    }
    override func keyUp(with event: NSEvent) { keyed(event.keyCode, down: false) }

    func keyed(_ code: UInt16, down: Bool) {
        guard down else { if code == 49 { spaceDown = false }; return }
        switch code {
        case 53: controller?.finish(nil)                       // Échap
        case 36, 76:                                           // Entrée : zone mémorisée
            if let r = rememberedRect {
                controller?.finish(.area(screen, CGRect(origin: globalPoint(r.origin), size: r.size)))
            }
        case 48:                                               // Tab : zone <-> fenêtre
            controller?.setMode(mode == .area ? .window : .area)
        case 49: spaceDown = true
        default: break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if !SelectionController.firstPaintLogged, SelectionController.requestedAt > 0 {
            SelectionController.firstPaintLogged = true
            let d = (CFAbsoluteTimeGetCurrent() - SelectionController.requestedAt) * 1000
            SelectionController.requestedAt = 0
            log(String(format: "sélection : premier dessin à %.0f ms du raccourci", d))
        }
        let dim = NSColor.black.withAlphaComponent(0.38)
        var hole: CGRect?
        if mode == .window { hole = hover.map { CGRect(origin: CGPoint(x: $0.0.minX - screen.frame.minX, y: $0.0.minY - screen.frame.minY), size: $0.0.size) } }
        else { hole = rect }
        dim.setFill()
        if let h = hole {
            let path = NSBezierPath(rect: bounds)
            path.append(NSBezierPath(rect: h))
            path.windingRule = .evenOdd
            path.fill()
            if mode == .window {
                NSColor.systemBlue.withAlphaComponent(0.25).setFill()
                h.fill()
            }
            let border = NSBezierPath(rect: h)
            border.lineWidth = 1.5
            if rect == nil && mode == .area { border.setLineDash([6, 4], count: 2, phase: 0) }
            NSColor.white.setStroke()
            border.stroke()
            drawLabel(for: h)
        } else if mode == .area {
            // avant de tirer la zone : rien que le curseur (alpha quasi nul pour garder les clics)
            NSColor.black.withAlphaComponent(0.01).setFill()
            bounds.fill()
        } else {
            bounds.fill()
        }
        if mode == .area { drawCrosshair() }
        if mode == .window || rect != nil { drawHint() }
    }

    /// Réticule : croix noire fine, cercle gris translucide, coordonnées X puis Y en bas à droite.
    private func drawCrosshair() {
        if !mouseKnown {
            let m = NSEvent.mouseLocation
            mouse = CGPoint(x: m.x - screen.frame.minX, y: m.y - screen.frame.minY)
            mouseKnown = true
        }
        let c = CGPoint(x: mouse.x.rounded() + 0.5, y: mouse.y.rounded() + 0.5)
        let radius: CGFloat = 6, arm: CGFloat = 11
        let circle = NSBezierPath(ovalIn: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        NSColor.gray.withAlphaComponent(0.35).setFill(); circle.fill()
        NSColor.gray.withAlphaComponent(0.6).setStroke(); circle.lineWidth = 1; circle.stroke()
        let cross = NSBezierPath()
        cross.move(to: CGPoint(x: c.x - arm, y: c.y)); cross.line(to: CGPoint(x: c.x + arm, y: c.y))
        cross.move(to: CGPoint(x: c.x, y: c.y - arm)); cross.line(to: CGPoint(x: c.x, y: c.y + arm))
        // liseré clair sous le trait pour rester lisible sur le fond assombri
        NSColor.white.withAlphaComponent(0.55).setStroke(); cross.lineWidth = 2.5; cross.stroke()
        NSColor.black.setStroke(); cross.lineWidth = 1; cross.stroke()

        let gx = Int(mouse.x + screen.frame.minX), gy = Int(screen.frame.maxY - (mouse.y + screen.frame.minY))
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.white.withAlphaComponent(0.85); shadow.shadowBlurRadius = 3; shadow.shadowOffset = .zero
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.black, .shadow: shadow]
        let lineH: CGFloat = 13
        var tx = c.x + 9, ty = c.y - 10 - lineH  // y AppKit : vers le bas = valeurs plus petites
        let w = max(("\(gx)" as NSString).size(withAttributes: attrs).width, ("\(gy)" as NSString).size(withAttributes: attrs).width)
        if tx + w > bounds.maxX - 4 { tx = c.x - 9 - w }
        if ty - lineH < 4 { ty = c.y + 10 + lineH }
        ("\(gx)" as NSString).draw(at: CGPoint(x: tx, y: ty), withAttributes: attrs)
        ("\(gy)" as NSString).draw(at: CGPoint(x: tx, y: ty - lineH), withAttributes: attrs)
    }

    private func drawLabel(for r: CGRect) {
        let text = "\(Int(r.width)) × \(Int(r.height))" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white]
        let sz = text.size(withAttributes: attrs)
        let box = CGRect(x: r.midX - sz.width / 2 - 8, y: max(6, r.minY - sz.height - 14), width: sz.width + 16, height: sz.height + 6)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        text.draw(at: CGPoint(x: box.minX + 8, y: box.minY + 3), withAttributes: attrs)
    }

    private func drawHint() {
        guard window?.screen === screen || true else { return }
        let text = hint as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white]
        let sz = text.size(withAttributes: attrs)
        let box = CGRect(x: bounds.midX - sz.width / 2 - 12, y: bounds.maxY - 60, width: sz.width + 24, height: sz.height + 12)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        text.draw(at: CGPoint(x: box.minX + 12, y: box.minY + 6), withAttributes: attrs)
    }
}

extension NSScreen {
    static var underMouse: NSScreen {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main ?? NSScreen.screens[0]
    }
}

extension NSCursor {
    /// Curseur système masqué : le réticule est dessiné par la vue de sélection.
    static let invisible: NSCursor = {
        let img = NSImage(size: NSSize(width: 1, height: 1))
        return NSCursor(image: img, hotSpot: .zero)
    }()
}
