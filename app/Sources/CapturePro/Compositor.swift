import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import AppKit

/// Style partagé entre l'éditeur et le compositeur : modifier `style` puis re-rendre l'image courante.
final class StyleBox {
    private let lock = NSLock()
    private var _style: Style
    var style: Style {
        get { lock.lock(); defer { lock.unlock() }; return _style }
        set { lock.lock(); _style = newValue; lock.unlock() }
    }
    var events: [PointerEvent]
    var screenSize: CGSize
    var cameraSize: CGSize
    var hasCamera: Bool
    init(style: Style, events: [PointerEvent], screenSize: CGSize, cameraSize: CGSize, hasCamera: Bool) {
        self._style = style; self.events = events; self.screenSize = screenSize
        self.cameraSize = cameraSize; self.hasCamera = hasCamera
    }
}

final class StyleInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let box: StyleBox
    /// source = composition + offset (pour retrouver les événements du curseur après découpe)
    let sourceOffset: Double
    static let screenTrackID: CMPersistentTrackID = 1
    static let cameraTrackID: CMPersistentTrackID = 2

    init(timeRange: CMTimeRange, box: StyleBox, sourceOffset: Double, hasCamera: Bool) {
        self.timeRange = timeRange
        self.box = box
        self.sourceOffset = sourceOffset
        var ids: [NSValue] = [NSNumber(value: StyleInstruction.screenTrackID)]
        if hasCamera { ids.append(NSNumber(value: StyleInstruction.cameraTrackID)) }
        self.requiredSourceTrackIDs = ids
        super.init()
    }
}

final class StyleCompositor: NSObject, AVVideoCompositing {
    var sourcePixelBufferAttributes: [String: Any]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]
    ]
    var requiredPixelBufferAttributesForRenderContext: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]
    ]

    private let ctx: CIContext = {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        return CIContext(options: [.workingColorSpace: cs, .outputColorSpace: cs])
    }()
    private let queue = DispatchQueue(label: "capturepro.compositor", qos: .userInitiated)
    private var renderer = FrameRenderer()

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            autoreleasepool {
                guard let instr = request.videoCompositionInstruction as? StyleInstruction,
                      let out = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(domain: "capturepro", code: 1))
                    return
                }
                let screenBuf = request.sourceFrame(byTrackID: StyleInstruction.screenTrackID)
                let camBuf = instr.box.hasCamera ? request.sourceFrame(byTrackID: StyleInstruction.cameraTrackID) : nil
                let t = request.compositionTime.seconds + instr.sourceOffset
                let size = request.renderContext.size
                let img = self.renderer.render(style: instr.box.style, events: instr.box.events,
                                               screen: screenBuf, camera: camBuf, time: t, size: size)
                self.ctx.render(img, to: out, bounds: CGRect(origin: .zero, size: size),
                                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                request.finish(withComposedVideoFrame: out)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {}
}

/// Dessine une image finale à partir d'un style, d'une image d'écran et (option) d'une image caméra.
final class FrameRenderer {
    private var maskCache: [String: CIImage] = [:]
    private var bgCache: (key: String, image: CIImage)?
    private var imageCache: [String: CIImage] = [:]
    private let segRequest: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    // MARK: - Utilitaires

    func shapeMask(width: CGFloat, height: CGFloat, radius: CGFloat) -> CIImage {
        let key = "\(Int(width))x\(Int(height))r\(Int(radius))"
        if let m = maskCache[key] { return m }
        let w = max(1, Int(width)), h = max(1, Int(height))
        let cs = CGColorSpaceCreateDeviceGray()
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: cs,
                                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return CIImage.empty() }
        c.setFillColor(gray: 0, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(gray: 1, alpha: 1)
        let r = min(radius, CGFloat(min(w, h)) / 2)
        c.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
        c.fillPath()
        let img = CIImage(cgImage: c.makeImage()!)
        if maskCache.count > 40 { maskCache.removeAll() }
        maskCache[key] = img
        return img
    }

    func loadImage(_ path: String?) -> CIImage? {
        guard let p = path else { return nil }
        if let i = imageCache[p] { return i }
        guard let img = CIImage(contentsOf: URL(fileURLWithPath: p), options: [.applyOrientationProperty: true]) else { return nil }
        imageCache[p] = img
        return img
    }

    /// Image `src` placée dans `rect` avec masque arrondi, ombre portée optionnelle.
    func placed(_ src: CIImage, in rect: CGRect, radius: CGFloat, shadow: Double, shadowScale: CGFloat,
                fill: Bool = false) -> CIImage {
        let srcRect = src.extent
        let target = fill ? rect.aspectFill(srcRect.size) : rect
        let sx = target.width / srcRect.width, sy = target.height / srcRect.height
        var moved = src.transformed(by: CGAffineTransform(translationX: -srcRect.minX, y: -srcRect.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
        // masque à la taille de `rect`
        let mask = shapeMask(width: rect.width, height: rect.height, radius: radius)
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        moved = moved.cropped(to: rect)
        let clear = CIImage(color: .clear).cropped(to: rect)
        let masked = moved.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: clear, kCIInputMaskImageKey: mask])
        guard shadow > 0.01 else { return masked }
        // ombre : le masque flouté, décalé vers le bas, teinté en noir
        let blur = 28 * shadowScale
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(0.55 * shadow)))
            .cropped(to: rect.insetBy(dx: -blur * 3, dy: -blur * 3))
        let maskPadded = mask.composited(over: CIImage(color: .black).cropped(to: rect.insetBy(dx: -blur * 3, dy: -blur * 3)))
        let blurredMask = maskPadded.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blur])
            .transformed(by: CGAffineTransform(translationX: 0, y: -12 * shadowScale))
            .cropped(to: rect.insetBy(dx: -blur * 3, dy: -blur * 3))
        let clearBig = CIImage(color: .clear).cropped(to: rect.insetBy(dx: -blur * 3, dy: -blur * 3))
        let shadowImg = black.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: clearBig, kCIInputMaskImageKey: blurredMask])
        return masked.composited(over: shadowImg)
    }

    func background(style: Style, size: CGSize) -> CIImage {
        let key = "\(style.bgKind)|\(style.bgColor)|\(style.gradA)|\(style.gradB)|\(style.gradAngle)|\(style.bgImagePath ?? "")|\(Int(size.width))x\(Int(size.height))"
        if let b = bgCache, b.key == key { return b.image }
        let rect = CGRect(origin: .zero, size: size)
        var img: CIImage
        switch style.bgKind {
        case .color:
            img = CIImage(color: CIColor(hex: style.bgColor)).cropped(to: rect)
        case .gradient:
            let a = style.gradAngle * .pi / 180
            let dx = CGFloat(cos(a)), dy = CGFloat(sin(a))
            let half = (abs(dx) * size.width + abs(dy) * size.height) / 2
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let f = CIFilter.linearGradient()
            f.point0 = CGPoint(x: c.x - dx * half, y: c.y + dy * half)
            f.point1 = CGPoint(x: c.x + dx * half, y: c.y - dy * half)
            f.color0 = CIColor(hex: style.gradA)
            f.color1 = CIColor(hex: style.gradB)
            img = (f.outputImage ?? CIImage(color: .black)).cropped(to: rect)
        case .image:
            if let src = loadImage(style.bgImagePath) {
                let t = rect.aspectFill(src.extent.size)
                img = src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))
                    .transformed(by: CGAffineTransform(scaleX: t.width / src.extent.width, y: t.height / src.extent.height))
                    .transformed(by: CGAffineTransform(translationX: t.minX, y: t.minY))
                    .cropped(to: rect)
            } else {
                img = CIImage(color: CIColor(hex: style.bgColor)).cropped(to: rect)
            }
        }
        bgCache = (key, img)
        return img
    }

    // MARK: - Zoom automatique

    /// Retourne (zoom, centre normalisé) à l'instant t, selon les clics.
    func zoomState(style: Style, events: [PointerEvent], t: Double) -> (Double, CGPoint) {
        guard style.autoZoom else { return (1, CGPoint(x: 0.5, y: 0.5)) }
        let hold = 2.2, easeIn = 0.45, easeOut = 0.6
        var best: (Double, CGPoint) = (1, CGPoint(x: 0.5, y: 0.5))
        for e in events where e.kind == "down" {
            let dt = t - e.t
            if dt < -easeIn || dt > hold + easeOut { continue }
            var k: Double
            if dt < 0 { k = (dt + easeIn) / easeIn }
            else if dt <= hold { k = 1 }
            else { k = 1 - (dt - hold) / easeOut }
            k = k * k * (3 - 2 * k)
            let z = 1 + (style.zoomLevel - 1) * k
            if z > best.0 { best = (z, CGPoint(x: e.x, y: e.y)) }
        }
        return best
    }

    func clickRipples(style: Style, events: [PointerEvent], t: Double, screenSize: CGSize) -> CIImage? {
        guard style.highlightClicks else { return nil }
        var result: CIImage?
        for e in events where e.kind == "down" {
            let dt = t - e.t
            if dt < 0 || dt > 0.6 { continue }
            let k = dt / 0.6
            let radius = 18 + 46 * k
            let alpha = (1 - k) * 0.85
            let center = CIVector(x: e.x * screenSize.width, y: (1 - e.y) * screenSize.height)
            let f = CIFilter.radialGradient()
            f.center = CGPoint(x: center.x, y: center.y)
            f.radius0 = Float(radius - 6)
            f.radius1 = Float(radius)
            f.color0 = CIColor(red: 1, green: 0.85, blue: 0.1, alpha: 0)
            f.color1 = CIColor(red: 1, green: 0.85, blue: 0.1, alpha: 0)
            // anneau + disque léger
            let disc = CIFilter.radialGradient()
            disc.center = f.center
            disc.radius0 = Float(radius - 1)
            disc.radius1 = Float(radius)
            disc.color0 = CIColor(red: 1, green: 0.82, blue: 0.1, alpha: CGFloat(alpha * 0.45))
            disc.color1 = CIColor(red: 1, green: 0.82, blue: 0.1, alpha: 0)
            let ring = CIFilter.radialGradient()
            ring.center = f.center
            ring.radius0 = Float(radius - 4)
            ring.radius1 = Float(radius)
            ring.color0 = CIColor(red: 1, green: 0.9, blue: 0.2, alpha: 0)
            ring.color1 = CIColor(red: 1, green: 0.9, blue: 0.2, alpha: CGFloat(alpha))
            let inner = CIFilter.radialGradient()
            inner.center = f.center
            inner.radius0 = Float(radius - 3)
            inner.radius1 = Float(radius + 1)
            inner.color0 = CIColor(red: 1, green: 0.9, blue: 0.2, alpha: CGFloat(alpha))
            inner.color1 = CIColor(red: 1, green: 0.9, blue: 0.2, alpha: 0)
            if let a = inner.outputImage {
                // disque plein translucide
                let fill = CIFilter.radialGradient()
                fill.center = f.center
                fill.radius0 = Float(radius - 2)
                fill.radius1 = Float(radius - 1)
                fill.color0 = CIColor(red: 1, green: 0.85, blue: 0.1, alpha: CGFloat(alpha * 0.35))
                fill.color1 = CIColor(red: 1, green: 0.85, blue: 0.1, alpha: 0)
                var comp = a
                if let fl = fill.outputImage { comp = a.composited(over: fl) }
                result = result.map { comp.composited(over: $0) } ?? comp
            }
        }
        return result?.cropped(to: CGRect(origin: .zero, size: screenSize))
    }

    // MARK: - Caméra

    func segment(_ cam: CIImage) -> CIImage? {
        let handler = VNImageRequestHandler(ciImage: cam, options: [:])
        do {
            try handler.perform([segRequest])
            guard let buf = segRequest.results?.first?.pixelBuffer else { return nil }
            var m = CIImage(cvPixelBuffer: buf)
            m = m.transformed(by: CGAffineTransform(scaleX: cam.extent.width / m.extent.width,
                                                    y: cam.extent.height / m.extent.height))
            return m.cropped(to: cam.extent)
        } catch { return nil }
    }

    /// Retouche colorimétrique et netteté du sujet (l'image brute n'est jamais modifiée).
    func adjusted(_ img: CIImage, style: Style) -> CIImage {
        guard style.hasCamAdjustments else { return img }
        var out = img
        let ext = img.extent
        if style.camZoom > 1 {
            let z = style.camZoom
            let cw = ext.width / z, ch = ext.height / z
            let crop = CGRect(x: ext.midX - cw / 2, y: ext.midY - ch / 2, width: cw, height: ch)
            out = out.cropped(to: crop)
                .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                .transformed(by: CGAffineTransform(scaleX: z, y: z))
                .cropped(to: ext)
        }
        if style.camBrightness != 0 {
            out = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: style.camBrightness * 1.5])
        }
        if style.camContrast != 1 || style.camSaturation != 1 {
            out = out.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: style.camContrast, kCIInputSaturationKey: style.camSaturation])
        }
        if style.camShadows != 0 || style.camHighlights != 1 {
            out = out.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputShadowAmount": style.camShadows, "inputHighlightAmount": style.camHighlights])
        }
        if style.camWarmth != 0 {
            // 6500 K = neutre ; plus bas = image plus chaude
            out = out.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 - 2200 * style.camWarmth, y: 0),
                "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        }
        if style.camSharpness > 0 {
            out = out.applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: 2.5, kCIInputIntensityKey: 0.4 + 1.1 * style.camSharpness])
        }
        if style.camVignette > 0 {
            out = out.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: 1.6 * style.camVignette, kCIInputRadiusKey: max(ext.width, ext.height) / 900 * 1.4])
        }
        return out.cropped(to: ext)
    }

    func processedCamera(_ camIn: CIImage, style: Style) -> CIImage {
        var cam = camIn.transformed(by: CGAffineTransform(translationX: -camIn.extent.minX, y: -camIn.extent.minY))
        if style.mirror {
            cam = cam.transformed(by: CGAffineTransform(scaleX: -1, y: 1)).transformed(by: CGAffineTransform(translationX: cam.extent.width, y: 0))
        }
        let base = adjusted(cam, style: style)
        guard style.camBackground != .none, var mask = segment(base) else { return base }
        if style.camEdgeSoft > 0 {
            mask = mask.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.5 + 3.5 * style.camEdgeSoft])
                .cropped(to: base.extent)
        }
        let bg: CIImage
        switch style.camBackground {
        case .blur:
            bg = base.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 10 + 40 * style.camBlur]).cropped(to: base.extent)
        case .color:
            bg = CIImage(color: CIColor(hex: style.camBgColor)).cropped(to: base.extent)
        case .image:
            if let src = loadImage(style.camBgImagePath) {
                let t = base.extent.aspectFill(src.extent.size)
                bg = src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))
                    .transformed(by: CGAffineTransform(scaleX: t.width / src.extent.width, y: t.height / src.extent.height))
                    .transformed(by: CGAffineTransform(translationX: t.minX, y: t.minY))
                    .cropped(to: base.extent)
            } else {
                bg = CIImage(color: CIColor(hex: style.camBgColor)).cropped(to: base.extent)
            }
        case .none: bg = base
        }
        return base.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: bg, kCIInputMaskImageKey: mask])
    }

    /// Image avatar (caméra traitée ou image fixe), nil si aucun.
    func avatarImage(style: Style, camera: CVPixelBuffer?) -> CIImage? {
        switch style.avatarSource {
        case .none: return nil
        case .image:
            guard let src = loadImage(style.avatarImagePath) else { return nil }
            return src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))
        case .camera:
            guard let cam = camera else { return nil }
            return processedCamera(CIImage(cvPixelBuffer: cam), style: style)
        }
    }

    // MARK: - Rendu complet

    func render(style: Style, events: [PointerEvent], screen: CVPixelBuffer?, camera: CVPixelBuffer?,
                time: Double, size: CGSize) -> CIImage {
        let canvas = CGRect(origin: .zero, size: size)
        let minSide = min(size.width, size.height)
        let scale = minSide / 1080
        var out = background(style: style, size: size)

        let pad = style.padding * minSide
        let content = canvas.insetBy(dx: pad, dy: pad)
        let radius = style.cornerRadius * minSide

        // Écran avec zoom et clics
        var screenImg: CIImage?
        if let sb = screen {
            var s = CIImage(cvPixelBuffer: sb)
            let sSize = s.extent.size
            if let ripples = clickRipples(style: style, events: events, t: time, screenSize: sSize) {
                s = ripples.composited(over: s)
            }
            let (z, c) = zoomState(style: style, events: events, t: time)
            if z > 1.001 {
                let w = sSize.width / z, h = sSize.height / z
                var x = c.x * sSize.width - w / 2
                var y = (1 - c.y) * sSize.height - h / 2
                x = max(0, min(sSize.width - w, x)); y = max(0, min(sSize.height - h, y))
                s = s.cropped(to: CGRect(x: x, y: y, width: w, height: h))
            }
            screenImg = s
        }

        // double clic sur le sujet pendant l'enregistrement : plein écran sur ces plages
        let layout: LayoutKind = (style.layout != .screenOnly && style.focusRanges.contains { time >= $0.start && time < $0.end })
            ? .cameraOnly : style.layout
        let focused = layout == .cameraOnly && style.layout != .cameraOnly
        let avatar = (layout == .screenOnly) ? nil : avatarImage(style: style, camera: camera)

        switch layout {
        case .screenOnly:
            if let s = screenImg {
                let r = content.aspectFit(s.extent.size)
                out = placed(s, in: r, radius: radius, shadow: style.shadow, shadowScale: scale).composited(over: out)
            }
        case .cameraOnly:
            if let a = avatar {
                // double clic pendant l'enregistrement : le sujet occupe tout l'écran, sans fond, marge, coins ni ombre
                if focused {
                    out = placed(a, in: canvas, radius: 0, shadow: 0, shadowScale: scale, fill: true).composited(over: out)
                } else {
                    out = placed(a, in: content, radius: radius, shadow: style.shadow, shadowScale: scale, fill: true).composited(over: out)
                }
            } else if let s = screenImg {
                let r = content.aspectFit(s.extent.size)
                out = placed(s, in: r, radius: radius, shadow: style.shadow, shadowScale: scale).composited(over: out)
            }
        case .bubble:
            if let s = screenImg {
                let r = content.aspectFit(s.extent.size)
                out = placed(s, in: r, radius: radius, shadow: style.shadow, shadowScale: scale).composited(over: out)
            }
            if let a = avatar { out = bubble(a, style: style.withBubble(at: time), canvas: canvas, minSide: minSide, scale: scale).composited(over: out) }
        case .sideBySide:
            let gap = 0.025 * minSide
            let landscape = size.width >= size.height
            var sRect = content, cRect = content
            if landscape {
                let cw = content.width * 0.3
                cRect = CGRect(x: content.maxX - cw, y: content.minY, width: cw, height: content.height)
                sRect = CGRect(x: content.minX, y: content.minY, width: content.width - cw - gap, height: content.height)
            } else {
                let ch = content.height * 0.3
                cRect = CGRect(x: content.minX, y: content.minY, width: content.width, height: ch)
                sRect = CGRect(x: content.minX, y: content.minY + ch + gap, width: content.width, height: content.height - ch - gap)
            }
            if let s = screenImg {
                let r = sRect.aspectFit(s.extent.size)
                out = placed(s, in: r, radius: radius, shadow: style.shadow, shadowScale: scale).composited(over: out)
            }
            if let a = avatar {
                out = placed(a, in: cRect, radius: radius, shadow: style.shadow, shadowScale: scale, fill: true).composited(over: out)
            }
        }
        return out.cropped(to: canvas)
    }

    func bubble(_ a: CIImage, style: Style, canvas: CGRect, minSide: CGFloat, scale: CGFloat) -> CIImage {
        let d = style.bubbleSize * minSide
        let w = d * style.shape.ratio
        let cx = style.bubbleX * canvas.width
        let cy = (1 - style.bubbleY) * canvas.height
        let b = style.borderWidth * minSide
        let outer = CGRect(x: cx - w / 2, y: cy - d / 2, width: w, height: d)
        let rOuter = style.shape == .circle ? d / 2 : d * 0.22
        let inner = outer.insetBy(dx: b, dy: b)
        let rInner = max(0, rOuter - b)
        // bordure + ombre : forme pleine de la couleur de bordure
        let borderFill = CIImage(color: CIColor(hex: style.borderColor)).cropped(to: outer)
        var result = placed(borderFill, in: outer, radius: rOuter, shadow: style.avatarShadow, shadowScale: scale)
        let cam = placed(a, in: inner, radius: rInner, shadow: 0, shadowScale: scale, fill: true)
        result = cam.composited(over: result)
        return result
    }
}
