import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var mods: UInt32          // masque Carbon (cmdKey, shiftKey, optionKey, controlKey)

    /// Raccourci supprimé : aucune combinaison enregistrée.
    static let none = Shortcut(keyCode: 0, mods: 0)
    var isNone: Bool { mods == 0 }

    var display: String {
        if isNone { return "Aucun" }
        var s = ""
        if mods & UInt32(controlKey) != 0 { s += "⌃" }
        if mods & UInt32(optionKey) != 0 { s += "⌥" }
        if mods & UInt32(shiftKey) != 0 { s += "⇧" }
        if mods & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Shortcut.keyName(keyCode)
    }

    static func carbonMods(_ f: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        if f.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }

    static let names: [UInt32: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K", 37: "L", 46: "M", 45: "N",
        31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
        49: "Espace", 36: "↩", 48: "⇥", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        27: "-", 24: "=", 33: "[", 30: "]", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 42: "\\", 50: "`",
    ]
    static func keyName(_ k: UInt32) -> String { names[k] ?? "?" }
}

enum HotkeyAction: String, CaseIterable, Codable {
    case area, window, fullscreen, ocr, scrolling, repeatArea, timer, recordArea, recordScreen, gif, history, pause, recordWindow

    var title: String {
        switch self {
        case .area: return "Capturer une zone"
        case .window: return "Capturer une fenêtre"
        case .fullscreen: return "Capturer l'écran entier"
        case .ocr: return "Copier le texte d'une zone (OCR)"
        case .scrolling: return "Capture défilante (manuelle)"
        case .repeatArea: return "Recapturer la dernière zone"
        case .timer: return "Capture avec minuteur"
        case .recordArea: return "Enregistrer une zone (vidéo)"
        case .recordScreen: return "Enregistrer l'écran (vidéo)"
        case .recordWindow: return "Enregistrer une fenêtre (vidéo)"
        case .gif: return "Enregistrer un GIF"
        case .history: return "Ouvrir l'historique"
        case .pause: return "Pause / reprendre l'enregistrement"
        }
    }

    var defaultShortcut: Shortcut {
        let cs = UInt32(controlKey | shiftKey)
        switch self {
        case .area: return Shortcut(keyCode: 21, mods: cs)           // ⌃⇧4
        case .fullscreen: return Shortcut(keyCode: 20, mods: cs)     // ⌃⇧3
        case .window: return Shortcut(keyCode: 23, mods: cs)         // ⌃⇧5
        case .ocr: return Shortcut(keyCode: 22, mods: cs)            // ⌃⇧6
        case .scrolling: return Shortcut(keyCode: 26, mods: cs)      // ⌃⇧7
        case .recordArea: return Shortcut(keyCode: 28, mods: cs)     // ⌃⇧8
        case .gif: return Shortcut(keyCode: 25, mods: cs)            // ⌃⇧9
        case .recordScreen: return Shortcut(keyCode: 29, mods: cs)   // ⌃⇧0
        case .history: return Shortcut(keyCode: 4, mods: cs)         // ⌃⇧H
        case .repeatArea: return Shortcut(keyCode: 15, mods: cs)     // ⌃⇧R
        case .timer: return Shortcut(keyCode: 17, mods: cs)          // ⌃⇧T
        case .pause: return Shortcut(keyCode: 35, mods: cs)          // ⌃⇧P
        case .recordWindow: return Shortcut(keyCode: 13, mods: cs)   // ⌃⇧W
        }
    }
}

/// Raccourcis clavier globaux (fonctionnent sans autorisation d'accessibilité).
final class HotkeyManager {
    static let shared = HotkeyManager()
    private var refs: [HotkeyAction: EventHotKeyRef] = [:]
    private var installed = false
    var onFire: ((HotkeyAction) -> Void)?

    func shortcut(for a: HotkeyAction) -> Shortcut {
        if let d = UserDefaults.standard.data(forKey: "hk.\(a.rawValue)"), let s = try? JSONDecoder().decode(Shortcut.self, from: d) { return s }
        return a.defaultShortcut
    }

    func set(_ s: Shortcut, for a: HotkeyAction) {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: "hk.\(a.rawValue)") }
        registerAll()
    }

    func reset() {
        for a in HotkeyAction.allCases { UserDefaults.standard.removeObject(forKey: "hk.\(a.rawValue)") }
        registerAll()
    }

    func registerAll() {
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let all = HotkeyAction.allCases
                if Int(hk.id) < all.count {
                    let a = all[Int(hk.id)]
                    SelectionController.requestedAt = CFAbsoluteTimeGetCurrent()
                    DispatchQueue.main.async { HotkeyManager.shared.onFire?(a) }
                }
                return noErr
            }, 1, &spec, nil, nil)
            installed = true
        }
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs = [:]
        for (i, a) in HotkeyAction.allCases.enumerated() {
            let s = shortcut(for: a)
            if s.isNone { continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x43505254), id: UInt32(i))     // 'CPRT'
            let st = RegisterEventHotKey(s.keyCode, s.mods, id, GetApplicationEventTarget(), 0, &ref)
            if st == noErr, let r = ref { refs[a] = r } else { log("raccourci \(a.rawValue) non enregistré (\(st))") }
        }
    }
}
