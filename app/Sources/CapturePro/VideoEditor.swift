import AppKit
import AVFoundation
import SwiftUI

/// Vue qui affiche l'AVPlayer.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> PlayerNSView { PlayerNSView(player: player) }
    func updateNSView(_ nsView: PlayerNSView, context: Context) {}
}

final class PlayerNSView: NSView {
    private let layerView: AVPlayerLayer
    init(player: AVPlayer) {
        layerView = AVPlayerLayer(player: player)
        super.init(frame: .zero)
        wantsLayer = true
        layerView.videoGravity = .resizeAspect
        layer?.addSublayer(layerView)
        layer?.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); layerView.frame = bounds }
}

struct VideoEditorView: View {
    @ObservedObject var m: VideoEditorModel
    @State private var selecting = false
    @State private var dragStartBubble: CGPoint?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                preview
                transport
                TimelineBar(m: m, selecting: $selecting)
                trimBar
            }
            .padding(14)
            Divider()
            inspector.frame(width: 330)
        }
        .frame(minWidth: 1100, minHeight: 700)
        .overlay { if m.exporting { exportOverlay } }
    }

    // MARK: Aperçu

    private var aspect: CGFloat { m.style.canvasSize.width / m.style.canvasSize.height }

    private var preview: some View {
        GeometryReader { geo in
            let fit = CGRect(origin: .zero, size: geo.size).aspectFit(CGSize(width: aspect * 100, height: 100))
            ZStack {
                Color(white: 0.1)
                PlayerLayerView(player: m.player)
                    .frame(width: fit.width, height: fit.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(dragSurface(fit: fit))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    /// Glisser sur l'aperçu déplace la bulle de la caméra.
    private func dragSurface(fit: CGRect) -> some View {
        Color.clear.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { v in
                guard m.style.layout == .bubble, m.style.avatarSource != .none else { return }
                if dragStartBubble == nil {
                    let cx = m.style.bubbleX * fit.width, cy = m.style.bubbleY * fit.height
                    let r = m.style.bubbleSize * min(fit.width, fit.height) / 2 * 1.4
                    guard hypot(v.startLocation.x - cx, v.startLocation.y - cy) < r else { return }
                    dragStartBubble = CGPoint(x: m.style.bubbleX, y: m.style.bubbleY)
                }
                if let s = dragStartBubble {
                    m.style.bubbleTrack = []      // un placement à la main remplace les déplacements enregistrés
                    m.style.bubbleX = max(0.05, min(0.95, s.x + v.translation.width / fit.width))
                    m.style.bubbleY = max(0.05, min(0.95, s.y + v.translation.height / fit.height))
                }
            }.onEnded { _ in dragStartBubble = nil })
    }

    private var transport: some View {
        HStack(spacing: 12) {
            Button { m.togglePlay() } label: { Image(systemName: m.isPlaying ? "pause.fill" : "play.fill").frame(width: 28) }
                .keyboardShortcut(.space, modifiers: [])
                .buttonStyle(.borderedProminent)
            Text("\(Fmt.duration(m.sourceTime)) / \(Fmt.duration(m.sourceDuration))")
                .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            Spacer()
            Text("Durée finale : \(Fmt.duration(m.compDuration))").font(.caption).foregroundStyle(.secondary)
            Button { m.refreshFrame() } label: { Image(systemName: "arrow.clockwise") }.help("Rafraîchir l'aperçu")
        }
    }

    private var trimBar: some View {
        HStack(spacing: 8) {
            Picker("", selection: $selecting) {
                Text("Lecture").tag(false)
                Text("Sélection").tag(true)
            }.pickerStyle(.segmented).frame(width: 170).labelsHidden()
            Button("Début ici") { m.trimStartHere() }.help("Rogner le début à la position actuelle")
            Button("Fin ici") { m.trimEndHere() }.help("Rogner la fin à la position actuelle")
            Button("Supprimer la sélection") { m.cutSelection() }
                .disabled(m.selStart == nil || m.selEnd == nil)
                .help("En mode Sélection, glisse sur la ligne de temps puis supprime le passage")
            Spacer()
            if m.style.trimStart > 0 || m.style.trimEnd > 0 { Button("Réinitialiser le rognage") { m.resetTrim() } }
        }
        .controlSize(.small)
    }

    private var exportOverlay: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(spacing: 12) {
                Text("Export en cours…").font(.headline)
                ProgressView(value: m.exportProgress).frame(width: 260)
                Text("\(Int(m.exportProgress * 100)) %").font(.caption).foregroundStyle(.secondary)
            }
            .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    // MARK: Inspecteur

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("Format et mise en page") {
                    Picker("Format", selection: $m.style.aspect) {
                        ForEach(AspectKind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented)
                    Picker("Mise en page", selection: $m.style.layout) {
                        ForEach(LayoutKind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                section("Fond") {
                    Picker("", selection: $m.style.bgKind) {
                        Text("Couleur").tag(BgKind.color); Text("Dégradé").tag(BgKind.gradient); Text("Image").tag(BgKind.image)
                    }.pickerStyle(.segmented).labelsHidden()
                    backgroundControls
                }
                section("Écran") {
                    slider("Marge", $m.style.padding, 0...0.3)
                    slider("Arrondi", $m.style.cornerRadius, 0...0.08)
                    slider("Ombre", $m.style.shadow, 0...1)
                }
                section("Avatar") {
                    Picker("", selection: $m.style.avatarSource) {
                        Text("Caméra").tag(AvatarSource.camera); Text("Image").tag(AvatarSource.image); Text("Aucun").tag(AvatarSource.none)
                    }.pickerStyle(.segmented).labelsHidden()
                    if m.style.avatarSource == .image {
                        HStack {
                            Button("Choisir une image…") { m.pickImage { m.style.avatarImagePath = $0 } }
                            if let p = m.style.avatarImagePath { Text(URL(fileURLWithPath: p).lastPathComponent).font(.caption).lineLimit(1).foregroundStyle(.secondary) }
                        }
                    }
                    if m.style.avatarSource == .camera && !m.project.hasCamera {
                        Text("Cette vidéo n'a pas de piste caméra.").font(.caption).foregroundStyle(.orange)
                    }
                    if m.style.avatarSource != .none {
                        Picker("Forme", selection: $m.style.shape) {
                            ForEach(AvatarShape.allCases, id: \.self) { Text($0.label).tag($0) }
                        }.pickerStyle(.segmented)
                        if !m.style.bubbleTrack.isEmpty {
                            Text("Les déplacements faits pendant l'enregistrement sont appliqués.").font(.caption).foregroundStyle(.secondary)
                            Button("Position fixe (ignorer les déplacements)") { m.style.bubbleTrack = [] }
                        }
                        slider("Taille", $m.style.bubbleSize, 0.1...0.6)
                        slider("Position horizontale", $m.style.bubbleX, 0...1)
                        slider("Position verticale", $m.style.bubbleY, 0...1)
                        slider("Bordure", $m.style.borderWidth, 0...0.03)
                        colorRow("Couleur de bordure", hex: $m.style.borderColor)
                        slider("Ombre", $m.style.avatarShadow, 0...1)
                        Toggle("Miroir", isOn: $m.style.mirror)
                        Text("Astuce : glisse la bulle directement sur l'aperçu.").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if m.style.avatarSource == .camera && m.project.hasCamera {
                    section("Image de la caméra") {
                        Picker("Préréglage", selection: Binding(get: { CamPreset?.none }, set: { if let p = $0 { m.style.applyCamPreset(p) } })) {
                            Text("Choisir…").tag(CamPreset?.none)
                            ForEach(CamPreset.allCases, id: \.self) { Text($0.label).tag(CamPreset?.some($0)) }
                        }
                        slider("Luminosité", $m.style.camBrightness, -1...1)
                        slider("Contraste", $m.style.camContrast, 0.5...1.5)
                        slider("Saturation", $m.style.camSaturation, 0...2)
                        slider("Chaleur", $m.style.camWarmth, -1...1)
                        slider("Netteté", $m.style.camSharpness, 0...1)
                        slider("Ombres", $m.style.camShadows, -1...1)
                        slider("Hautes lumières", $m.style.camHighlights, 0...1)
                        slider("Vignettage", $m.style.camVignette, 0...1)
                        slider("Zoom", $m.style.camZoom, 1...2)
                        if m.style.hasCamAdjustments {
                            Button("Réinitialiser l'image") { m.style.resetCamAdjustments() }
                        }
                    }
                    section("Derrière la caméra") {
                        Picker("", selection: $m.style.camBackground) {
                            ForEach(CamBackground.allCases, id: \.self) { Text($0.label).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                        switch m.style.camBackground {
                        case .blur: slider("Intensité du flou", $m.style.camBlur, 0...1)
                        case .color: colorRow("Couleur", hex: $m.style.camBgColor)
                        case .image:
                            HStack {
                                Button("Choisir une image…") { m.pickImage { m.style.camBgImagePath = $0 } }
                                if let p = m.style.camBgImagePath { Text(URL(fileURLWithPath: p).lastPathComponent).font(.caption).lineLimit(1).foregroundStyle(.secondary) }
                            }
                        case .none: EmptyView()
                        }
                        if m.style.camBackground != .none {
                            slider("Douceur du contour", $m.style.camEdgeSoft, 0...1)
                            Text("Détourage de la personne, un peu plus lent à l'export.").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                section("Effets") {
                    Toggle("Surligner les clics", isOn: $m.style.highlightClicks)
                    Toggle("Zoom automatique sur les clics", isOn: $m.style.autoZoom)
                    if m.style.autoZoom { slider("Niveau de zoom", $m.style.zoomLevel, 1.2...3) }
                }
                if m.project.micURL != nil || m.project.systemURL != nil {
                    section("Audio") {
                        if m.project.micURL != nil { slider("Micro", $m.style.micVolume, 0...2) }
                        if m.project.systemURL != nil { slider("Son du Mac", $m.style.systemVolume, 0...2) }
                    }
                }
                if !m.style.cuts.isEmpty {
                    section("Passages supprimés") {
                        ForEach(m.style.cuts) { c in
                            HStack {
                                Text("\(Fmt.duration(c.start)) → \(Fmt.duration(c.end))").font(.system(.caption, design: .monospaced))
                                Spacer()
                                Button("Restaurer") { m.removeCut(c.id) }.controlSize(.small)
                            }
                        }
                    }
                }
                Button { startExport() } label: { Label("Exporter la vidéo…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(m.exporting)
                Button("Afficher le dossier du projet") { NSWorkspace.shared.activateFileViewerSelecting([m.project.folder]) }
                    .controlSize(.small)
            }
            .padding(16)
        }
    }

    @ViewBuilder private var backgroundControls: some View {
        switch m.style.bgKind {
        case .color:
            colorRow("Couleur", hex: $m.style.bgColor)
            history { m.style.bgColor = $0 }
            swatches(["#5B3DF5", "#0F172A", "#111827", "#F8FAFC", "#10B981", "#F59E0B", "#EF4444", "#0EA5E9"]) { m.style.bgColor = $0 }
        case .gradient:
            colorRow("Couleur A", hex: $m.style.gradA)
            colorRow("Couleur B", hex: $m.style.gradB)
            slider("Angle", $m.style.gradAngle, 0...360)
            HStack(spacing: 6) {
                ForEach(AnnotationEditorView.presets, id: \.0) { p in
                    RoundedRectangle(cornerRadius: 5)
                        .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: p.0)), Color(nsColor: NSColor(hex: p.1))], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 34, height: 24)
                        .onTapGesture { m.style.gradA = p.0; m.style.gradB = p.1 }
                }
            }
        case .image:
            HStack {
                Button("Choisir une image…") { m.pickImage { m.style.bgImagePath = $0 } }
                if let p = m.style.bgImagePath { Text(URL(fileURLWithPath: p).lastPathComponent).font(.caption).lineLimit(1).foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: Composants

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func slider(_ label: String, _ v: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).font(.caption).frame(width: 110, alignment: .leading)
            Slider(value: v, in: range)
        }
    }

    private func colorRow(_ label: String, hex: Binding<String>) -> some View {
        HStack {
            Text(label).font(.caption).frame(width: 110, alignment: .leading)
            ColorPicker("", selection: Binding(get: { Color(nsColor: NSColor(hex: hex.wrappedValue)) },
                                               set: { let h = NSColor($0).hexString; hex.wrappedValue = h; m.remember(color: h) }),
                        supportsOpacity: false).labelsHidden()
            TextField("#RRGGBB", text: Binding(get: { hex.wrappedValue }, set: { v in
                if v.count >= 4 { hex.wrappedValue = v.hasPrefix("#") ? v : "#" + v }
            })).textFieldStyle(.roundedBorder).frame(width: 90)
        }
    }

    private func swatches(_ list: [String], _ pick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 6) {
            ForEach(list, id: \.self) { h in
                Circle().fill(Color(nsColor: NSColor(hex: h))).frame(width: 20, height: 20)
                    .overlay(Circle().stroke(Color.primary.opacity(0.25))).onTapGesture { pick(h) }
            }
        }
    }

    @ViewBuilder private func history(_ pick: @escaping (String) -> Void) -> some View {
        let h = AppSettings.shared.colorHistory
        if !h.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Récentes").font(.caption2).foregroundStyle(.secondary)
                swatches(Array(h.prefix(8)), pick)
            }
        }
    }

    private func startExport() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.mpeg4Movie]
        p.nameFieldStringValue = "\(m.project.meta.name).mp4"
        p.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        p.begin { r in
            guard r == .OK, let u = p.url else { return }
            m.saveNow()
            m.export(to: u)
        }
    }
}

/// Ligne de temps : position, zones supprimées, rognage, sélection.
struct TimelineBar: View {
    @ObservedObject var m: VideoEditorModel
    @Binding var selecting: Bool

    var body: some View {
        GeometryReader { geo in
            let W = geo.size.width
            let total = max(0.1, m.sourceDuration)
            let x: (Double) -> CGFloat = { CGFloat($0 / total) * W }
            let t: (CGFloat) -> Double = { Double(max(0, min(W, $0)) / W) * total }
            let tStart = m.style.trimStart
            let tEnd = m.style.trimEnd > 0 ? m.style.trimEnd : total
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.1))
                // zone conservée
                RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.35))
                    .frame(width: max(2, x(tEnd) - x(tStart))).offset(x: x(tStart))
                // passages supprimés
                ForEach(m.style.cuts) { c in
                    Rectangle().fill(Color.red.opacity(0.55)).frame(width: max(2, x(c.end) - x(c.start))).offset(x: x(c.start))
                }
                // sélection en cours
                if let a = m.selStart, let b = m.selEnd {
                    Rectangle().fill(Color.orange.opacity(0.5)).frame(width: abs(x(b) - x(a))).offset(x: min(x(a), x(b)))
                }
                // tête de lecture
                Rectangle().fill(Color.white).frame(width: 2, height: 34).offset(x: x(m.sourceTime) - 1)
                    .shadow(radius: 1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if selecting {
                        m.selStart = t(v.startLocation.x); m.selEnd = t(v.location.x)
                    } else { m.seek(sourceSeconds: t(v.location.x)) }
                })
        }
        .frame(height: 34)
    }
}

final class VideoEditorWindow: NSObject, NSWindowDelegate {
    private static var open: [VideoEditorWindow] = []
    private var window: NSWindow!
    private let model: VideoEditorModel

    static func show(project: Project) {
        if let w = open.first(where: { $0.model.project.folder == project.folder }) {
            w.window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return
        }
        let w = VideoEditorWindow(project: project)
        open.append(w)
        w.present()
    }

    private init(project: Project) { model = VideoEditorModel(project: project) }

    private func present() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        win.title = model.project.meta.name
        win.contentView = NSHostingView(rootView: VideoEditorView(m: model))
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.player.pause()
        model.saveNow()
        VideoEditorWindow.open.removeAll { $0 === self }
    }
}
