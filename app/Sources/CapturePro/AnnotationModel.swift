import AppKit
import CoreImage
import SwiftUI

enum ToolKind: String, CaseIterable {
    case select, arrow, line, rect, ellipse, text, blur, highlight, number, pen, crop
    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        case .blur: return "square.grid.3x3.fill"
        case .highlight: return "highlighter"
        case .number: return "1.circle"
        case .pen: return "scribble.variable"
        case .crop: return "crop"
        }
    }
    var label: String {
        switch self {
        case .select: return "Sélection"
        case .arrow: return "Flèche"
        case .line: return "Ligne"
        case .rect: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .text: return "Texte"
        case .blur: return "Flou"
        case .highlight: return "Surlignage"
        case .number: return "Numéro"
        case .pen: return "Crayon"
        case .crop: return "Recadrer"
        }
    }
}

struct Annotation: Identifiable {
    let id = UUID()
    var kind: ToolKind
    var p1: CGPoint
    var p2: CGPoint
    var points: [CGPoint] = []
    var text = ""
    var color: NSColor
    var lineWidth: CGFloat
    var fontSize: CGFloat = 28
    var number = 1
    var filled = false

    var bounds: CGRect {
        switch kind {
        case .pen:
            guard let f = points.first else { return .zero }
            var r = CGRect(origin: f, size: .zero)
            for p in points { r = r.union(CGRect(origin: p, size: .zero)) }
            return r
        case .text:
            let s = textSize
            return CGRect(x: p1.x, y: p1.y, width: s.width, height: s.height)
        case .number:
            let r = numberRadius
            return CGRect(x: p1.x - r, y: p1.y - r, width: r * 2, height: r * 2)
        default:
            return CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
        }
    }

    var numberRadius: CGFloat { max(12, lineWidth * 3.2 + 6) }
    var font: NSFont { NSFont.systemFont(ofSize: fontSize, weight: .bold) }
    var textSize: CGSize {
        let s = (text.isEmpty ? " " : text) as NSString
        let sz = s.boundingRect(with: CGSize(width: 2000, height: 2000), options: [.usesLineFragmentOrigin], attributes: [.font: font]).size
        return CGSize(width: ceil(sz.width) + 8, height: ceil(sz.height) + 4)
    }
}

enum ShotBgKind: String, CaseIterable { case color, gradient }

struct ShotBackground {
    var enabled = false
    var kind: ShotBgKind = .gradient
    var color = NSColor(hex: "#5B3DF5")
    var gradA = NSColor(hex: "#6E56FF")
    var gradB = NSColor(hex: "#FF6EC7")
    var angle: CGFloat = 35
    var padding: CGFloat = 56
    var radius: CGFloat = 14
    var shadow = true
}

/// Document d'annotation d'une capture. Les annotations ne modifient jamais l'image d'origine.
final class AnnotationDoc: ObservableObject {
    struct State { var annotations: [Annotation]; var crop: CGRect? }

    let image: NSImage
    var sourceURL: URL?
    let undo = UndoManager()
    @Published var annotations: [Annotation] = []
    @Published var crop: CGRect?
    @Published var tool: ToolKind = .arrow { didSet { if tool != .select { selectedID = nil }; objectWillChange.send() } }
    @Published var color: NSColor = NSColor(hex: "#FF3B30")
    @Published var lineWidth: CGFloat = 5
    @Published var fontSize: CGFloat = 32
    @Published var filledShapes = false
    @Published var selectedID: UUID?
    @Published var bg = ShotBackground()
    @Published var nextNumber = 1

    var pixelScale: CGFloat {
        guard let rep = image.representations.first, rep.pixelsWide > 0, image.size.width > 0 else { return 2 }
        return CGFloat(rep.pixelsWide) / image.size.width
    }
    var imageRect: CGRect { CGRect(origin: .zero, size: image.size) }

    private var pixelatedCache: NSImage?

    init(image: NSImage, sourceURL: URL? = nil) {
        self.image = image
        self.sourceURL = sourceURL
        undo.levelsOfUndo = 100
    }

    var state: State { State(annotations: annotations, crop: crop) }

    func restore(_ s: State, redo: State) {
        annotations = s.annotations
        crop = s.crop
        undo.registerUndo(withTarget: self) { d in d.restore(redo, redo: s) }
    }

    /// Enregistre l'état précédent pour l'annulation.
    func commit(from old: State) {
        let cur = state
        undo.registerUndo(withTarget: self) { d in d.restore(old, redo: cur) }
    }

    func mutate(_ body: () -> Void) {
        let old = state
        body()
        commit(from: old)
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        mutate { annotations.removeAll { $0.id == id } }
        selectedID = nil
    }

    /// Image pixellisée pour l'outil Flou.
    var pixelated: NSImage {
        if let p = pixelatedCache { return p }
        guard let cg = image.cgRep else { return image }
        let ci = CIImage(cgImage: cg)
        let f = CIFilter(name: "CIPixellate")!
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue(max(10, Double(cg.width) / 70), forKey: kCIInputScaleKey)
        f.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        let ctx = CIContext()
        if let out = f.outputImage?.cropped(to: ci.extent), let r = ctx.createCGImage(out, from: ci.extent) {
            let n = NSImage(cgImage: r, size: image.size)
            pixelatedCache = n
            return n
        }
        return image
    }

    // MARK: - Dessin partagé (affichage et export)

    /// Rectangle de contenu visible (recadrage appliqué) et marge du fond.
    func contentRect(forCropMode cropping: Bool) -> CGRect {
        if cropping { return imageRect }
        return (crop ?? imageRect).intersection(imageRect)
    }
    func padding(forCropMode cropping: Bool) -> CGFloat { (bg.enabled && !cropping) ? bg.padding : 0 }

    /// Dessine tout en coordonnées image (origine haut gauche), dans un contexte retourné.
    func draw(in cg: CGContext, content: CGRect, pad: CGFloat, showSelection: Bool, cropOverlay: Bool) {
        let ns = NSGraphicsContext(cgContext: cg, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        defer { NSGraphicsContext.restoreGraphicsState() }

        let total = content.insetBy(dx: -pad, dy: -pad)
        if bg.enabled && pad > 0 {
            cg.saveGState()
            cg.addRect(total); cg.clip()
            switch bg.kind {
            case .color:
                cg.setFillColor(bg.color.cgColor); cg.fill(total)
            case .gradient:
                let cs = CGColorSpaceCreateDeviceRGB()
                if let g = CGGradient(colorsSpace: cs, colors: [bg.gradA.cgColor, bg.gradB.cgColor] as CFArray, locations: [0, 1]) {
                    let a = bg.angle * .pi / 180
                    let dx = cos(a), dy = sin(a)
                    let half = (abs(dx) * total.width + abs(dy) * total.height) / 2
                    let c = CGPoint(x: total.midX, y: total.midY)
                    cg.drawLinearGradient(g, start: CGPoint(x: c.x - dx * half, y: c.y - dy * half),
                                          end: CGPoint(x: c.x + dx * half, y: c.y + dy * half), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }
            cg.restoreGState()
            if bg.shadow {
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: -pad * 0.18), blur: pad * 0.45, color: NSColor.black.withAlphaComponent(0.45).cgColor)
                cg.setFillColor(NSColor.black.cgColor)
                cg.addPath(CGPath(roundedRect: content, cornerWidth: bg.radius, cornerHeight: bg.radius, transform: nil))
                cg.fillPath()
                cg.restoreGState()
            }
        }
        cg.saveGState()
        if bg.enabled && pad > 0 {
            cg.addPath(CGPath(roundedRect: content, cornerWidth: bg.radius, cornerHeight: bg.radius, transform: nil))
        } else { cg.addRect(content) }
        cg.clip()
        image.draw(in: imageRect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        for a in annotations { drawAnnotation(a, cg: cg) }
        cg.restoreGState()

        if showSelection, let id = selectedID, let a = annotations.first(where: { $0.id == id }) {
            drawHandles(a, cg: cg)
        }
        if cropOverlay, let c = crop {
            cg.saveGState()
            cg.setFillColor(NSColor.black.withAlphaComponent(0.5).cgColor)
            cg.addRect(imageRect); cg.addRect(c)
            cg.fillPath(using: .evenOdd)
            cg.setStrokeColor(NSColor.white.cgColor); cg.setLineWidth(2)
            cg.stroke(c)
            cg.restoreGState()
        }
    }

    private func drawHandles(_ a: Annotation, cg: CGContext) {
        let b = a.bounds.insetBy(dx: -4, dy: -4)
        cg.saveGState()
        cg.setStrokeColor(NSColor.systemBlue.cgColor); cg.setLineWidth(1.5); cg.setLineDash(phase: 0, lengths: [5, 3])
        cg.stroke(b)
        cg.setLineDash(phase: 0, lengths: [])
        let pts: [CGPoint] = (a.kind == .arrow || a.kind == .line || a.kind == .rect || a.kind == .ellipse || a.kind == .blur || a.kind == .highlight) ? [a.p1, a.p2] : []
        for p in pts {
            cg.setFillColor(NSColor.white.cgColor)
            cg.fillEllipse(in: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
            cg.setStrokeColor(NSColor.systemBlue.cgColor)
            cg.strokeEllipse(in: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
        }
        cg.restoreGState()
    }

    func drawAnnotation(_ a: Annotation, cg: CGContext) {
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setStrokeColor(a.color.cgColor)
        cg.setFillColor(a.color.cgColor)
        cg.setLineWidth(a.lineWidth)
        cg.setLineCap(.round); cg.setLineJoin(.round)
        let r = a.bounds
        switch a.kind {
        case .line:
            cg.move(to: a.p1); cg.addLine(to: a.p2); cg.strokePath()
        case .arrow:
            let ang = atan2(a.p2.y - a.p1.y, a.p2.x - a.p1.x)
            let head = max(14, a.lineWidth * 4)
            let base = CGPoint(x: a.p2.x - cos(ang) * head * 0.8, y: a.p2.y - sin(ang) * head * 0.8)
            cg.move(to: a.p1); cg.addLine(to: base); cg.strokePath()
            let left = CGPoint(x: a.p2.x - cos(ang - 0.45) * head, y: a.p2.y - sin(ang - 0.45) * head)
            let right = CGPoint(x: a.p2.x - cos(ang + 0.45) * head, y: a.p2.y - sin(ang + 0.45) * head)
            cg.move(to: a.p2); cg.addLine(to: left); cg.addLine(to: right); cg.closePath(); cg.fillPath()
        case .rect:
            if a.filled { cg.setFillColor(a.color.withAlphaComponent(0.25).cgColor); cg.fill(r) }
            cg.stroke(r)
        case .ellipse:
            if a.filled { cg.setFillColor(a.color.withAlphaComponent(0.25).cgColor); cg.fillEllipse(in: r) }
            cg.strokeEllipse(in: r)
        case .highlight:
            cg.setFillColor(NSColor.systemYellow.withAlphaComponent(0.45).cgColor)
            cg.fill(r)
        case .blur:
            cg.addRect(r); cg.clip()
            pixelated.draw(in: imageRect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        case .number:
            let rad = a.numberRadius
            let circle = CGRect(x: a.p1.x - rad, y: a.p1.y - rad, width: rad * 2, height: rad * 2)
            cg.setFillColor(a.color.cgColor); cg.fillEllipse(in: circle)
            cg.setStrokeColor(NSColor.white.cgColor); cg.setLineWidth(max(2, rad * 0.12)); cg.strokeEllipse(in: circle.insetBy(dx: 1, dy: 1))
            let s = "\(a.number)" as NSString
            let f = NSFont.systemFont(ofSize: rad * 1.05, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: NSColor.white]
            let sz = s.size(withAttributes: attrs)
            s.draw(at: CGPoint(x: a.p1.x - sz.width / 2, y: a.p1.y - sz.height / 2), withAttributes: attrs)
        case .text:
            let s = a.text as NSString
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = CGSize(width: 0, height: -1)
            s.draw(with: CGRect(x: a.p1.x + 4, y: a.p1.y + 2, width: 2000, height: 2000), options: [.usesLineFragmentOrigin],
                   attributes: [.font: a.font, .foregroundColor: a.color, .shadow: shadow])
        case .pen:
            guard let f = a.points.first else { break }
            cg.move(to: f)
            for p in a.points.dropFirst() { cg.addLine(to: p) }
            cg.strokePath()
        case .select, .crop: break
        }
    }

    // MARK: - Export

    func renderFinal() -> NSImage {
        let content = contentRect(forCropMode: false)
        let pad = padding(forCropMode: false)
        let total = content.insetBy(dx: -pad, dy: -pad)
        let s = pixelScale
        let w = max(1, Int((total.width * s).rounded())), h = max(1, Int((total.height * s).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return image }
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: s, y: -s)
        cg.translateBy(x: -total.minX, y: -total.minY)
        draw(in: cg, content: content, pad: pad, showSelection: false, cropOverlay: false)
        guard let out = cg.makeImage() else { return image }
        return NSImage(cgImage: out, size: NSSize(width: total.width, height: total.height))
    }
}
