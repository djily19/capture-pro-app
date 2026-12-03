import AppKit
import SwiftUI
import Combine

/// Zone de dessin de l'éditeur d'annotation.
final class CanvasView: NSView, NSTextFieldDelegate {
    let doc: AnnotationDoc
    private var cancellables = Set<AnyCancellable>()
    private var dragStart: CGPoint?
    private var dragOld: AnnotationDoc.State?
    private var creating: Annotation?
    private var dragMode: DragMode = .none
    private var lastDrag: CGPoint = .zero
    private var editor: NSTextField?
    private var editingID: UUID?
    private var cropDraft: CGRect?

    enum DragMode { case none, create, move, handle1, handle2, crop }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var undoManager: UndoManager? { doc.undo }

    init(doc: AnnotationDoc) {
        self.doc = doc
        super.init(frame: .zero)
        wantsLayer = true
        doc.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.needsDisplay = true } }.store(in: &cancellables)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Géométrie

    private var cropping: Bool { doc.tool == .crop }
    private var content: CGRect { doc.contentRect(forCropMode: cropping) }
    private var pad: CGFloat { doc.padding(forCropMode: cropping) }

    private func geo() -> (s: CGFloat, o: CGPoint) {
        let total = content.insetBy(dx: -pad, dy: -pad)
        let m: CGFloat = 28
        let s = max(0.05, min((bounds.width - m * 2) / total.width, (bounds.height - m * 2) / total.height, 4))
        let ox = (bounds.width - total.width * s) / 2 - total.minX * s
        let oy = (bounds.height - total.height * s) / 2 - total.minY * s
        return (s, CGPoint(x: ox, y: oy))
    }
    private func toImage(_ p: CGPoint) -> CGPoint { let l = geo(); return CGPoint(x: (p.x - l.o.x) / l.s, y: (p.y - l.o.y) / l.s) }
    private func toView(_ p: CGPoint) -> CGPoint { let l = geo(); return CGPoint(x: p.x * l.s + l.o.x, y: p.y * l.s + l.o.y) }

    // MARK: - Dessin

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.13, alpha: 1).setFill()
        bounds.fill()
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let l = geo()
        cg.saveGState()
        cg.translateBy(x: l.o.x, y: l.o.y)
        cg.scaleBy(x: l.s, y: l.s)
        if !(doc.bg.enabled && !cropping) {
            // damier discret sous l'image
        }
        doc.draw(in: cg, content: content, pad: pad, showSelection: true, cropOverlay: cropping)
        if let a = creating { doc.drawAnnotation(a, cg: cg) }
        if cropping, let c = cropDraft {
            cg.setFillColor(NSColor.black.withAlphaComponent(0.5).cgColor)
            cg.addRect(doc.imageRect); cg.addRect(c); cg.fillPath(using: .evenOdd)
            cg.setStrokeColor(NSColor.white.cgColor); cg.setLineWidth(2 / l.s); cg.stroke(c)
        }
        cg.restoreGState()
    }

    // MARK: - Souris

    private func hit(_ p: CGPoint) -> Annotation? {
        let tol = 8 / geo().s
        for a in doc.annotations.reversed() {
            switch a.kind {
            case .line, .arrow:
                if distToSegment(p, a.p1, a.p2) < max(tol, a.lineWidth) { return a }
            case .pen:
                for i in 1..<max(1, a.points.count) where distToSegment(p, a.points[i - 1], a.points[i]) < max(tol, a.lineWidth) { return a }
            default:
                if a.bounds.insetBy(dx: -tol, dy: -tol).contains(p) { return a }
            }
        }
        return nil
    }

    private func distToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        if len2 == 0 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private func clampToImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(doc.image.size.width, p.x)), y: max(0, min(doc.image.size.height, p.y)))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        commitEditing()
        let p = toImage(convert(event.locationInWindow, from: nil))
        dragStart = p; lastDrag = p
        dragOld = doc.state
        switch doc.tool {
        case .select:
            // poignées de l'annotation sélectionnée
            if let id = doc.selectedID, let a = doc.annotations.first(where: { $0.id == id }) {
                let tol = 10 / geo().s
                if [.arrow, .line, .rect, .ellipse, .blur, .highlight].contains(a.kind) {
                    if hypot(p.x - a.p1.x, p.y - a.p1.y) < tol { dragMode = .handle1; return }
                    if hypot(p.x - a.p2.x, p.y - a.p2.y) < tol { dragMode = .handle2; return }
                }
            }
            if let a = hit(p) {
                doc.selectedID = a.id
                dragMode = .move
                if event.clickCount == 2 && a.kind == .text { beginEditing(a) }
            } else { doc.selectedID = nil; dragMode = .none }
        case .crop:
            dragMode = .crop
            cropDraft = CGRect(origin: clampToImage(p), size: .zero)
        case .text:
            if let a = hit(p), a.kind == .text { doc.selectedID = a.id; beginEditing(a); return }
            var a = Annotation(kind: .text, p1: p, p2: p, color: doc.color, lineWidth: doc.lineWidth)
            a.fontSize = doc.fontSize
            let before = doc.state
            doc.annotations.append(a)
            beginEditing(a)
            dragOldForText = before
            dragMode = .none
        case .number:
            var a = Annotation(kind: .number, p1: p, p2: p, color: doc.color, lineWidth: doc.lineWidth)
            a.number = doc.nextNumber
            doc.mutate { doc.annotations.append(a) }
            doc.nextNumber += 1
            dragMode = .none
        case .pen:
            var a = Annotation(kind: .pen, p1: p, p2: p, color: doc.color, lineWidth: doc.lineWidth)
            a.points = [p]
            creating = a; dragMode = .create
        default:
            var a = Annotation(kind: doc.tool, p1: p, p2: p, color: doc.color, lineWidth: doc.lineWidth)
            a.filled = doc.filledShapes
            creating = a; dragMode = .create
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        var p = toImage(convert(event.locationInWindow, from: nil))
        switch dragMode {
        case .create:
            if creating?.kind == .pen { creating?.points.append(p) }
            else {
                if event.modifierFlags.contains(.shift), let s = dragStart {
                    if creating?.kind == .line || creating?.kind == .arrow {
                        let dx = p.x - s.x, dy = p.y - s.y
                        let ang = round(atan2(dy, dx) / (.pi / 4)) * (.pi / 4)
                        let len = hypot(dx, dy)
                        p = CGPoint(x: s.x + cos(ang) * len, y: s.y + sin(ang) * len)
                    } else {
                        let d = max(abs(p.x - s.x), abs(p.y - s.y))
                        p = CGPoint(x: s.x + (p.x >= s.x ? d : -d), y: s.y + (p.y >= s.y ? d : -d))
                    }
                }
                creating?.p2 = p
            }
        case .move:
            guard let id = doc.selectedID, let i = doc.annotations.firstIndex(where: { $0.id == id }) else { return }
            let dx = p.x - lastDrag.x, dy = p.y - lastDrag.y
            doc.annotations[i].p1.x += dx; doc.annotations[i].p1.y += dy
            doc.annotations[i].p2.x += dx; doc.annotations[i].p2.y += dy
            doc.annotations[i].points = doc.annotations[i].points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        case .handle1, .handle2:
            guard let id = doc.selectedID, let i = doc.annotations.firstIndex(where: { $0.id == id }) else { return }
            if dragMode == .handle1 { doc.annotations[i].p1 = p } else { doc.annotations[i].p2 = p }
        case .crop:
            guard let s = dragStart else { return }
            let q = clampToImage(p)
            cropDraft = CGRect(x: min(s.x, q.x), y: min(s.y, q.y), width: abs(q.x - s.x), height: abs(q.y - s.y))
        case .none: break
        }
        lastDrag = p
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragMode = .none; creating = nil; needsDisplay = true }
        switch dragMode {
        case .create:
            guard let a = creating, let old = dragOld else { return }
            var keep = true
            if a.kind == .pen { keep = a.points.count > 1 }
            else { keep = hypot(a.p2.x - a.p1.x, a.p2.y - a.p1.y) > 3 }
            if keep {
                doc.annotations.append(a)
                doc.commit(from: old)
                doc.selectedID = a.id
            }
        case .move, .handle1, .handle2:
            if let old = dragOld { doc.commit(from: old) }
        case .crop:
            if let c = cropDraft, c.width > 8, c.height > 8, let old = dragOld {
                doc.crop = c
                doc.commit(from: old)
            }
            cropDraft = nil
        case .none: break
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: doc.deleteSelected()               // Suppr / Retour arrière
        case 53: doc.selectedID = nil; if cropping { doc.tool = .select }
        default: super.keyDown(with: event)
        }
    }

    // MARK: - Texte en place

    private func beginEditing(_ a: Annotation) {
        commitEditing()
        editingID = a.id
        let f = NSTextField(frame: .zero)
        f.stringValue = a.text
        f.font = NSFont.systemFont(ofSize: a.fontSize * geo().s, weight: .bold)
        f.textColor = a.color
        f.backgroundColor = NSColor.black.withAlphaComponent(0.25)
        f.drawsBackground = true
        f.isBordered = false
        f.focusRingType = .none
        f.delegate = self
        let o = toView(a.p1)
        f.frame = CGRect(x: o.x, y: o.y, width: max(160, a.textSize.width * geo().s + 40), height: a.textSize.height * geo().s + 6)
        addSubview(f)
        window?.makeFirstResponder(f)
        editor = f
        dragOldForText = doc.state
    }
    private var dragOldForText: AnnotationDoc.State?

    func commitEditing() {
        guard let f = editor, let id = editingID else { return }
        let text = f.stringValue
        f.removeFromSuperview()
        editor = nil; editingID = nil
        let old = dragOldForText ?? doc.state
        dragOldForText = nil
        if let i = doc.annotations.firstIndex(where: { $0.id == id }) {
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                doc.annotations.remove(at: i)
                if old.annotations.contains(where: { $0.id == id }) { doc.commit(from: old) }
            } else {
                let changed = doc.annotations[i].text != text || !old.annotations.contains(where: { $0.id == id })
                doc.annotations[i].text = text
                if changed { doc.commit(from: old) }
                doc.selectedID = id
            }
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ obj: Notification) { commitEditing() }
}

struct CanvasRepresentable: NSViewRepresentable {
    let doc: AnnotationDoc
    func makeNSView(context: Context) -> CanvasView { CanvasView(doc: doc) }
    func updateNSView(_ nsView: CanvasView, context: Context) { nsView.needsDisplay = true }
}
