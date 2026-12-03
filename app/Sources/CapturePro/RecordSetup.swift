import AppKit
import SwiftUI
import AVFoundation
import Carbon.HIToolbox

/// Panneau affiché avant un enregistrement : mode, fond, avatar. Les choix sont mémorisés.
struct RecordSetupView: View {
    @ObservedObject var s = AppSettings.shared
    var onDone: (Bool) -> Void

    private static let presets: [(String, String)] = [
        ("#6E56FF", "#FF6EC7"), ("#00C6FB", "#005BEA"), ("#F7971E", "#FFD200"),
        ("#11998E", "#38EF7D"), ("#232526", "#414345"), ("#FF5E62", "#FF9966"),
    ]

    private var subject: Bool { s.recCamera }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: $s.recCamera) {
                Text("Écran seul").tag(false)
                Text("Écran + sujet").tag(true)
            }.pickerStyle(.segmented).labelsHidden()

            HStack(spacing: 16) {
                Toggle("Micro", isOn: $s.recMic)
                Toggle("Son du Mac", isOn: $s.recSystemAudio)
                Toggle("Curseur", isOn: $s.recShowCursor)
                Toggle("Clics", isOn: $s.recHighlightClicks)
            }.toggleStyle(.checkbox)

            preview

            if subject { avatarSection }
            backgroundSection

            Divider()
            HStack {
                Toggle("Afficher la barre d'options avant chaque enregistrement", isOn: $s.recSetupAlways).toggleStyle(.checkbox).font(.caption)
                Spacer()
                Button("OK") { onDone(true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    // Aperçu : fond, écran, sujet
    private var preview: some View {
        let st = s.recStyle
        let ang = st.gradAngle * .pi / 180
        let dx = cos(ang), dy = sin(ang)
        return ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: st.gradA)), Color(nsColor: NSColor(hex: st.gradB))],
                                     startPoint: UnitPoint(x: 0.5 - dx / 2, y: 0.5 + dy / 2),
                                     endPoint: UnitPoint(x: 0.5 + dx / 2, y: 0.5 - dy / 2)))
            RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.1, opacity: 0.85)).padding(18)
            if subject {
                let h = 20 + 60 * st.bubbleSize
                avatarShape(st.shape)
                    .fill(Color.white.opacity(0.9))
                    .overlay(Image(systemName: st.avatarSource == .camera ? "person.fill" : "photo").foregroundStyle(.gray))
                    .frame(width: h * st.shape.ratio, height: h)
                    .position(x: 330, y: 105)
            }
        }
        .frame(height: 150)
    }

    private func avatarShape(_ shape: AvatarShape) -> AnyShape {
        shape == .circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 10))
    }

    private var avatarSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sujet").font(.headline)
            Picker("", selection: $s.recStyle.avatarSource) {
                Text("Ma caméra").tag(AvatarSource.camera)
                Text("Image").tag(AvatarSource.image)
            }.pickerStyle(.segmented).labelsHidden()
            if s.recStyle.avatarSource == .image {
                HStack {
                    Button("Choisir un avatar…") { pickAvatar() }
                    if let p = s.recStyle.avatarImagePath {
                        Text(URL(fileURLWithPath: p).lastPathComponent).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    } else {
                        Text("Aucune image choisie").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            Picker("Forme", selection: $s.recStyle.shape) {
                ForEach(AvatarShape.allCases, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented)
            HStack { Text("Taille"); Slider(value: $s.recStyle.bubbleSize, in: 0.12...0.5) }
            if s.recStyle.avatarSource == .camera { cameraLookSection }
            Text("Pendant l'enregistrement : double clic sur le sujet pour le passer en plein écran, double clic à nouveau pour revenir.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Fond (dégradé)").font(.headline)
            HStack {
                colorWell($s.recStyle.gradA)
                colorWell($s.recStyle.gradB)
                Slider(value: $s.recStyle.gradAngle, in: 0...360)
                Text("\(Int(s.recStyle.gradAngle))°").monospacedDigit().font(.caption).frame(width: 36)
            }
            HStack(spacing: 6) {
                ForEach(Self.presets, id: \.0) { p in
                    RoundedRectangle(cornerRadius: 5)
                        .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: p.0)), Color(nsColor: NSColor(hex: p.1))], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 34, height: 22)
                        .onTapGesture { s.recStyle.gradA = p.0; s.recStyle.gradB = p.1; s.recStyle.bgKind = .gradient }
                }
            }
        }
    }

    private func colorWell(_ hex: Binding<String>) -> some View {
        ColorPicker("", selection: Binding(get: { Color(nsColor: NSColor(hex: hex.wrappedValue)) },
                                           set: { hex.wrappedValue = NSColor($0).hexString; s.recStyle.bgKind = .gradient }),
                    supportsOpacity: false).labelsHidden()
    }

    /// L'image est copiée dans Application Support pour rester disponible d'un enregistrement à l'autre.
    private func pickAvatar() { Self.chooseAvatar {} }

    /// Image de la caméra et fond du sujet, visibles en direct dans la fenêtre du sujet.
    private var cameraLookSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Image de la caméra").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Picker("Préréglage", selection: Binding(get: { CamPreset?.none }, set: { if let p = $0 { s.recStyle.applyCamPreset(p) } })) {
                Text("Choisir…").tag(CamPreset?.none)
                ForEach(CamPreset.allCases, id: \.self) { Text($0.label).tag(CamPreset?.some($0)) }
            }
            camSlider("Luminosité", $s.recStyle.camBrightness, -1...1)
            camSlider("Contraste", $s.recStyle.camContrast, 0.5...1.5)
            camSlider("Saturation", $s.recStyle.camSaturation, 0...2)
            camSlider("Chaleur", $s.recStyle.camWarmth, -1...1)
            camSlider("Netteté", $s.recStyle.camSharpness, 0...1)
            camSlider("Ombres", $s.recStyle.camShadows, -1...1)
            camSlider("Hautes lumières", $s.recStyle.camHighlights, 0...1)
            camSlider("Vignettage", $s.recStyle.camVignette, 0...1)
            camSlider("Zoom", $s.recStyle.camZoom, 1...2)
            if s.recStyle.hasCamAdjustments {
                Button("Réinitialiser l'image") { s.recStyle.resetCamAdjustments() }
            }
            Text("Fond du sujet").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
            Picker("", selection: $s.recStyle.camBackground) {
                ForEach(CamBackground.allCases, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            switch s.recStyle.camBackground {
            case .blur:
                camSlider("Profondeur de champ", $s.recStyle.camBlur, 0...1)
            case .color:
                HStack {
                    Text("Couleur").font(.caption).frame(width: 110, alignment: .leading)
                    colorWell($s.recStyle.camBgColor)
                }
            case .image:
                HStack {
                    Button("Choisir un fond…") { Self.chooseCamBackground() }
                    if let p = s.recStyle.camBgImagePath {
                        Text(URL(fileURLWithPath: p).lastPathComponent).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    } else {
                        Text("Aucune image choisie").font(.caption).foregroundStyle(.orange)
                    }
                }
            case .none: EmptyView()
            }
            if s.recStyle.camBackground != .none {
                camSlider("Douceur du contour", $s.recStyle.camEdgeSoft, 0...1)
            }
            Button("Effets vidéo du Mac (Portrait, Studio, Cadre centré)…") { AVCaptureDevice.showSystemUserInterface(.videoEffects) }
            Text("Tout est réglable aussi au montage : l'enregistrement garde la caméra brute.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func camSlider(_ label: String, _ v: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).font(.caption).frame(width: 110, alignment: .leading)
            Slider(value: v, in: range)
        }
    }

    static func chooseCamBackground() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = false
        p.level = .screenSaver
        p.begin { r in
            guard r == .OK, let u = p.url else { return }
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/capture-pro", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appendingPathComponent("camfond." + (u.pathExtension.isEmpty ? "png" : u.pathExtension))
            try? FileManager.default.removeItem(at: dst)
            AppSettings.shared.recStyle.camBgImagePath = (try? FileManager.default.copyItem(at: u, to: dst)) != nil ? dst.path : u.path
        }
    }

    static func chooseAvatar(_ done: @escaping () -> Void) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = false
        p.level = .screenSaver
        p.begin { r in
            guard r == .OK, let u = p.url else { return }
            let s = AppSettings.shared
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/capture-pro", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appendingPathComponent("avatar." + (u.pathExtension.isEmpty ? "png" : u.pathExtension))
            try? FileManager.default.removeItem(at: dst)
            if (try? FileManager.default.copyItem(at: u, to: dst)) != nil { s.recStyle.avatarImagePath = dst.path }
            else { s.recStyle.avatarImagePath = u.path }
            done()
        }
    }
}

enum RecordSetupPanel {
    private static var window: NSWindow?
    private static var closer: Any?

    static func show(completion: @escaping (Bool) -> Void) {
        var finished = false
        func finish(_ go: Bool) {
            guard !finished else { return }
            finished = true
            if let c = closer { NotificationCenter.default.removeObserver(c); closer = nil }
            window?.orderOut(nil); window = nil
            // laisse le panneau disparaître avant la sélection de zone
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { completion(go) }
        }
        let win = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Réglages d'enregistrement"
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.contentView = NSHostingView(rootView: RecordSetupView(onDone: finish))
        win.center()
        window = win
        closer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { _ in finish(false) }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}


// MARK: - Barre d'options affichée après le choix de la zone

enum RecordChoice { case video, gif, reselect, cancel }

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

extension View {
    /// Fond sombre opaque et texte clair : la matière translucide d'un popover rend le texte illisible sur un fond clair.
    func popoverSurface() -> some View {
        self.foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .background(Color(white: 0.13))
    }
}

/// Zone à filmer, modifiable depuis la barre (choix d'une résolution).
final class RegionModel: ObservableObject {
    @Published var rect: CGRect
    let canResize: Bool          // faux pour une fenêtre : sa taille est celle de la fenêtre
    let screenFrame: CGRect
    var isWindow = false         // fenêtre choisie : la résolution ne la redimensionne pas
    init(rect: CGRect, canResize: Bool, screenFrame: CGRect) { self.rect = rect; self.canResize = canResize; self.screenFrame = screenFrame }

    /// Redimensionne autour du centre actuel, sans dépasser l'écran (proportions conservées si l'écran est trop petit).
    func resize(toWidth w0: CGFloat, height h0: CGFloat) {
        let k = min(1, screenFrame.width / w0, screenFrame.height / h0)
        let w = (w0 * k).rounded(), h = (h0 * k).rounded()
        var r = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        r.origin.x = min(max(screenFrame.minX, r.minX), screenFrame.maxX - w).rounded()
        r.origin.y = min(max(screenFrame.minY, r.minY), screenFrame.maxY - h).rounded()
        isWindow = false
        rect = r
    }
}

struct RecordToolbarView: View {
    @ObservedObject var s = AppSettings.shared
    @ObservedObject var meter: MicMeter
    @State private var showMics = false
    @State private var showCams = false
    @State private var showRes = false
    @State private var cams: [AVCaptureDevice] = RecordingSession.videoDevices()
    @State private var mics: [AVCaptureDevice] = RecordingSession.audioDevices()
    @ObservedObject var region: RegionModel
    var size: CGSize { region.rect.size }
    var scale: CGFloat = 2
    var onChoice: (RecordChoice) -> Void
    var onSettings: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    iconButton("slider.horizontal.3", help: "Réglages (fond, avatar, forme…)") { onSettings() }.frame(width: 46)
                    divider
                    Button { showRes.toggle() } label: {
                        HStack(spacing: 5) {
                            Text("\(Int(size.width))")
                            Text("x").font(.system(size: 9, weight: .bold))
                            Text("\(Int(size.height))")
                        }
                        .font(.system(size: 12, weight: .medium)).monospacedDigit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Choisir la résolution de la vidéo (720p, 1080p, 2K, 4K…)")
                    .popover(isPresented: $showRes, arrowEdge: .bottom) { resList.popoverSurface() }
                    divider
                    iconButton("crop", help: "Choisir une autre zone") { onChoice(.reselect) }.frame(width: 46)
                }
                .frame(height: 36)
                Divider().overlay(Color.white.opacity(0.08))
                HStack(spacing: 0) {
                    micButton
                    toggle("speaker.wave.2", on: $s.recSystemAudio, help: "Son du Mac")
                    camButton
                    toggle("cursorarrow.click.2", on: $s.recHighlightClicks, help: "Surligner les clics")
                    toggle("command", on: $s.recShowKeys, help: "Afficher les touches")
                }
                .frame(height: 38)
            }
            .background(box)

            VStack(spacing: 0) {
                row("GIF", "Enregistrer en GIF", "⌥↩", gif: true) { onChoice(.gif) }
                Divider().overlay(Color.white.opacity(0.08))
                row("video.fill", "Enregistrer la vidéo", "↩", gif: false) { onChoice(.video) }
            }
            .background(box)
        }
        .padding(2)
        .frame(width: 236)
        .foregroundStyle(.white)
    }

    /// Micro : un clic ouvre la liste des micros ; le niveau de la voix s'affiche en direct.
    private var micButton: some View {
        Button { mics = RecordingSession.audioDevices(); showMics.toggle() } label: {
            VStack(spacing: 2) {
                Image(systemName: s.recMic ? "mic" : "mic.slash").font(.system(size: 13))
                if s.recMic { LevelBar(level: meter.level).frame(width: 26).frame(height: 7) }
                else { Image(systemName: "checkmark").font(.system(size: 7, weight: .bold)).opacity(0).frame(height: 7) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            .opacity(s.recMic ? 1 : 0.45)
        }
        .buttonStyle(.plain).help("Micro : choisir l'entrée")
        .popover(isPresented: $showMics, arrowEdge: .bottom) { micList.popoverSurface() }
    }

    /// Sujet : un clic ouvre la liste des sources vidéo, la taille et la forme.
    private var camButton: some View {
        Button { cams = RecordingSession.videoDevices(); showCams.toggle() } label: {
            VStack(spacing: 2) {
                Image(systemName: s.recCamera ? "video" : "video.slash").font(.system(size: 13))
                Image(systemName: "checkmark").font(.system(size: 7, weight: .bold)).opacity(s.recCamera ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            .opacity(s.recCamera ? 1 : 0.45)
        }
        .buttonStyle(.plain).help("Sujet : choisir la source vidéo")
        .popover(isPresented: $showCams, arrowEdge: .bottom) { camList.popoverSurface() }
    }

    private static let sizes: [(String, Double)] = [("Petit", 0.16), ("Moyen", 0.24), ("Grand", 0.34), ("Très grand", 0.46)]

    private var camList: some View {
        let st = s.recStyle
        return VStack(alignment: .leading, spacing: 2) {
            header("Source vidéo")
            micRow(title: "Aucune", selected: !s.recCamera, showLevel: false) { s.recCamera = false }
            ForEach(cams, id: \.uniqueID) { d in
                micRow(title: d.localizedName,
                       selected: s.recCamera && st.avatarSource == .camera && (s.cameraDeviceID == d.uniqueID || (s.cameraDeviceID.isEmpty && d.uniqueID == cams.first?.uniqueID)),
                       showLevel: false) {
                    s.cameraDeviceID = d.uniqueID; s.recStyle.avatarSource = .camera; s.recCamera = true
                }
            }
            micRow(title: st.avatarImagePath == nil ? "Image d'avatar…" : "Image d'avatar (\(URL(fileURLWithPath: st.avatarImagePath!).lastPathComponent))",
                   selected: s.recCamera && st.avatarSource == .image, showLevel: false) { pickAvatarImage() }
            Divider()
            header("Taille")
            ForEach(Self.sizes, id: \.0) { n, v in
                micRow(title: n, selected: abs(st.bubbleSize - v) < 0.03, showLevel: false) { s.recStyle.bubbleSize = v }
            }
            Divider()
            header("Forme")
            ForEach(AvatarShape.allCases, id: \.self) { sh in
                micRow(title: sh.label, selected: st.shape == sh, showLevel: false) { s.recStyle.shape = sh }
            }
            Divider()
            Text("Pendant l'enregistrement, double clic sur le sujet : plein écran.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Plus d'options (fond, avatar)…") { showCams = false; onSettings() }.buttonStyle(.link).font(.caption)
        }
        .padding(10).frame(width: 270)
    }

    /// (nom, largeur, hauteur) : la zone prend cette taille en points (réduite si l'écran est plus petit) et la vidéo
    /// est plafonnée à cette hauteur.
    private static let resolutions: [(name: String, w: CGFloat, h: Int)] = [
        ("Automatique (zone et résolution natives)", 0, 0), ("720p", 1280, 720), ("1080p (Full HD)", 1920, 1080),
        ("2K (1440p)", 2560, 1440), ("4K (2160p)", 3840, 2160),
    ]

    /// Taille de la vidéo finale. Fenêtre : le format à la résolution choisie. Zone : ses pixels, réduite si elle dépasse la résolution maximale choisie (jamais agrandie).
    private var outputSize: CGSize {
        if region.isWindow {
            var st = s.recStyle
            if st.aspect == .source { st.aspect = .r16x9 }
            st.outputHeight = Double(s.recMaxHeight)
            return st.canvasSize
        }
        let px = CGSize(width: size.width * scale, height: size.height * scale)
        let maxH = s.recMaxHeight > 0 ? CGFloat(s.recMaxHeight) : 2160
        let k = min(1, maxH / px.height, 4096 / px.width)
        return CGSize(width: floor(px.width * k / 2) * 2, height: floor(px.height * k / 2) * 2)
    }

    private var resList: some View {
        VStack(alignment: .leading, spacing: 2) {
            header("Résolution de la vidéo")
            ForEach(Self.resolutions, id: \.h) { r in
                micRow(title: r.name, selected: s.recMaxHeight == r.h, showLevel: false) {
                    s.recMaxHeight = r.h
                    if r.w > 0 && region.canResize && !region.isWindow { region.resize(toWidth: r.w, height: CGFloat(r.h)) }
                }
            }
            Divider()
            Text("\(region.isWindow ? "Fenêtre" : "Zone") : \(Int(size.width)) × \(Int(size.height)) pt\nVidéo : \(Int(outputSize.width)) × \(Int(outputSize.height)) px")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Text(region.isWindow ? "La vidéo prend cette résolution : ton fond comble l'espace autour de la fenêtre."
                                 : "Choisir une résolution redimensionne la zone (centrée) et limite la qualité de la vidéo.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10).frame(width: 260)
    }

    private func header(_ t: String) -> some View {
        Text(t).font(.caption).foregroundStyle(.secondary).padding(.top, 2)
    }

    private func pickAvatarImage() {
        if s.recStyle.avatarImagePath != nil {
            s.recStyle.avatarSource = .image; s.recCamera = true
        } else {
            RecordSetupView.chooseAvatar { s.recStyle.avatarSource = .image; s.recCamera = true }
        }
    }

    private var micList: some View {
        VStack(alignment: .leading, spacing: 2) {
            micRow(title: "Aucun micro", selected: !s.recMic, showLevel: false) { s.recMic = false; meter.stop() }
            Divider()
            micRow(title: "Par défaut (\(RecordingSession.audioDevice(id: "")?.localizedName ?? "—"))",
                   selected: s.recMic && s.micDeviceID.isEmpty, showLevel: true) { pick("") }
            ForEach(mics, id: \.uniqueID) { d in
                micRow(title: d.localizedName, selected: s.recMic && s.micDeviceID == d.uniqueID, showLevel: true) { pick(d.uniqueID) }
            }
        }
        .padding(10).frame(width: 260)
    }

    private func micRow(title: String, selected: Bool, showLevel: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Image(systemName: selected ? "checkmark" : "").frame(width: 14)
                    Text(title).lineLimit(1)
                    Spacer()
                }
                if selected && showLevel { LevelBar(level: meter.level).padding(.leading, 20) }
            }
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pick(_ id: String) {
        s.micDeviceID = id
        s.recMic = true
        meter.start(deviceID: id)
    }

    private var box: some View {
        RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.13, opacity: 0.97))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.1)))
    }
    private var divider: some View { Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1) }

    private func iconButton(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 13)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help)
    }

    private func toggle(_ name: String, on: Binding<Bool>, help: String) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            VStack(spacing: 2) {
                Image(systemName: name).font(.system(size: 13))
                Image(systemName: "checkmark").font(.system(size: 7, weight: .bold)).opacity(on.wrappedValue ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            .opacity(on.wrappedValue ? 1 : 0.45)
        }
        .buttonStyle(.plain).help(help)
    }

    private func row(_ icon: String, _ title: String, _ key: String, gif: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if gif { Text("GIF").font(.system(size: 8, weight: .heavy)).foregroundStyle(.black)
                    .padding(.horizontal, 3).padding(.vertical, 1.5).background(RoundedRectangle(cornerRadius: 3).fill(.white)) }
                else { Image(systemName: icon).font(.system(size: 12)) }
                Text(title).font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(key).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
            }
            .padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Barre d'options : s'ouvre près de la zone choisie. Entrée = vidéo, ⌥Entrée = GIF, Échap = annuler.
enum RecordToolbarPanel {
    private static var panel: NSPanel?
    private static var monitor: Any?
    private static var dragMonitor: Any?

    static func show(model: RegionModel, screen: NSScreen, completion: @escaping (RecordChoice) -> Void) {
        let region = model.rect
        var finished = false
        let meter = MicMeter()
        func finish(_ c: RecordChoice) {
            guard !finished else { return }
            finished = true
            meter.stop()
            ToolbarKeys.unregister()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            if let m = dragMonitor { NSEvent.removeMonitor(m); dragMonitor = nil }
            panel?.orderOut(nil); panel = nil
            // laisse la barre disparaître avant le décompte et la capture
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { completion(c) }
        }
        let view = RecordToolbarView(meter: meter, region: model, scale: screen.backingScaleFactor, onChoice: finish, onSettings: { RecordSetupPanel.show { _ in } })
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let p = KeyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.contentView = host
        // dernière position choisie par l'utilisateur, sinon au centre de l'écran
        var origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2)
        if let saved = UserDefaults.standard.string(forKey: "recToolbarOrigin") {
            let o = NSPointFromString(saved)
            let r = NSRect(origin: o, size: size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(r) }) { origin = o }
        }
        p.setFrameOrigin(origin)
        panel = p
        NSApp.activate(ignoringOtherApps: true)   // sinon Échap et Entrée n'arrivent pas à la barre
        p.makeKeyAndOrderFront(nil)
        ToolbarKeys.register { c in finish(c) }
        if AppSettings.shared.recMic { meter.start(deviceID: AppSettings.shared.micDeviceID) }
        // glisser-déposer : la barre se déplace depuis n'importe quel point (un simple clic reste un clic)
        var grab: (mouse: NSPoint, origin: NSPoint)?
        var dragged = false
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { e in
            guard e.window === p || grab != nil else { return e }
            switch e.type {
            case .leftMouseDown:
                grab = (NSEvent.mouseLocation, p.frame.origin); dragged = false
            case .leftMouseDragged:
                guard let g = grab else { return e }
                let m = NSEvent.mouseLocation
                if !dragged && hypot(m.x - g.mouse.x, m.y - g.mouse.y) < 4 { return e }
                dragged = true
                p.setFrameOrigin(NSPoint(x: g.origin.x + m.x - g.mouse.x, y: g.origin.y + m.y - g.mouse.y))
                return nil
            case .leftMouseUp:
                grab = nil
                if dragged {
                    dragged = false
                    UserDefaults.standard.set(NSStringFromPoint(p.frame.origin), forKey: "recToolbarOrigin")   // mémorisée pour la prochaine fois
                    return nil   // pas de clic fantôme après un déplacement
                }
            default: break
            }
            return e
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { finish(.cancel); return nil }
            if e.keyCode == 36 || e.keyCode == 76 { finish(e.modifierFlags.contains(.option) ? .gif : .video); return nil }
            return e
        }
    }
}


/// Échap, Entrée et ⌥Entrée pendant que la barre est ouverte. Raccourcis Carbon : fonctionnent même si
/// l'app n'est pas active (la barre ne prend pas le focus de l'app au premier plan) et sans autorisation.
enum ToolbarKeys {
    private static var refs: [EventHotKeyRef] = []
    private static var installed = false
    private static var callback: ((RecordChoice) -> Void)?
    private static let choices: [RecordChoice] = [.cancel, .video, .video, .gif]

    static func register(_ cb: @escaping (RecordChoice) -> Void) {
        unregister()
        callback = cb
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let i = Int(hk.id) - 1000
                guard hk.signature == OSType(0x43505442), i >= 0, i < ToolbarKeys.choices.count else { return OSStatus(eventNotHandledErr) }
                DispatchQueue.main.async { ToolbarKeys.callback?(ToolbarKeys.choices[i]) }
                return noErr
            }, 1, &spec, nil, nil)
            installed = true
        }
        let keys: [(UInt32, UInt32)] = [(UInt32(kVK_Escape), 0), (UInt32(kVK_Return), 0), (UInt32(kVK_ANSI_KeypadEnter), 0),
                                        (UInt32(kVK_Return), UInt32(optionKey))]
        for (i, k) in keys.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x43505442), id: UInt32(1000 + i))     // 'CPTB'
            if RegisterEventHotKey(k.0, k.1, id, GetApplicationEventTarget(), 0, &ref) == noErr, let r = ref { refs.append(r) }
        }
    }

    static func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        callback = nil
    }
}
