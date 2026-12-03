import Foundation
import AppKit

/// Réglages persistés (UserDefaults).
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    private func get<T>(_ key: String, _ def: T) -> T { (d.object(forKey: key) as? T) ?? def }

    // Général
    @Published var saveFolderPath: String { didSet { d.set(saveFolderPath, forKey: "saveFolderPath") } }
    @Published var projectsFolderPath: String { didSet { d.set(projectsFolderPath, forKey: "projectsFolderPath") } }
    @Published var copyAfterCapture: Bool { didSet { d.set(copyAfterCapture, forKey: "copyAfterCapture") } }
    @Published var showQuickOverlay: Bool { didSet { d.set(showQuickOverlay, forKey: "showQuickOverlay") } }
    @Published var overlayDuration: Double { didSet { d.set(overlayDuration, forKey: "overlayDuration") } }
    @Published var playSounds: Bool { didSet { d.set(playSounds, forKey: "playSounds") } }
    @Published var imageFormat: String { didSet { d.set(imageFormat, forKey: "imageFormat") } }

    // Captures
    @Published var windowShadow: Bool { didSet { d.set(windowShadow, forKey: "windowShadow") } }
    @Published var hideDesktopIcons: Bool { didSet { d.set(hideDesktopIcons, forKey: "hideDesktopIcons") } }
    @Published var rememberLastArea: Bool { didSet { d.set(rememberLastArea, forKey: "rememberLastArea") } }
    @Published var timerSeconds: Int { didSet { d.set(timerSeconds, forKey: "timerSeconds") } }
    @Published var ocrKeepLineBreaks: Bool { didSet { d.set(ocrKeepLineBreaks, forKey: "ocrKeepLineBreaks") } }

    // Enregistrement vidéo
    @Published var recFPS: Int { didSet { d.set(recFPS, forKey: "recFPS") } }
    @Published var recCountdown: Int { didSet { d.set(recCountdown, forKey: "recCountdown") } }
    @Published var recShowCursor: Bool { didSet { d.set(recShowCursor, forKey: "recShowCursor") } }
    @Published var recHighlightClicks: Bool { didSet { d.set(recHighlightClicks, forKey: "recHighlightClicks") } }
    @Published var recSystemAudio: Bool { didSet { d.set(recSystemAudio, forKey: "recSystemAudio") } }
    @Published var recMic: Bool { didSet { d.set(recMic, forKey: "recMic") } }
    @Published var recCamera: Bool { didSet { d.set(recCamera, forKey: "recCamera") } }
    @Published var micDeviceID: String { didSet { d.set(micDeviceID, forKey: "micDeviceID") } }
    @Published var cameraDeviceID: String { didSet { d.set(cameraDeviceID, forKey: "cameraDeviceID") } }
    @Published var recShowKeys: Bool { didSet { d.set(recShowKeys, forKey: "recShowKeys") } }
    @Published var recShowFrame: Bool { didSet { d.set(recShowFrame, forKey: "recShowFrame") } }
    @Published var recDimOutside: Bool { didSet { d.set(recDimOutside, forKey: "recDimOutside") } }
    @Published var recDoNotDisturb: Bool { didSet { d.set(recDoNotDisturb, forKey: "recDoNotDisturb") } }
    @Published var dndShortcutOn: String { didSet { d.set(dndShortcutOn, forKey: "dndShortcutOn") } }
    @Published var dndShortcutOff: String { didSet { d.set(dndShortcutOff, forKey: "dndShortcutOff") } }
    @Published var openEditorAfterRecording: Bool { didSet { d.set(openEditorAfterRecording, forKey: "openEditorAfterRecording") } }
    @Published var recMaxHeight: Int { didSet { d.set(recMaxHeight, forKey: "recMaxHeight") } }

    // Panneau avant enregistrement : fond, avatar, forme (appliqués au nouveau projet)
    @Published var recSetupAlways: Bool { didSet { d.set(recSetupAlways, forKey: "recSetupAlways") } }
    @Published var recStyle: Style {
        didSet { if let data = try? JSONEncoder().encode(recStyle) { d.set(data, forKey: "recStyle") } }
    }

    // GIF
    @Published var gifFPS: Int { didSet { d.set(gifFPS, forKey: "gifFPS") } }
    @Published var gifMaxWidth: Int { didSet { d.set(gifMaxWidth, forKey: "gifMaxWidth") } }
    @Published var gifQuality: Double { didSet { d.set(gifQuality, forKey: "gifQuality") } }

    // Historique des couleurs de fond
    @Published var colorHistory: [String] { didSet { d.set(colorHistory, forKey: "colorHistory") } }

    var lastArea: CGRect? {
        get {
            guard let s = d.string(forKey: "lastArea") else { return nil }
            let r = NSRectFromString(s)
            return r.isEmpty ? nil : r
        }
        set { if let r = newValue { d.set(NSStringFromRect(r), forKey: "lastArea") } }
    }

    var onboardingDone: Bool {
        get { d.bool(forKey: "onboardingDone") }
        set { d.set(newValue, forKey: "onboardingDone") }
    }

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        saveFolderPath = (UserDefaults.standard.string(forKey: "saveFolderPath")) ?? home.appendingPathComponent("Pictures/capture-pro").path
        projectsFolderPath = (UserDefaults.standard.string(forKey: "projectsFolderPath")) ?? home.appendingPathComponent("Movies/capture-pro").path
        copyAfterCapture = UserDefaults.standard.object(forKey: "copyAfterCapture") as? Bool ?? false
        showQuickOverlay = UserDefaults.standard.object(forKey: "showQuickOverlay") as? Bool ?? true
        overlayDuration = UserDefaults.standard.object(forKey: "overlayDuration") as? Double ?? 8
        playSounds = UserDefaults.standard.object(forKey: "playSounds") as? Bool ?? true
        imageFormat = UserDefaults.standard.string(forKey: "imageFormat") ?? "png"
        windowShadow = UserDefaults.standard.object(forKey: "windowShadow") as? Bool ?? true
        hideDesktopIcons = UserDefaults.standard.object(forKey: "hideDesktopIcons") as? Bool ?? false
        rememberLastArea = UserDefaults.standard.object(forKey: "rememberLastArea") as? Bool ?? true
        timerSeconds = UserDefaults.standard.object(forKey: "timerSeconds") as? Int ?? 5
        ocrKeepLineBreaks = UserDefaults.standard.object(forKey: "ocrKeepLineBreaks") as? Bool ?? true
        recFPS = UserDefaults.standard.object(forKey: "recFPS") as? Int ?? 30
        recCountdown = UserDefaults.standard.object(forKey: "recCountdown") as? Int ?? 3
        recShowCursor = UserDefaults.standard.object(forKey: "recShowCursor") as? Bool ?? true
        recHighlightClicks = UserDefaults.standard.object(forKey: "recHighlightClicks") as? Bool ?? true
        recSystemAudio = UserDefaults.standard.object(forKey: "recSystemAudio") as? Bool ?? false
        recMic = UserDefaults.standard.object(forKey: "recMic") as? Bool ?? true
        recCamera = UserDefaults.standard.object(forKey: "recCamera") as? Bool ?? true
        micDeviceID = UserDefaults.standard.string(forKey: "micDeviceID") ?? ""
        cameraDeviceID = UserDefaults.standard.string(forKey: "cameraDeviceID") ?? ""
        recShowKeys = UserDefaults.standard.object(forKey: "recShowKeys") as? Bool ?? false
        recShowFrame = UserDefaults.standard.object(forKey: "recShowFrame") as? Bool ?? true
        recDimOutside = UserDefaults.standard.object(forKey: "recDimOutside") as? Bool ?? false
        recDoNotDisturb = UserDefaults.standard.object(forKey: "recDoNotDisturb") as? Bool ?? false
        dndShortcutOn = UserDefaults.standard.string(forKey: "dndShortcutOn") ?? "Activer Ne pas déranger"
        dndShortcutOff = UserDefaults.standard.string(forKey: "dndShortcutOff") ?? "Désactiver Ne pas déranger"
        openEditorAfterRecording = UserDefaults.standard.object(forKey: "openEditorAfterRecording") as? Bool ?? false
        recMaxHeight = UserDefaults.standard.object(forKey: "recMaxHeight") as? Int ?? 0
        recSetupAlways = UserDefaults.standard.object(forKey: "recSetupAlways") as? Bool ?? true
        recStyle = (UserDefaults.standard.data(forKey: "recStyle")).flatMap { try? JSONDecoder().decode(Style.self, from: $0) } ?? Style()
        gifFPS = UserDefaults.standard.object(forKey: "gifFPS") as? Int ?? 12
        gifMaxWidth = UserDefaults.standard.object(forKey: "gifMaxWidth") as? Int ?? 800
        gifQuality = UserDefaults.standard.object(forKey: "gifQuality") as? Double ?? 0.8
        colorHistory = UserDefaults.standard.stringArray(forKey: "colorHistory") ?? []
    }

    var saveFolder: URL {
        let u = URL(fileURLWithPath: saveFolderPath)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Dossier des projets vidéo (enregistrements bruts + réglages de style), au choix dans les réglages.
    var projectsFolder: URL {
        let u = URL(fileURLWithPath: projectsFolderPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func pushColorHistory(_ hex: String) {
        var h = colorHistory.filter { $0.lowercased() != hex.lowercased() }
        h.insert(hex, at: 0)
        colorHistory = Array(h.prefix(12))
    }
}

enum Fmt {
    static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'à' HH.mm.ss"
        f.locale = Locale(identifier: "fr_FR")
        return f.string(from: Date())
    }
    static func duration(_ s: Double) -> String {
        let t = Int(max(0, s).rounded())
        return String(format: "%02d:%02d", t / 60, t % 60)
    }
}
