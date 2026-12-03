import AppKit
import AVFoundation
import SwiftUI
import Combine

/// État de l'éditeur vidéo : lecture, style, rognage, export.
final class VideoEditorModel: ObservableObject {
    let project: Project
    let player = AVPlayer()
    private var composer: Composer
    private var timeObserver: Any?
    private var saveWork: DispatchWorkItem?
    private var rebuilding = false
    private var pendingRebuild = false

    @Published var style: Style { didSet { styleChanged(old: oldValue) } }
    @Published var isPlaying = false
    @Published var sourceTime: Double = 0          // position dans la vidéo d'origine
    @Published var sourceDuration: Double = 1
    @Published var compDuration: Double = 1
    @Published var selStart: Double?
    @Published var selEnd: Double?
    @Published var exporting = false
    @Published var exportProgress: Double = 0
    @Published var message: String?

    init(project: Project) {
        self.project = project
        self.style = project.style
        self.composer = Composer(project: project)
        sourceDuration = max(0.1, project.meta.duration)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            guard let s = self else { return }
            s.sourceTime = s.compToSource(t.seconds)
            s.isPlaying = s.player.rate != 0
            if s.player.rate != 0, t.seconds >= s.compDuration - 0.03 { s.player.pause(); s.isPlaying = false }
        }
        Task { await self.rebuild(seekTo: 0) }
    }

    deinit { if let t = timeObserver { player.removeTimeObserver(t) } }

    // MARK: - Correspondance temps source / composition

    var ranges: [(Double, Double)] { Composer.keptRanges(style: style, total: sourceDuration) }

    func compToSource(_ c: Double) -> Double {
        var acc = 0.0
        for (a, b) in ranges {
            if c <= acc + (b - a) { return a + max(0, c - acc) }
            acc += b - a
        }
        return ranges.last?.1 ?? 0
    }

    func sourceToComp(_ s: Double) -> Double {
        var acc = 0.0
        for (a, b) in ranges {
            if s < a { return acc }
            if s <= b { return acc + (s - a) }
            acc += b - a
        }
        return acc
    }

    // MARK: - Reconstruction

    private func needsRebuild(_ a: Style, _ b: Style) -> Bool {
        a.trimStart != b.trimStart || a.trimEnd != b.trimEnd || a.cuts != b.cuts || a.avatarSource != b.avatarSource
            || a.layout != b.layout || a.aspect != b.aspect || a.micVolume != b.micVolume || a.systemVolume != b.systemVolume
    }

    private func styleChanged(old: Style) {
        project.style = style
        composer.box.style = style
        scheduleSave()
        if needsRebuild(old, style) { requestRebuild() } else { refreshFrame() }
    }

    private func requestRebuild() {
        if rebuilding { pendingRebuild = true; return }
        let keep = sourceTime
        Task { await self.rebuild(seekTo: nil, keepSource: keep) }
    }

    @MainActor
    func rebuild(seekTo: Double?, keepSource: Double? = nil) async {
        rebuilding = true
        let wasPlaying = player.rate != 0
        player.pause()
        let c = Composer(project: project)
        c.box.style = style
        do {
            try await c.build()
            composer = c
            compDuration = max(0.1, c.duration)
            let item = AVPlayerItem(asset: c.composition)
            item.videoComposition = c.videoComposition
            item.audioMix = c.audioMix
            player.replaceCurrentItem(with: item)
            let t = seekTo ?? sourceToComp(keepSource ?? 0)
            await player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            sourceTime = compToSource(t)
            if wasPlaying { player.play() }
        } catch {
            message = "Chargement impossible : \(error.localizedDescription)"
        }
        rebuilding = false
        if pendingRebuild { pendingRebuild = false; requestRebuild() }
    }

    func refreshFrame() {
        let t = player.currentTime()
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.project.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func saveNow() { saveWork?.cancel(); project.save() }

    // MARK: - Lecture

    func togglePlay() {
        if player.rate != 0 { player.pause(); isPlaying = false; return }
        if player.currentTime().seconds >= compDuration - 0.05 { player.seek(to: .zero) }
        player.play(); isPlaying = true
    }

    func seek(sourceSeconds s: Double) {
        let c = sourceToComp(s)
        player.seek(to: CMTime(seconds: c, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        sourceTime = compToSource(c)
    }

    // MARK: - Rognage et coupes

    func trimStartHere() { style.trimStart = min(sourceTime, (style.trimEnd > 0 ? style.trimEnd : sourceDuration) - 0.2) }
    func trimEndHere() { style.trimEnd = max(sourceTime, style.trimStart + 0.2) }
    func resetTrim() { style.trimStart = 0; style.trimEnd = 0 }

    func cutSelection() {
        guard let a = selStart, let b = selEnd, abs(b - a) > 0.1 else { return }
        style.cuts.append(CutRange(start: min(a, b), end: max(a, b)))
        selStart = nil; selEnd = nil
    }
    func removeCut(_ id: UUID) { style.cuts.removeAll { $0.id == id } }

    // MARK: - Images (fond, avatar)

    func pickImage(_ completion: @escaping (String) -> Void) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = false
        p.begin { r in
            guard r == .OK, let u = p.url else { return }
            // copie dans le projet pour ne pas dépendre de l'emplacement d'origine
            let dir = self.project.folder.appendingPathComponent("assets", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(u.lastPathComponent)")
            if (try? FileManager.default.copyItem(at: u, to: dest)) != nil { completion(dest.path) } else { completion(u.path) }
        }
    }

    func remember(color hex: String) { AppSettings.shared.pushColorHistory(hex) }

    // MARK: - Export

    func export(to url: URL) {
        guard !exporting else { return }
        player.pause()
        exporting = true; exportProgress = 0
        let c = composer
        Task { @MainActor in
            do {
                try await c.export(to: url) { [weak self] p in self?.exportProgress = p }
                self.exporting = false
                playSound("Glass")
                NSWorkspace.shared.activateFileViewerSelecting([url])
                Toast.show("Vidéo exportée")
            } catch {
                self.exporting = false
                alert("Export impossible", error.localizedDescription)
            }
        }
    }
}
