import AppKit
import ScreenCaptureKit
import CoreImage

enum CaptureError: LocalizedError {
    case permission, failed(String)
    var errorDescription: String? {
        switch self {
        case .permission: return "L'autorisation « Enregistrement de l'écran » manque. Ouvre Réglages Système > Confidentialité et sécurité > Enregistrement de l'écran et active capture-pro."
        case .failed(let s): return s
        }
    }
}

enum ScreenCapture {
    /// Inventaire des fenêtres partageables : l'appel système prend souvent plus de 100 ms.
    /// Gardé en cache quelques secondes et préchargé pendant la sélection, hors du chemin critique.
    private actor ContentCache {
        static let shared = ContentCache()
        private var content: SCShareableContent?
        private var at: CFAbsoluteTime = 0

        func get(maxAge: Double) async throws -> SCShareableContent {
            if let c = content, CFAbsoluteTimeGetCurrent() - at < maxAge { return c }
            let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            content = c
            at = CFAbsoluteTimeGetCurrent()
            return c
        }
    }

    /// Précharge l'inventaire (appelé dès l'ouverture de la sélection).
    static func prefetchContent() {
        Task { _ = try? await ContentCache.shared.get(maxAge: 0.5) }
    }

    /// Réveille le service de capture au démarrage : la première prise de vue coûte
    /// sinon une centaine de millisecondes de plus que les suivantes.
    static func prewarm() {
        guard Permissions.screenRecording else { return }
        Task {
            guard let content = try? await ContentCache.shared.get(maxAge: 5), let d = content.displays.first else { return }
            let cfg = SCStreamConfiguration()
            cfg.width = 2; cfg.height = 2
            cfg.sourceRect = CGRect(x: 0, y: 0, width: 2, height: 2)
            cfg.showsCursor = false
            let filter = SCContentFilter(display: d, excludingApplications: [], exceptingWindows: [])
            _ = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        }
    }

    static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Fenêtres de l'application elle-même (à exclure des captures).
    static func ownWindows(_ content: SCShareableContent) -> [SCWindow] {
        let me = getpid()
        return content.windows.filter { $0.owningApplication?.processID == me }
    }

    static func desktopIconWindows(_ content: SCShareableContent) -> [SCWindow] {
        content.windows.filter { $0.owningApplication?.bundleIdentifier == "com.apple.finder" && $0.windowLayer < 0 }
    }

    /// Capture d'une image fixe d'une zone, d'une fenêtre ou d'un écran.
    static func image(of target: CaptureTarget, hideDesktopIcons: Bool = false, windowShadow: Bool = true) async throws -> NSImage {
        guard Permissions.screenRecording else { throw CaptureError.permission }
        let tc0 = CFAbsoluteTimeGetCurrent()
        // masquer les icônes du bureau exige une liste de fenêtres à jour ; sinon le cache suffit,
        // car l'exclusion porte alors sur l'application entière et non sur des fenêtres précises
        let content = hideDesktopIcons
            ? try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            : try await ContentCache.shared.get(maxAge: 3)
        let tc1 = CFAbsoluteTimeGetCurrent()
        var excluded = ownWindows(content)
        if hideDesktopIcons { excluded += desktopIconWindows(content) }
        let ownApps = content.applications.filter { $0.processID == getpid() }
        let cfg = SCStreamConfiguration()
        cfg.showsCursor = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.captureResolution = .best
        var filter: SCContentFilter
        var pxSize: CGSize
        var scale: CGFloat = 2

        func display(for screen: NSScreen) -> SCDisplay? {
            content.displays.first { $0.displayID == displayID(screen) } ?? content.displays.first
        }
        func filterFor(_ d: SCDisplay) -> SCContentFilter {
            // nos propres fenêtres (réticule, aperçus, bulles) ne doivent jamais apparaître :
            // exclure l'application entière reste juste même si l'inventaire date de quelques secondes
            hideDesktopIcons ? SCContentFilter(display: d, excludingWindows: excluded)
                             : SCContentFilter(display: d, excludingApplications: ownApps, exceptingWindows: [])
        }
        switch target {
        case .display(let s):
            guard let d = display(for: s) else { throw CaptureError.failed("Écran introuvable") }
            filter = filterFor(d)
            scale = s.backingScaleFactor
            pxSize = CGSize(width: s.frame.width * scale, height: s.frame.height * scale)
        case .area(let s, let rect):
            guard let d = display(for: s) else { throw CaptureError.failed("Écran introuvable") }
            filter = filterFor(d)
            scale = s.backingScaleFactor
            let f = s.frame
            cfg.sourceRect = CGRect(x: rect.minX - f.minX, y: f.maxY - rect.maxY, width: rect.width, height: rect.height)
            pxSize = CGSize(width: rect.width * scale, height: rect.height * scale)
        case .window(let w):
            filter = SCContentFilter(desktopIndependentWindow: w)
            cfg.ignoreShadowsSingleWindow = !windowShadow
            let info = SCShareableContent.info(for: filter)
            scale = CGFloat(info.pointPixelScale)
            pxSize = CGSize(width: info.contentRect.width * scale, height: info.contentRect.height * scale)
        }
        cfg.width = max(1, Int(pxSize.width.rounded()))
        cfg.height = max(1, Int(pxSize.height.rounded()))
        let tc2 = CFAbsoluteTimeGetCurrent()
        let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let tc3 = CFAbsoluteTimeGetCurrent()
        log(String(format: "capture : inventaire des fenêtres %.0f ms, filtre %.0f ms, prise de vue %.0f ms (total %.0f ms)",
                   (tc1 - tc0) * 1000, (tc2 - tc1) * 1000, (tc3 - tc2) * 1000, (tc3 - tc0) * 1000))
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
    }
}

/// Fournit l'image au presse-papiers seulement si une app la réclame : encoder tout de suite
/// coûtait des centaines de millisecondes après chaque capture.
private final class LazyImageOwner: NSObject, NSPasteboardTypeOwner {
    let image: NSImage
    init(_ i: NSImage) { image = i }
    func pasteboard(_ pb: NSPasteboard?, provideDataForType type: NSPasteboard.PasteboardType) {
        switch type {
        case .png: pb?.setData(image.pngData(), forType: .png)
        case .tiff: pb?.setData(image.tiffRepresentation, forType: .tiff)
        default: break
        }
    }
}

/// Enregistre une image capturée dans le dossier de sauvegarde et notifie le reste de l'app.
enum CaptureStore {
    /// Encodage et écriture : plusieurs centaines de millisecondes pour une capture en 4K,
    /// donc jamais sur le thread principal sauf si l'appelant a besoin du fichier tout de suite.
    private static let diskQueue = DispatchQueue(label: "capture-pro.disque", qos: .userInitiated)
    /// Propriétaire du contenu différé du presse-papiers, gardé en vie tant qu'il peut être réclamé.
    nonisolated(unsafe) private static var pasteboardOwner: LazyImageOwner?

    private static func destination(_ prefix: String) -> (URL, String) {
        let s = AppSettings.shared
        let ext = s.imageFormat == "jpg" ? "jpg" : "png"
        return (s.saveFolder.appendingPathComponent("\(prefix) \(Fmt.stamp()).\(ext)"), ext)
    }

    private static func encodeAndWrite(_ image: NSImage, to url: URL, ext: String) -> URL? {
        let data = ext == "jpg" ? image.jpegData() : image.pngData()
        do { try data?.write(to: url); return url } catch { log("sauvegarde: \(error)"); return nil }
    }

    static func save(_ image: NSImage, prefix: String = "Capture") -> URL? {
        let (url, ext) = destination(prefix)
        return encodeAndWrite(image, to: url, ext: ext)
    }

    /// Réécrit un fichier existant (capture modifiée dans l'éditeur), en arrière-plan.
    static func saveAsync(_ image: NSImage, to url: URL, completion: @escaping (URL?) -> Void) {
        let ext = url.pathExtension.lowercased() == "jpg" || url.pathExtension.lowercased() == "jpeg" ? "jpg" : "png"
        diskQueue.async {
            let r = encodeAndWrite(image, to: url, ext: ext)
            DispatchQueue.main.async { completion(r) }
        }
    }

    /// Même chose en arrière-plan : le chemin est connu tout de suite, le fichier arrive après.
    static func saveAsync(_ image: NSImage, prefix: String = "Capture", completion: @escaping (URL?) -> Void) {
        let (url, ext) = destination(prefix)
        diskQueue.async {
            let r = encodeAndWrite(image, to: url, ext: ext)
            DispatchQueue.main.async { completion(r) }
        }
    }

    /// Le presse-papiers est rempli en deux temps : d'abord une promesse (instantanée, l'image
    /// n'est encodée que si une app la réclame), puis les données réelles écrites en arrière-plan,
    /// pour qu'un collage reste possible même après la fermeture de capture-pro.
    static func copyToPasteboard(_ image: NSImage) {
        let owner = LazyImageOwner(image)
        pasteboardOwner = owner
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.addTypes([.png, .tiff], owner: owner)
        let stamp = pb.changeCount
        diskQueue.async {
            guard let data = image.pngData() else { return }
            DispatchQueue.main.async {
                // rien écrit si une autre copie est passée entre-temps
                guard pb.changeCount == stamp else { return }
                pb.setData(data, forType: .png)
            }
        }
    }

    static func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}

/// Sons gardés en mémoire : les charger au moment de jouer coûtait de 30 à 150 ms.
private enum Sounds {
    nonisolated(unsafe) static var cache: [String: NSSound] = [:]
    static func sound(_ name: String) -> NSSound? {
        if let s = cache[name] { return s }
        let s = NSSound(named: NSSound.Name(name))
        cache[name] = s
        return s
    }
    static func preload() { for n in ["Pop", "Tink", "Basso"] { _ = sound(n) } }
}

func preloadSounds() { Sounds.preload() }

func playSound(_ name: String) {
    guard AppSettings.shared.playSounds else { return }
    guard let s = Sounds.sound(name) else { return }
    if s.isPlaying { s.stop() }
    s.play()
}
