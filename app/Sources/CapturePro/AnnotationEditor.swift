import AppKit
import SwiftUI

struct EditorActions {
    var copy: () -> Void
    var save: () -> Void
    var saveAs: () -> Void
    var pin: () -> Void
    var close: () -> Void
}

struct AnnotationEditorView: View {
    @ObservedObject var doc: AnnotationDoc
    let actions: EditorActions
    @State private var showBg = false
    @State private var toast: String?

    private let swatches = ["#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#0A84FF", "#AF52DE", "#FFFFFF", "#000000"]

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            CanvasRepresentable(doc: doc)
                .overlay(alignment: .bottom) {
                    if let t = toast {
                        Text(t).font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.black.opacity(0.75), in: Capsule()).foregroundStyle(.white).padding(.bottom, 16)
                            .transition(.opacity)
                    }
                }
            Divider()
            bottomBar
        }
        .frame(minWidth: 820, minHeight: 520)
    }

    private func flash(_ s: String) {
        withAnimation { toast = s }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { withAnimation { toast = nil } }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            ForEach(ToolKind.allCases, id: \.self) { t in
                Button { doc.tool = t } label: {
                    Image(systemName: t.symbol).font(.system(size: 13, weight: .medium)).frame(width: 30, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7).fill(doc.tool == t ? Color.white.opacity(0.2) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(t.label)
            }
            Divider().frame(height: 22)
            ForEach(swatches, id: \.self) { h in
                Circle().fill(Color(nsColor: NSColor(hex: h))).frame(width: 18, height: 18)
                    .overlay(Circle().stroke(Color.primary.opacity(doc.color.hexString == h ? 0.9 : 0.25), lineWidth: doc.color.hexString == h ? 2 : 1))
                    .onTapGesture { applyColor(NSColor(hex: h)) }
            }
            ColorPicker("", selection: Binding(get: { Color(nsColor: doc.color) },
                                               set: { applyColor(NSColor($0)) }), supportsOpacity: false)
                .labelsHidden().frame(width: 30)
            Divider().frame(height: 22)
            Image(systemName: "lineweight").foregroundStyle(.secondary)
            Slider(value: Binding(get: { Double(doc.lineWidth) }, set: { setWidth(CGFloat($0)) }), in: 2...16).frame(width: 80)
            if doc.tool == .text {
                Stepper("\(Int(doc.fontSize)) pt", value: Binding(get: { Double(doc.fontSize) }, set: { setFont(CGFloat($0)) }), in: 12...120, step: 4)
                    .fixedSize()
            }
            if doc.tool == .rect || doc.tool == .ellipse {
                Toggle("Rempli", isOn: $doc.filledShapes).toggleStyle(.checkbox)
            }
            Spacer()
            Button { doc.undo.undo() } label: { Image(systemName: "arrow.uturn.backward") }.help("Annuler")
            Button { doc.undo.redo() } label: { Image(systemName: "arrow.uturn.forward") }.help("Rétablir")
            Button { showBg.toggle() } label: { Label("Fond", systemImage: "rectangle.inset.filled") }
                .tint(doc.bg.enabled ? .accentColor : nil)
                .popover(isPresented: $showBg) { backgroundPanel }
            if doc.crop != nil {
                Button("Réinitialiser le recadrage") { doc.mutate { doc.crop = nil } }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(white: 0.16))
    }

    private func applyColor(_ c: NSColor) {
        doc.color = c
        if let id = doc.selectedID, let i = doc.annotations.firstIndex(where: { $0.id == id }) {
            doc.mutate { doc.annotations[i].color = c }
        }
    }
    private func setWidth(_ w: CGFloat) {
        doc.lineWidth = w
        if let id = doc.selectedID, let i = doc.annotations.firstIndex(where: { $0.id == id }) { doc.annotations[i].lineWidth = w }
    }
    private func setFont(_ f: CGFloat) {
        doc.fontSize = f
        if let id = doc.selectedID, let i = doc.annotations.firstIndex(where: { $0.id == id }), doc.annotations[i].kind == .text {
            doc.annotations[i].fontSize = f
        }
    }

    private var backgroundPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Ajouter un fond autour de l'image", isOn: $doc.bg.enabled).toggleStyle(.switch)
            if doc.bg.enabled {
                Picker("", selection: $doc.bg.kind) {
                    Text("Dégradé").tag(ShotBgKind.gradient)
                    Text("Couleur").tag(ShotBgKind.color)
                }.pickerStyle(.segmented).labelsHidden()
                if doc.bg.kind == .color {
                    ColorPicker("Couleur", selection: Binding(get: { Color(nsColor: doc.bg.color) }, set: { doc.bg.color = NSColor($0) }))
                    HStack {
                        TextField("#RRGGBB", text: Binding(get: { doc.bg.color.hexString }, set: { doc.bg.color = NSColor(hex: $0) }))
                            .textFieldStyle(.roundedBorder).frame(width: 100)
                    }
                } else {
                    HStack {
                        ColorPicker("A", selection: Binding(get: { Color(nsColor: doc.bg.gradA) }, set: { doc.bg.gradA = NSColor($0) }))
                        ColorPicker("B", selection: Binding(get: { Color(nsColor: doc.bg.gradB) }, set: { doc.bg.gradB = NSColor($0) }))
                    }
                    HStack { Text("Angle"); Slider(value: Binding(get: { Double(doc.bg.angle) }, set: { doc.bg.angle = CGFloat($0) }), in: 0...360) }
                    HStack(spacing: 6) {
                        ForEach(Self.presets, id: \.0) { p in
                            RoundedRectangle(cornerRadius: 5)
                                .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: p.0)), Color(nsColor: NSColor(hex: p.1))], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 28, height: 20)
                                .onTapGesture { doc.bg.gradA = NSColor(hex: p.0); doc.bg.gradB = NSColor(hex: p.1) }
                        }
                    }
                }
                HStack { Text("Marge"); Slider(value: Binding(get: { Double(doc.bg.padding) }, set: { doc.bg.padding = CGFloat($0) }), in: 10...200) }
                HStack { Text("Arrondi"); Slider(value: Binding(get: { Double(doc.bg.radius) }, set: { doc.bg.radius = CGFloat($0) }), in: 0...40) }
                Toggle("Ombre", isOn: $doc.bg.shadow).toggleStyle(.checkbox)
            }
        }
        .padding(14).frame(width: 300)
    }

    static let presets: [(String, String)] = [
        ("#6E56FF", "#FF6EC7"), ("#00C6FF", "#0072FF"), ("#F7971E", "#FFD200"),
        ("#11998E", "#38EF7D"), ("#232526", "#414345"), ("#FF5F6D", "#FFC371"),
    ]

    private var bottomBar: some View {
        HStack {
            Text("\(Int(doc.image.size.width)) × \(Int(doc.image.size.height))").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button { actions.pin() } label: { Label("Épingler", systemImage: "pin") }
            Button("Enregistrer sous…") { actions.saveAs() }
            Button("Enregistrer") { actions.save() }
            Button("Copier") { actions.copy(); flash("Copié dans le presse-papiers") }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color(white: 0.16))
    }
}

/// Fenêtre d'édition d'une capture.
final class AnnotationWindowController: NSObject, NSWindowDelegate {
    private static var open: [AnnotationWindowController] = []
    let doc: AnnotationDoc
    private var window: NSWindow!
    /// Aperçu à l'origine de l'édition : il laisse sa place à l'image modifiée.
    private weak var originOverlay: QuickOverlay?

    /// `origin` : l'aperçu d'où vient l'édition, remplacé par l'image modifiée à l'enregistrement.
    @discardableResult
    static func show(image: NSImage, sourceURL: URL? = nil, origin: QuickOverlay? = nil) -> AnnotationWindowController? {
        let c = AnnotationWindowController(doc: AnnotationDoc(image: image, sourceURL: sourceURL))
        c.originOverlay = origin
        open.append(c)
        c.present()
        return c
    }

    /// Chemin du fichier connu après coup (écriture en arrière-plan).
    func setSourceURL(_ u: URL?) { if let u = u { doc.sourceURL = u } }

    private init(doc: AnnotationDoc) { self.doc = doc }

    private func present() {
        let actions = EditorActions(
            copy: { [weak self] in guard let s = self else { return }; CaptureStore.copyToPasteboard(s.doc.renderFinal()) },
            save: { [weak self] in self?.saveEdits() },
            saveAs: { [weak self] in self?.saveAs() },
            pin: { [weak self] in guard let s = self else { return }; PinWindow.pin(s.doc.renderFinal()) },
            close: { [weak self] in self?.window.close() })
        let view = AnnotationEditorView(doc: doc, actions: actions)
        let size = doc.image.size
        let screen = NSScreen.underMouse.visibleFrame
        let w = min(max(900, size.width + 80), screen.width * 0.9)
        let h = min(max(600, size.height + 170), screen.height * 0.9)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        win.title = "Annoter la capture"
        win.appearance = NSAppearance(named: .darkAqua)
        win.titlebarAppearsTransparent = true
        win.backgroundColor = NSColor(white: 0.12, alpha: 1)
        win.contentView = NSHostingView(rootView: view)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    /// Enregistre l'image modifiée (par-dessus le fichier de la capture quand il existe) et
    /// la remet à l'écran sous forme d'aperçu : copiable, épinglable, glissable vers une app.
    func saveEdits() {
        let img = doc.renderFinal()
        let target = doc.sourceURL
        originOverlay?.dismiss()
        // le chemin est déjà connu quand on réécrit la capture : l'aperçu est glissable tout de suite
        let overlay = QuickOverlay.show(image: img, fileURL: target, awaitingSave: target == nil)
        let done: (URL?) -> Void = { [weak self] url in
            overlay?.setFileURL(url)
            self?.doc.sourceURL = url ?? target
            Toast.show(url == nil ? "Enregistrement impossible" : "Capture modifiée enregistrée")
        }
        if let u = target { CaptureStore.saveAsync(img, to: u, completion: done) }
        else { CaptureStore.saveAsync(img, prefix: "Capture annotée", completion: done) }
        window.close()
    }

    private func saveAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = "Capture \(Fmt.stamp()).png"
        panel.directoryURL = AppSettings.shared.saveFolder
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let url = panel.url, let s = self else { return }
            let img = s.doc.renderFinal()
            let data = url.pathExtension.lowercased() == "jpg" || url.pathExtension.lowercased() == "jpeg" ? img.jpegData() : img.pngData()
            try? data?.write(to: url)
        }
    }

    func windowWillClose(_ notification: Notification) {
        AnnotationWindowController.open.removeAll { $0 === self }
    }
}

/// Image épinglée au-dessus des autres fenêtres.
final class PinWindow: NSObject, NSWindowDelegate {
    private static var pins: [PinWindow] = []
    private var window: NSPanel!

    static func pin(_ image: NSImage) {
        let p = PinWindow()
        pins.append(p)
        p.show(image)
    }

    private func show(_ image: NSImage) {
        let screen = NSScreen.underMouse.visibleFrame
        var size = image.size
        let maxW = screen.width * 0.6, maxH = screen.height * 0.6
        let k = min(1, maxW / size.width, maxH / size.height)
        size = CGSize(width: size.width * k, height: size.height * k)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .resizable, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        let v = PinView(image: image)
        v.frame = NSRect(origin: .zero, size: size)
        v.autoresizingMask = [.width, .height]
        panel.contentView = v
        panel.contentAspectRatio = size
        let c = NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
        panel.setFrameOrigin(c)
        panel.orderFrontRegardless()
        window = panel
    }

    func windowWillClose(_ notification: Notification) { PinWindow.pins.removeAll { $0 === self } }
}

final class PinView: NSView {
    let image: NSImage
    init(image: NSImage) { self.image = image; super.init(frame: .zero); wantsLayer = true; layer?.cornerRadius = 6; layer?.masksToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) { image.draw(in: bounds) }
    override func scrollWheel(with event: NSEvent) {
        // molette : opacité
        guard let w = window else { return }
        w.alphaValue = max(0.2, min(1, w.alphaValue + event.scrollingDeltaY * 0.01))
    }
    override func rightMouseDown(with event: NSEvent) {
        let m = NSMenu()
        m.addItem(withTitle: "Copier", action: #selector(copyImage), keyEquivalent: "").target = self
        m.addItem(withTitle: "Opacité 100 %", action: #selector(opaque), keyEquivalent: "").target = self
        m.addItem(withTitle: "Fermer", action: #selector(closePin), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(m, with: event, for: self)
    }
    @objc func copyImage() { CaptureStore.copyToPasteboard(image) }
    @objc func opaque() { window?.alphaValue = 1 }
    @objc func closePin() { window?.close() }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.close() } else { super.mouseDown(with: event) }
    }
}
