import AppKit
import SwiftUI
import AVFoundation
import AVKit

/// Aperçus flottants après une capture : copier, enregistrer, annoter, épingler, glisser-déposer.
/// Taille fixe, numérotés. Le premier est affiché, les suivants sont regroupés dans une pile dépliable.
final class QuickOverlay: NSObject {
    static let cardSize = NSSize(width: 220, height: 138)
    private static let maxVisible = 1
    private static let gap: CGFloat = 12

    private static var items: [QuickOverlay] = []
    private static var expanded = false
    private static var pilePanel: NSPanel?
    private static var listPanel: NSPanel?

    private var panel: NSPanel!
    private var card: QuickOverlayView!
    let image: NSImage
    var fileURL: URL?
    /// Position dans la pile : toujours 1, 2, 3… sans trou, renumérotée quand un aperçu est fermé.
    private(set) var number: Int
    /// Renseigné pour l'aperçu d'un enregistrement vidéo (éditer, enregistrer, supprimer).
    var project: Project?
    private var exporting = false

    /// `awaitingSave` : le fichier est en cours d'écriture ailleurs, son chemin arrivera par `setFileURL`.
    @discardableResult
    static func show(image: NSImage, fileURL: URL?, title: String = "Capture", awaitingSave: Bool = false) -> QuickOverlay? {
        guard AppSettings.shared.showQuickOverlay else { return nil }
        let url = fileURL ?? (awaitingSave ? nil : CaptureStore.save(image))
        let o = QuickOverlay(image: image, fileURL: url, number: items.count + 1)
        items.append(o)
        o.build()
        relayout()
        persist()
        return o
    }

    /// Dernier aperçu ouvert, et nombre d'aperçus (banc d'essai).
    static var newest: QuickOverlay? { items.last }
    static var count: Int { items.count }

    /// Chemin du fichier connu après coup (écriture en arrière-plan).
    func setFileURL(_ u: URL?) {
        guard let u = u else { return }
        fileURL = u
        card?.fileURL = u
        QuickOverlay.persist()
    }

    /// Aperçu d'un enregistrement vidéo terminé : image de départ + actions éditer / enregistrer / supprimer.
    static func show(project: Project) {
        let o = QuickOverlay(image: thumbnail(of: project) ?? NSImage(size: NSSize(width: 320, height: 200)), fileURL: nil, number: items.count + 1)
        o.project = project
        items.append(o)
        o.build()
        relayout()
        persist()
    }

    /// Première image de l'enregistrement (écran brut).
    static func thumbnail(of p: Project) -> NSImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: p.screenURL))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 640, height: 640)
        guard let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.3, preferredTimescale: 600), actualTime: nil) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private init(image: NSImage, fileURL: URL?, number: Int) { self.image = image; self.fileURL = fileURL; self.number = number }

    // MARK: - Persistance (les aperçus restent jusqu'à leur fermeture, même après un redémarrage)

    private static let key = "openOverlays"
    private static func persist() {
        let list = items.compactMap { o in (o.project?.folder ?? o.fileURL).map { ["p": $0.path, "n": o.number] as [String: Any] } }
        UserDefaults.standard.set(list, forKey: key)
    }

    /// Rouvre les aperçus laissés ouverts lors de la session précédente.
    static func restore() {
        guard AppSettings.shared.showQuickOverlay else { return }
        let list = UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        for e in list {
            guard let path = e["p"] as? String, let n = e["n"] as? Int,
                  FileManager.default.fileExists(atPath: path) else { continue }
            let o: QuickOverlay
            if path.hasSuffix(".cpproj") {
                guard let proj = Project.load(folder: URL(fileURLWithPath: path)), let img = thumbnail(of: proj) else { continue }
                o = QuickOverlay(image: img, fileURL: nil, number: n)
                o.project = proj
            } else {
                guard let img = NSImage(contentsOfFile: path) else { continue }
                o = QuickOverlay(image: img, fileURL: URL(fileURLWithPath: path), number: n)
            }
            items.append(o)
            o.build()
        }
        renumber()
        relayout()
        persist()
    }

    // MARK: - Carte

    private func build() {
        let size = QuickOverlay.cardSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = QuickOverlayView(frame: NSRect(origin: .zero, size: size), image: image, fileURL: fileURL, number: number)
        v.onCopy = { [weak self] in
            guard let s = self else { return }
            CaptureStore.copyToPasteboard(s.image); Toast.show("Copié")
            s.dismiss()      // une fois copiée, l'aperçu a fini son travail : il disparaît de l'écran
        }
        v.onSave = { [weak self] in
            guard let s = self else { return }
            if s.fileURL == nil { s.fileURL = CaptureStore.save(s.image) }
            if let u = s.fileURL { NSWorkspace.shared.activateFileViewerSelecting([u]) }
            s.dismiss()      // enregistrée : l'aperçu se ferme (le bouton Éditer, lui, le garde)
        }
        v.onAnnotate = { [weak self] in
            guard let s = self else { return }
            // l'éditeur remplacera cet aperçu par l'image modifiée une fois enregistrée
            AnnotationWindowController.show(image: s.image, sourceURL: s.fileURL, origin: s)
        }
        v.onPin = { [weak self] in guard let s = self else { return }; PinWindow.pin(s.image) }
        v.onPreview = { [weak self] in guard let s = self else { return }; FullPreview.show(s.image) }
        v.onClose = { [weak self] in self?.dismiss() }
        if let proj = project {
            v.setVideoMode(caption: "▶ " + Fmt.duration(proj.meta.duration))
            v.onCopy = { VideoEditorWindow.show(project: proj) }
            v.onAnnotate = { VideoEditorWindow.show(project: proj) }
            v.onSave = { [weak self] in self?.exportVideo(proj) }
            v.onPin = { [weak self] in self?.deleteVideo(proj) }
            v.onPreview = { VideoPreviewWindow.show(project: proj) }
        }
        p.contentView = v
        panel = p
        card = v
    }

    /// Exporte la vidéo montée (fond, avatar, plein écran du sujet) en MP4.
    /// Le rendu part dans un fichier temporaire, puis l'utilisateur choisit le dossier de destination.
    private func exportVideo(_ proj: Project) {
        guard !exporting else { return }
        exporting = true
        let name = "Vidéo \(Fmt.stamp()).mp4"
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-pro-export-\(UUID().uuidString)", isDirectory: true)
        Task { @MainActor in
            let bar = ExportProgressPanel()
            defer { self.exporting = false; bar.close() }
            do {
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                let rendered = tmp.appendingPathComponent(name)
                let c = Composer(project: proj)
                try await c.build()
                try await c.export(to: rendered) { p in DispatchQueue.main.async { bar.update(p) } }
                bar.close()
                playSound("Glass")
                guard let dest = Self.askDestination(defaultName: name) else {
                    // destination refusée : le rendu est jeté, l'aperçu reste disponible
                    try? FileManager.default.removeItem(at: tmp)
                    Toast.show("Export annulé")
                    return
                }
                if FileManager.default.fileExists(atPath: dest.path) {
                    try? FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: rendered, to: dest)
                try? FileManager.default.removeItem(at: tmp)
                // le fichier est aussi dans le presse-papiers (collable dans Finder, Mail, Slack…), puis l'aperçu se ferme
                let pb = NSPasteboard.general
                pb.clearContents(); pb.writeObjects([dest as NSURL])
                Toast.show("Vidéo enregistrée et copiée")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
                self.dismiss()
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                Toast.show("Export impossible : \(error.localizedDescription)", seconds: 4)
            }
        }
    }

    /// Demande où déposer la vidéo finale. Retourne nil si l'utilisateur annule.
    @MainActor private static func askDestination(defaultName: String) -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSSavePanel()
        p.title = "Enregistrer la vidéo"
        p.prompt = "Enregistrer"
        p.nameFieldStringValue = defaultName
        p.canCreateDirectories = true
        p.allowedContentTypes = [.mpeg4Movie]
        p.directoryURL = AppSettings.shared.saveFolder
        guard p.runModal() == .OK, let u = p.url else { return nil }
        return u
    }

    /// Supprime l'enregistrement après confirmation (le dossier va à la corbeille, récupérable).
    private func deleteVideo(_ proj: Project) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Supprimer cet enregistrement ?"
        a.informativeText = "Le projet vidéo sera placé dans la corbeille."
        a.addButton(withTitle: "Supprimer")
        a.addButton(withTitle: "Annuler")
        a.alertStyle = .warning
        guard a.runModal() == .alertFirstButtonReturn else { return }
        try? FileManager.default.trashItem(at: proj.folder, resultingItemURL: nil)
        dismiss()
    }

    func dismiss() {
        panel?.orderOut(nil)
        QuickOverlay.items.removeAll { $0 === self }
        QuickOverlay.renumber()
        if QuickOverlay.items.count <= QuickOverlay.maxVisible { QuickOverlay.expanded = false }
        QuickOverlay.relayout()
        QuickOverlay.persist()
    }

    /// Les numéros suivent l'ordre des aperçus restants : un aperçu fermé ne laisse pas de trou.
    private static func renumber() {
        for (i, o) in items.enumerated() {
            o.number = i + 1
            o.card?.number = i + 1
            o.card?.needsDisplay = true
        }
    }

    // MARK: - Disposition

    static func expandForTest() { expanded = true; relayout() }

    private static func relayout() {
        guard let screen = NSScreen.main else { return }
        let vf = screen.visibleFrame
        let size = cardSize
        let x = vf.minX + 16
        var y = vf.minY + 16
        let n = items.count

        // remet chaque carte dans sa propre fenêtre (elle peut avoir été placée dans la liste dépliée)
        func home(_ o: QuickOverlay) {
            if o.card.superview !== o.panel.contentView || o.panel.contentView !== o.card {
                o.card.removeFromSuperview()
                o.card.frame = NSRect(origin: .zero, size: size)
                o.panel.contentView = o.card
            }
        }

        if expanded && n > maxVisible {
            pilePanel?.orderOut(nil)
            items.forEach { $0.panel.orderOut(nil) }
            showList(on: vf)
            return
        }
        listPanel?.orderOut(nil); listPanel = nil

        if n > maxVisible {
            // la pile (2e capture et suivantes) se place sous l'aperçu numéro 1
            let extra = Array(items[maxVisible...])
            showPile(extra, at: NSPoint(x: x, y: y))
            // la carte recouvre le haut des feuilles : seul leur bord du bas dépasse
            y += PileView.height(count: extra.count) - PileView.overlap
        } else {
            pilePanel?.orderOut(nil); pilePanel = nil
        }

        for (idx, o) in items.enumerated() {
            home(o)
            if idx < maxVisible {
                o.panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
                o.panel.orderFrontRegardless()
                y += size.height + gap
            } else {
                o.panel.orderOut(nil)
            }
        }
    }

    private static func showPile(_ extra: [QuickOverlay], at origin: NSPoint) {
        let size = NSSize(width: cardSize.width, height: PileView.height(count: extra.count))
        let panel = pilePanel ?? {
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .floating; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            pilePanel = p
            return p
        }()
        let v = PileView(frame: NSRect(origin: .zero, size: size))
        v.tops = Array(extra.suffix(2).reversed().map { $0.image })
        v.count = extra.count
        v.onClick = { expanded = true; relayout() }
        panel.contentView = v
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    private static func showList(on vf: NSRect) {
        let w = cardSize.width + 20
        let header: CGFloat = 34
        let contentH = CGFloat(items.count) * (cardSize.height + gap) + gap
        let h = min(vf.height - 32, contentH + header)
        let panel = listPanel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .floating; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            listPanel = p
            return p
        }()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: w, height: h - header))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let doc = FlippedView(frame: NSRect(x: 0, y: 0, width: w, height: max(contentH, h - header)))
        // plus récent en haut
        for (row, o) in items.reversed().enumerated() {
            o.panel.orderOut(nil)
            o.card.removeFromSuperview()
            o.card.frame = NSRect(x: 10, y: gap + CGFloat(row) * (cardSize.height + gap), width: cardSize.width, height: cardSize.height)
            doc.addSubview(o.card)
        }
        scroll.documentView = doc
        root.addSubview(scroll)
        let b = NSButton(title: "Replier", target: nil, action: nil)
        b.isBordered = false
        b.wantsLayer = true
        b.attributedTitle = NSAttributedString(string: "Replier ▾", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white])
        b.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        b.layer?.cornerRadius = 12
        b.frame = NSRect(x: 10, y: h - header + 5, width: 92, height: 24)
        let h2 = CollapseTarget { expanded = false; relayout() }
        b.target = h2; b.action = #selector(CollapseTarget.fire)
        objc_setAssociatedObject(b, &CollapseTarget.key, h2, .OBJC_ASSOCIATION_RETAIN)
        root.addSubview(b)
        panel.contentView = root
        panel.setFrame(NSRect(x: vf.minX + 6, y: vf.minY + 16, width: w, height: h), display: true)
        panel.orderFrontRegardless()
        scroll.contentView.scroll(to: .zero)
    }
}

final class CollapseTarget: NSObject {
    static var key = 0
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Pile d'aperçus à partir du deuxième, sous l'aperçu numéro 1 : des feuilles posées les unes sur les autres,
/// dont le bord dépasse sous la carte (1 feuille pour 2 captures, 2 feuilles à partir de 3). Un clic les déplie.
final class PileView: NSView {
    static let step: CGFloat = 14       // dépassement de chaque feuille
    static let overlap: CGFloat = 12    // partie de la pile cachée sous la carte
    static func layers(count: Int) -> Int { min(max(count, 1), 2) }
    static func height(count: Int) -> CGFloat { step * CGFloat(layers(count: count)) + 4 + overlap }

    /// Images des dernières captures de la pile (la plus récente en premier).
    var tops: [NSImage] = []
    var count = 0
    var onClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    private func sheet(_ rect: CGRect, image: NSImage?, dim: CGFloat) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSColor(white: 0.92, alpha: 1).setFill(); rect.fill()
        if let img = image, img.size.width > 0 {
            let scale = rect.width / img.size.width
            img.draw(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: img.size.height * scale),
                     from: .zero, operation: .sourceOver, fraction: 1)
        }
        NSColor.black.withAlphaComponent(dim).setFill(); rect.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 1; path.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        let n = Self.layers(count: count)
        let cardBottom = Self.step * CGFloat(n) + 4
        // de la feuille la plus lointaine (en bas, plus étroite) à la plus proche de la carte
        for k in stride(from: n, through: 1, by: -1) {
            let inset = 9 * CGFloat(k)
            let bottom = cardBottom - Self.step * CGFloat(k)
            let img = k - 1 < tops.count ? tops[k - 1] : nil
            sheet(CGRect(x: inset, y: bottom, width: w - 2 * inset, height: 70), image: img, dim: 0.3 + 0.2 * CGFloat(k - 1))
        }
        // compteur sur la feuille du bas
        let text = (count == 1 ? "1 autre · déplier" : "+\(count) · déplier") as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: NSColor.white]
        let sz = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: bounds.midX - sz.width / 2, y: 4 + (Self.step - sz.height) / 2), withAttributes: attrs)
    }
}

/// Bouton en pilule blanche (texte) ou pastille ronde translucide (icône).
final class OverlayButton: NSButton {
    init(title: String?, symbol: String?, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.target = target; self.action = action
        isBordered = false
        wantsLayer = true
        if let t = title {
            attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.black])
            layer?.backgroundColor = NSColor.white.cgColor
            frame = NSRect(x: 0, y: 0, width: 112, height: 28)
            layer?.cornerRadius = 14
        } else if let sym = symbol {
            image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .bold))
            contentTintColor = .white
            imagePosition = .imageOnly
            layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            frame = NSRect(x: 0, y: 0, width: 24, height: 24)
            layer?.cornerRadius = 12
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class QuickOverlayView: NSView, NSDraggingSource {
    let image: NSImage
    var fileURL: URL?
    var onPreview: (() -> Void)?
    var onCopy: (() -> Void)?, onSave: (() -> Void)?, onAnnotate: (() -> Void)?, onPin: (() -> Void)?, onClose: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    private var hovering = false { didSet { buttons.forEach { $0.isHidden = !hovering }; needsDisplay = true } }
    private var buttons: [NSButton] = []
    private var caption: String?
    private var isVideo = false
    private var dragOrigin: NSPoint?
    private var copyB: OverlayButton!, saveB: OverlayButton!, closeB: OverlayButton!, pinB: OverlayButton!, annotB: OverlayButton!, eyeB: OverlayButton!

    var number: Int

    init(frame: NSRect, image: NSImage, fileURL: URL?, number: Int) {
        self.image = image; self.fileURL = fileURL; self.number = number
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        layer?.backgroundColor = NSColor(white: 0.1, alpha: 1).cgColor
        copyB = OverlayButton(title: "Copier", symbol: nil, target: self, action: #selector(copyTap))
        saveB = OverlayButton(title: "Enregistrer", symbol: nil, target: self, action: #selector(saveTap))
        closeB = OverlayButton(title: nil, symbol: "xmark", target: self, action: #selector(closeTap))
        pinB = OverlayButton(title: nil, symbol: "pin.fill", target: self, action: #selector(pinTap))
        annotB = OverlayButton(title: nil, symbol: "pencil", target: self, action: #selector(annotateTap))
        eyeB = OverlayButton(title: nil, symbol: "eye.fill", target: self, action: #selector(previewTap))
        closeB.toolTip = "Fermer"; pinB.toolTip = "Épingler"; annotB.toolTip = "Annoter"; eyeB.toolTip = "Aperçu en plein écran"
        for b in [copyB!, saveB!, closeB!, pinB!, annotB!, eyeB!] { b.isHidden = true; addSubview(b); buttons.append(b) }
        layoutButtons()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Aperçu vidéo : « Éditer » / « Enregistrer », corbeille en haut à droite, durée en bas à gauche.
    func setVideoMode(caption: String) {
        isVideo = true
        self.caption = caption
        copyB.attributedTitle = NSAttributedString(string: "Éditer", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.black])
        pinB.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .bold))
        pinB.toolTip = "Supprimer"
        annotB.removeFromSuperview(); buttons.removeAll { $0 === annotB }
        eyeB.toolTip = "Visualiser la vidéo"
        needsDisplay = true
    }

    private func layoutButtons() {
        let cx = bounds.midX, cy = bounds.midY
        copyB.setFrameOrigin(NSPoint(x: cx - 56, y: cy + 4))
        saveB.setFrameOrigin(NSPoint(x: cx - 56, y: cy - 32))
        closeB.setFrameOrigin(NSPoint(x: 8, y: bounds.height - 32))
        pinB.setFrameOrigin(NSPoint(x: bounds.width - 32, y: bounds.height - 32))
        annotB.setFrameOrigin(NSPoint(x: 8, y: 8))
        eyeB.setFrameOrigin(NSPoint(x: bounds.midX - 12, y: bounds.height - 32))
    }
    override func layout() { super.layout(); layoutButtons() }

    @objc private func previewTap() { onPreview?() }
    @objc private func copyTap() { onCopy?() }
    @objc private func saveTap() { onSave?() }
    @objc private func annotateTap() { onAnnotate?() }
    @objc private func pinTap() { onPin?() }
    @objc private func closeTap() { onClose?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; onHover?(true) }
    override func mouseExited(with event: NSEvent) { hovering = false; onHover?(false) }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds.aspectFill(image.size))
        if hovering {
            NSColor.black.withAlphaComponent(0.45).setFill()
            bounds.fill()
        }
        // numéro de la capture, toujours visible
        let t = "\(number)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white]
        let sz = t.size(withAttributes: attrs)
        let d = max(22, sz.width + 12)
        let badge = CGRect(x: bounds.maxX - d - 8, y: 8, width: d, height: 22)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 11, yRadius: 11).fill()
        t.draw(at: CGPoint(x: badge.midX - sz.width / 2, y: badge.midY - sz.height / 2), withAttributes: attrs)
        if let c = caption as NSString? {
            let cs = c.size(withAttributes: attrs)
            let pill = CGRect(x: 8, y: 8, width: cs.width + 16, height: 22)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 11, yRadius: 11).fill()
            c.draw(at: CGPoint(x: pill.minX + 8, y: pill.midY - cs.height / 2), withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) { dragOrigin = event.locationInWindow }
    override func mouseDragged(with event: NSEvent) {
        guard let o = dragOrigin, hypot(event.locationInWindow.x - o.x, event.locationInWindow.y - o.y) > 6 else { return }
        dragOrigin = nil
        guard !isVideo else { return }
        var url = fileURL
        if url == nil { url = CaptureStore.save(image) }
        guard let u = url else { return }
        let item = NSDraggingItem(pasteboardWriter: u as NSURL)
        item.setDraggingFrame(bounds.insetBy(dx: 20, dy: 20), contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    /// Déposé dans une app : l'aperçu a fini son travail, il disparaît comme après « Copier ».
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty { onClose?() }
    }
    override func mouseUp(with event: NSEvent) {
        if dragOrigin != nil, event.clickCount == 2 { onAnnotate?() }
        dragOrigin = nil
    }
}

/// Aperçu de la capture en plein écran : un clic ou Échap le ferme.
final class FullPreview: NSWindow {
    private static var current: FullPreview?
    override var canBecomeKey: Bool { true }

    static func show(_ image: NSImage) {
        current?.close()
        let screen = NSScreen.underMouse
        let w = FullPreview(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .screenSaver
        w.isOpaque = false
        w.backgroundColor = NSColor.black.withAlphaComponent(0.88)
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = FullPreviewView(frame: CGRect(origin: .zero, size: screen.frame.size), image: image)
        v.onClose = { [weak w] in w?.close(); if current === w { current = nil } }
        w.contentView = v
        current = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(v)
    }
}

final class FullPreviewView: NSView {
    let image: NSImage
    var onClose: (() -> Void)?
    init(frame: NSRect, image: NSImage) { self.image = image; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let area = bounds.insetBy(dx: 40, dy: 40)
        // jamais agrandie au-delà de sa taille réelle
        var r = area.aspectFit(image.size)
        if r.width > image.size.width, r.height > image.size.height {
            r = CGRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2, width: image.size.width, height: image.size.height)
        }
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.6); sh.shadowBlurRadius = 24; sh.set()
        image.draw(in: r)
        NSGraphicsContext.restoreGraphicsState()
    }
    override func mouseDown(with event: NSEvent) { onClose?() }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 || event.keyCode == 49 { onClose?() } else { super.keyDown(with: event) } }
}


/// Lecteur de l'enregistrement tel qu'il sera exporté (fond, avatar, plein écran du sujet). Échap ferme.
final class VideoPreviewWindow: NSWindow {
    private static var current: VideoPreviewWindow?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }

    static func show(project: Project) {
        current?.close()
        let vf = NSScreen.underMouse.visibleFrame
        let size = NSSize(width: min(1100, vf.width * 0.8), height: min(680, vf.height * 0.8))
        let w = VideoPreviewWindow(contentRect: NSRect(origin: .zero, size: size),
                                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = project.meta.name
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        let view = AVPlayerView(frame: NSRect(origin: .zero, size: size))
        view.controlsStyle = .floating
        w.contentView = view
        w.center()
        current = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak view] _ in
            view?.player?.pause(); view?.player = nil
            if current === w { current = nil }
        }
        Task { @MainActor in
            let c = Composer(project: project)
            do {
                try await c.build()
                let item = AVPlayerItem(asset: c.composition)
                item.videoComposition = c.videoComposition
                item.audioMix = c.audioMix
                let player = AVPlayer(playerItem: item)
                view.player = player
                player.play()
            } catch {
                Toast.show("Lecture impossible : \(error.localizedDescription)", seconds: 4)
            }
        }
    }
}
