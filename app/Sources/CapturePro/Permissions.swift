import AppKit
import AVFoundation
import SwiftUI
import ApplicationServices

enum Permissions {
    /// Les contrôles TCC passent par un service système : une quinzaine de millisecondes chacun.
    /// Trop lent pour le chemin d'un raccourci, donc gardés en cache et rafraîchis en arrière-plan.
    private static var cache: [String: Bool] = [:]

    private static func cached(_ key: String, _ probe: @escaping () -> Bool) -> Bool {
        if let v = cache[key] { return v }
        let v = probe()
        cache[key] = v
        return v
    }

    /// Relit toutes les autorisations hors du chemin critique (démarrage, retour au premier plan, fin de capture).
    static func refreshCache() {
        DispatchQueue.global(qos: .utility).async {
            let screen = CGPreflightScreenCaptureAccess()
            let input = CGPreflightListenEventAccess()
            let ax = AXIsProcessTrusted()
            DispatchQueue.main.async {
                cache["screen"] = screen; cache["input"] = input; cache["ax"] = ax
            }
        }
    }

    static var screenRecording: Bool { cached("screen") { CGPreflightScreenCaptureAccess() } }
    static func requestScreen() { _ = CGRequestScreenCaptureAccess(); refreshCache() }
    static var accessibility: Bool { cached("ax") { AXIsProcessTrusted() } }
    static func requestAccessibility() {
        let opts = ["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        refreshCache()
    }
    static var inputMonitoring: Bool { cached("input") { CGPreflightListenEventAccess() } }
    static func requestInputMonitoring() { _ = CGRequestListenEventAccess(); refreshCache() }

    static func status(_ type: AVMediaType) -> AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: type) }

    /// Demande l'accès si besoin, retourne true si accordé.
    static func ensure(_ type: AVMediaType) async -> Bool {
        switch status(type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)
        default: return false
        }
    }

    enum Pane: String {
        case screen = "Privacy_ScreenCapture", camera = "Privacy_Camera", mic = "Privacy_Microphone"
        case accessibility = "Privacy_Accessibility", input = "Privacy_ListenEvent"
    }
    static func openSettings(_ p: Pane) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p.rawValue)") { NSWorkspace.shared.open(u) }
    }
}

struct PermissionRow: Identifiable {
    let id: String
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void
}

final class PermissionsModel: ObservableObject {
    @Published var rows: [PermissionRow] = []
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    deinit { timer?.invalidate() }

    func refresh() {
        Permissions.refreshCache()
        rows = [
            PermissionRow(id: "screen", title: "Enregistrement de l'écran",
                          detail: "Pour capturer l'écran et filmer. Après l'avoir activé, relance capture-pro.",
                          granted: Permissions.screenRecording) { Permissions.requestScreen(); Permissions.openSettings(.screen) },
            PermissionRow(id: "camera", title: "Caméra", detail: "Pour ton avatar dans les vidéos.",
                          granted: Permissions.status(.video) == .authorized) {
                if Permissions.status(.video) == .notDetermined { Task { _ = await Permissions.ensure(.video) } }
                else { Permissions.openSettings(.camera) }
            },
            PermissionRow(id: "mic", title: "Microphone", detail: "Pour ta voix pendant les démos.",
                          granted: Permissions.status(.audio) == .authorized) {
                if Permissions.status(.audio) == .notDetermined { Task { _ = await Permissions.ensure(.audio) } }
                else { Permissions.openSettings(.mic) }
            },
            PermissionRow(id: "ax", title: "Accessibilité", detail: "Pour la capture défilante automatique (faire défiler à ta place).",
                          granted: Permissions.accessibility) { Permissions.requestAccessibility(); Permissions.openSettings(.accessibility) },
            PermissionRow(id: "input", title: "Surveillance du clavier", detail: "Pour afficher les touches pressées dans la vidéo.",
                          granted: Permissions.inputMonitoring) { Permissions.requestInputMonitoring(); Permissions.openSettings(.input) },
        ]
    }
}

struct OnboardingView: View {
    @StateObject private var model = PermissionsModel()
    var onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Bienvenue dans capture-pro").font(.title2.bold())
                Text("macOS demande ton accord pour chaque accès. Active ceux dont tu as besoin, tu peux y revenir à tout moment.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 10) {
                ForEach(model.rows) { r in
                    HStack(spacing: 12) {
                        Image(systemName: r.granted ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(r.granted ? .green : .secondary).font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title).font(.headline)
                            Text(r.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if !r.granted { Button("Autoriser", action: r.action) }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
                }
            }
            HStack {
                Text("L'écran et la caméra suffisent pour commencer.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Terminé") { onDone() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 560)
    }
}

enum OnboardingWindow {
    private static var window: NSWindow?
    static func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Autorisations"
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: OnboardingView {
            AppSettings.shared.onboardingDone = true
            window?.close()
        })
        win.center()
        window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { _ in window = nil }
    }
}
