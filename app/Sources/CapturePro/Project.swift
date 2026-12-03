import Foundation
import AppKit

enum BgKind: String, Codable, CaseIterable { case color, gradient, image }
enum LayoutKind: String, Codable, CaseIterable {
    case bubble, screenOnly, cameraOnly, sideBySide
    var label: String {
        switch self {
        case .bubble: return "Écran + bulle caméra"
        case .screenOnly: return "Écran seul"
        case .cameraOnly: return "Caméra seule"
        case .sideBySide: return "Côte à côte"
        }
    }
}
enum AspectKind: String, Codable, CaseIterable {
    case source, r16x9, r9x16, r1x1, r4x5
    var label: String {
        switch self { case .source: return "Original"; case .r16x9: return "16:9"; case .r9x16: return "9:16"; case .r1x1: return "1:1"; case .r4x5: return "4:5" }
    }
    var size: CGSize {
        switch self {
        case .source, .r16x9: return CGSize(width: 1920, height: 1080)   // « Original » : voir Style.canvasSize
        case .r9x16: return CGSize(width: 1080, height: 1920)
        case .r1x1: return CGSize(width: 1080, height: 1080)
        case .r4x5: return CGSize(width: 1080, height: 1350)
        }
    }
}
enum AvatarSource: String, Codable, CaseIterable { case camera, image, none }
enum AvatarShape: String, Codable, CaseIterable {
    case circle, rounded, rectangle, vertical
    var label: String {
        switch self { case .circle: return "Cercle"; case .rounded: return "Carré"; case .rectangle: return "Rectangle"; case .vertical: return "Vertical" }
    }
    /// Largeur / hauteur de la forme.
    var ratio: Double {
        switch self { case .rectangle: return 1.5; case .vertical: return 0.7; default: return 1 }
    }
}
enum CamBackground: String, Codable, CaseIterable {
    case none, blur, color, image
    var label: String {
        switch self {
        case .none: return "Aucun"
        case .blur: return "Flou (profondeur)"
        case .color: return "Couleur"
        case .image: return "Image"
        }
    }
}

extension Style {
    /// Vrai si une retouche d'image est active (évite un passage de filtres inutile).
    var hasCamAdjustments: Bool {
        camBrightness != 0 || camContrast != 1 || camSaturation != 1 || camWarmth != 0 || camSharpness != 0
            || camShadows != 0 || camHighlights != 1 || camVignette != 0 || camZoom != 1
    }
    mutating func resetCamAdjustments() {
        let d = Style()
        camBrightness = d.camBrightness; camContrast = d.camContrast; camSaturation = d.camSaturation
        camWarmth = d.camWarmth; camSharpness = d.camSharpness; camShadows = d.camShadows
        camHighlights = d.camHighlights; camVignette = d.camVignette; camZoom = d.camZoom
    }
    /// Réglages prêts à l'emploi pour la caméra.
    mutating func applyCamPreset(_ p: CamPreset) {
        resetCamAdjustments()
        switch p {
        case .natural: break
        case .bright: camBrightness = 0.3; camShadows = 0.35; camHighlights = 0.85; camContrast = 1.05; camSharpness = 0.25
        case .studio: camContrast = 1.15; camSaturation = 1.1; camSharpness = 0.4; camVignette = 0.25; camShadows = 0.15
        case .warm: camWarmth = 0.5; camSaturation = 1.1; camBrightness = 0.1; camShadows = 0.2
        case .cool: camWarmth = -0.4; camContrast = 1.08; camSharpness = 0.3
        }
    }
}
enum CamPreset: String, CaseIterable {
    case natural, bright, studio, warm, cool
    var label: String {
        switch self {
        case .natural: return "Naturel"; case .bright: return "Lumineux"; case .studio: return "Studio"
        case .warm: return "Chaud"; case .cool: return "Froid"
        }
    }
}

/// Position du sujet à un instant de l'enregistrement (déplacements faits pendant la capture).
struct BubbleKey: Codable, Equatable {
    var t: Double
    var x: Double
    var y: Double
    var size: Double
}

struct CutRange: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: Double
    var end: Double
}

/// Tous les réglages de rendu. Rien n'est gravé dans les enregistrements bruts.
struct Style: Codable, Equatable {
    var bgKind: BgKind = .gradient
    var bgColor: String = "#5B3DF5"
    var gradA: String = "#6E56FF"
    var gradB: String = "#FF6EC7"
    var gradAngle: Double = 35
    var bgImagePath: String? = nil

    var padding: Double = 0.07          // fraction du petit côté
    var cornerRadius: Double = 0.022    // fraction du petit côté
    var shadow: Double = 0.5

    var layout: LayoutKind = .bubble
    var aspect: AspectKind = .r16x9
    /// Taille de la vidéo filmée, pour le format « Original » (0 : inconnue).
    var sourceWidth: Double = 0
    var sourceHeight: Double = 0
    /// Résolution voulue (petit côté en px, ex. 1440) pour un format fixe. 0 : taille standard du format.
    var outputHeight: Double = 0

    var avatarSource: AvatarSource = .camera
    var avatarImagePath: String? = nil
    var shape: AvatarShape = .circle
    var bubbleSize: Double = 0.24       // fraction du petit côté
    var bubbleX: Double = 0.88          // centre, 0..1 depuis la gauche
    var bubbleY: Double = 0.80          // centre, 0..1 depuis le haut
    var borderWidth: Double = 0.006     // fraction du petit côté
    var borderColor: String = "#FFFFFF"
    var avatarShadow: Double = 0.5
    var mirror: Bool = true

    var camBackground: CamBackground = .none
    var camBlur: Double = 0.5
    var camBgColor: String = "#1E1E2E"
    var camBgImagePath: String? = nil
    var camEdgeSoft: Double = 0.3       // adoucissement du contour du détourage

    // Retouche de l'image du sujet (neutre = valeurs par défaut)
    var camBrightness: Double = 0       // -1...1 (en vues d'exposition)
    var camContrast: Double = 1         // 0.5...1.5
    var camSaturation: Double = 1       // 0...2
    var camWarmth: Double = 0           // -1 (froid) ... 1 (chaud)
    var camSharpness: Double = 0        // 0...1
    var camShadows: Double = 0          // -1...1 (éclaircit / assombrit les ombres)
    var camHighlights: Double = 1       // 0...1 (1 = hautes lumières intactes, moins = récupérées)
    var camVignette: Double = 0         // 0...1
    var camZoom: Double = 1             // 1...2 (recadrage numérique)

    var highlightClicks: Bool = true
    var autoZoom: Bool = false
    var zoomLevel: Double = 1.7

    var trimStart: Double = 0
    var trimEnd: Double = 0             // 0 = jusqu'à la fin
    var cuts: [CutRange] = []
    /// Plages (temps écran) où le sujet est affiché en plein écran, posées par double clic pendant l'enregistrement.
    var focusRanges: [CutRange] = []
    /// Déplacements du sujet pendant l'enregistrement (temps écran). Vide : position fixe (bubbleX, bubbleY, bubbleSize).
    var bubbleTrack: [BubbleKey] = []

    var micVolume: Double = 1
    var systemVolume: Double = 1

    init() {}

    // Décodage tolérant : un champ absent prend sa valeur par défaut.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ cur: inout T) { if let x = try? c.decodeIfPresent(T.self, forKey: k) { cur = x } }
        v(.bgKind, &bgKind); v(.bgColor, &bgColor); v(.gradA, &gradA); v(.gradB, &gradB); v(.gradAngle, &gradAngle)
        bgImagePath = try? c.decodeIfPresent(String.self, forKey: .bgImagePath)
        v(.padding, &padding); v(.cornerRadius, &cornerRadius); v(.shadow, &shadow)
        v(.layout, &layout); v(.aspect, &aspect); v(.sourceWidth, &sourceWidth); v(.sourceHeight, &sourceHeight); v(.outputHeight, &outputHeight)
        v(.avatarSource, &avatarSource)
        avatarImagePath = try? c.decodeIfPresent(String.self, forKey: .avatarImagePath)
        v(.shape, &shape); v(.bubbleSize, &bubbleSize); v(.bubbleX, &bubbleX); v(.bubbleY, &bubbleY)
        v(.borderWidth, &borderWidth); v(.borderColor, &borderColor); v(.avatarShadow, &avatarShadow); v(.mirror, &mirror)
        v(.camBackground, &camBackground); v(.camBlur, &camBlur); v(.camBgColor, &camBgColor)
        camBgImagePath = try? c.decodeIfPresent(String.self, forKey: .camBgImagePath)
        v(.camEdgeSoft, &camEdgeSoft); v(.camBrightness, &camBrightness); v(.camContrast, &camContrast)
        v(.camSaturation, &camSaturation); v(.camWarmth, &camWarmth); v(.camSharpness, &camSharpness)
        v(.camShadows, &camShadows); v(.camHighlights, &camHighlights); v(.camVignette, &camVignette); v(.camZoom, &camZoom)
        v(.highlightClicks, &highlightClicks); v(.autoZoom, &autoZoom); v(.zoomLevel, &zoomLevel)
        v(.trimStart, &trimStart); v(.trimEnd, &trimEnd); v(.cuts, &cuts); v(.focusRanges, &focusRanges); v(.bubbleTrack, &bubbleTrack)
        v(.micVolume, &micVolume); v(.systemVolume, &systemVolume)
    }
}

extension Style {
    /// Taille de rendu : celle de la zone filmée en « Original », sinon le format choisi.
    var canvasSize: CGSize {
        if aspect == .source, sourceWidth >= 2, sourceHeight >= 2 {
            return CGSize(width: floor(sourceWidth / 2) * 2, height: floor(sourceHeight / 2) * 2)
        }
        let base = aspect.size
        guard outputHeight >= 2 else { return base }
        let k = outputHeight / min(base.width, base.height)
        return CGSize(width: (base.width * k / 2).rounded() * 2, height: (base.height * k / 2).rounded() * 2)
    }

    /// Style avec la position du sujet à l'instant `t` (interpolée entre deux points enregistrés).
    func withBubble(at t: Double) -> Style {
        guard let first = bubbleTrack.first, let last = bubbleTrack.last else { return self }
        var out = self
        func set(_ k: BubbleKey) { out.bubbleX = k.x; out.bubbleY = k.y; out.bubbleSize = k.size }
        if t <= first.t { set(first); return out }
        if t >= last.t { set(last); return out }
        // dichotomie : dernier point dont t <= instant demandé
        var lo = 0, hi = bubbleTrack.count - 1
        while hi - lo > 1 { let mid = (lo + hi) / 2; if bubbleTrack[mid].t <= t { lo = mid } else { hi = mid } }
        let a = bubbleTrack[lo], b = bubbleTrack[hi]
        let f = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
        set(BubbleKey(t: t, x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f, size: a.size + (b.size - a.size) * f))
        return out
    }
}

struct PointerEvent: Codable {
    var t: Double      // secondes depuis le début de l'écran
    var x: Double      // 0..1 depuis la gauche de la zone filmée
    var y: Double      // 0..1 depuis le haut
    var kind: String   // "move", "down"
}

struct ProjectMeta: Codable {
    var id: String
    var name: String
    var createdAt: Date
    var screenFile: String
    var cameraFile: String?
    var micFile: String?
    var systemFile: String?
    var cameraOffset: Double = 0     // début caméra - début écran (s)
    var micOffset: Double = 0
    var systemOffset: Double = 0
    var screenWidth: Double
    var screenHeight: Double
    var duration: Double
    var eventsFile: String? = "events.json"
    var source: String = "mac"       // "mac" ou "chrome"

    init(id: String, name: String, createdAt: Date, screenFile: String, cameraFile: String? = nil, micFile: String? = nil,
         systemFile: String? = nil, cameraOffset: Double = 0, micOffset: Double = 0, systemOffset: Double = 0,
         screenWidth: Double, screenHeight: Double, duration: Double, eventsFile: String? = "events.json", source: String = "mac") {
        self.id = id; self.name = name; self.createdAt = createdAt; self.screenFile = screenFile
        self.cameraFile = cameraFile; self.micFile = micFile; self.systemFile = systemFile
        self.cameraOffset = cameraOffset; self.micOffset = micOffset; self.systemOffset = systemOffset
        self.screenWidth = screenWidth; self.screenHeight = screenHeight; self.duration = duration
        self.eventsFile = eventsFile; self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        screenFile = try c.decode(String.self, forKey: .screenFile)
        cameraFile = try c.decodeIfPresent(String.self, forKey: .cameraFile)
        micFile = try c.decodeIfPresent(String.self, forKey: .micFile)
        systemFile = try c.decodeIfPresent(String.self, forKey: .systemFile)
        cameraOffset = try c.decodeIfPresent(Double.self, forKey: .cameraOffset) ?? 0
        micOffset = try c.decodeIfPresent(Double.self, forKey: .micOffset) ?? 0
        systemOffset = try c.decodeIfPresent(Double.self, forKey: .systemOffset) ?? 0
        screenWidth = try c.decode(Double.self, forKey: .screenWidth)
        screenHeight = try c.decode(Double.self, forKey: .screenHeight)
        duration = try c.decode(Double.self, forKey: .duration)
        eventsFile = try c.decodeIfPresent(String.self, forKey: .eventsFile)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "mac"
    }
}

/// Un projet = un dossier .cpproj : pistes brutes + project.json (méta + style) + events.json.
final class Project: ObservableObject {
    let folder: URL
    @Published var meta: ProjectMeta
    @Published var style: Style
    var events: [PointerEvent] = []

    init(folder: URL, meta: ProjectMeta, style: Style) {
        self.folder = folder
        self.meta = meta
        self.style = style
        loadEvents()
    }

    static func load(folder: URL) -> Project? {
        let jd = JSONDecoder()
        jd.dateDecodingStrategy = .iso8601
        guard let md = try? Data(contentsOf: folder.appendingPathComponent("meta.json")),
              let meta = try? jd.decode(ProjectMeta.self, from: md) else { return nil }
        var style = Style()
        if let sd = try? Data(contentsOf: folder.appendingPathComponent("style.json")),
           let s = try? jd.decode(Style.self, from: sd) { style = s }
        // anciens projets : le format « Original » a besoin de la taille de l'écran filmé
        if style.sourceWidth < 2 { style.sourceWidth = meta.screenWidth; style.sourceHeight = meta.screenHeight }
        return Project(folder: folder, meta: meta, style: style)
    }

    func save() {
        let je = JSONEncoder()
        je.dateEncodingStrategy = .iso8601
        je.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? je.encode(meta).write(to: folder.appendingPathComponent("meta.json"))
        try? je.encode(style).write(to: folder.appendingPathComponent("style.json"))
    }

    func loadEvents() {
        guard let f = meta.eventsFile, let d = try? Data(contentsOf: folder.appendingPathComponent(f)),
              let e = try? JSONDecoder().decode([PointerEvent].self, from: d) else { return }
        events = e
    }

    func url(_ name: String?) -> URL? { name.map { folder.appendingPathComponent($0) } }
    var screenURL: URL { folder.appendingPathComponent(meta.screenFile) }
    var cameraURL: URL? { url(meta.cameraFile) }
    var micURL: URL? { url(meta.micFile) }
    var systemURL: URL? { url(meta.systemFile) }

    var hasCamera: Bool { meta.cameraFile != nil }

    static func list() -> [Project] {
        let root = AppSettings.shared.projectsFolder
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "cpproj" }.compactMap { Project.load(folder: $0) }
            .sorted { $0.meta.createdAt > $1.meta.createdAt }
    }
}
