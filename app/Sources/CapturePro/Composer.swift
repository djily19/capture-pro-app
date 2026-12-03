import AVFoundation
import AppKit

/// Assemble les pistes brutes d'un projet en une composition lisible et exportable.
final class Composer {
    let project: Project
    let box: StyleBox
    private(set) var composition = AVMutableComposition()
    private(set) var videoComposition: AVMutableVideoComposition?
    private(set) var audioMix: AVMutableAudioMix?
    private(set) var duration: Double = 0
    private var keepAlive: [AVAsset] = []

    init(project: Project) {
        self.project = project
        let m = project.meta
        box = StyleBox(style: project.style, events: project.events,
                       screenSize: CGSize(width: m.screenWidth, height: m.screenHeight),
                       cameraSize: CGSize(width: 1280, height: 720), hasCamera: project.hasCamera)
    }

    /// Plages source conservées, selon rognage et découpes.
    static func keptRanges(style: Style, total: Double) -> [(Double, Double)] {
        let start = max(0, min(style.trimStart, total))
        let end = (style.trimEnd > 0 ? min(style.trimEnd, total) : total)
        guard end > start else { return [(0, total)] }
        var ranges: [(Double, Double)] = [(start, end)]
        for cut in style.cuts.sorted(by: { $0.start < $1.start }) {
            var next: [(Double, Double)] = []
            for r in ranges {
                if cut.end <= r.0 || cut.start >= r.1 { next.append(r); continue }
                if cut.start > r.0 { next.append((r.0, cut.start)) }
                if cut.end < r.1 { next.append((cut.end, r.1)) }
            }
            ranges = next
        }
        return ranges.filter { $0.1 - $0.0 > 0.05 }
    }

    func build() async throws {
        let comp = AVMutableComposition()
        let style = box.style
        let screenAsset = AVURLAsset(url: project.screenURL)
        keepAlive = [screenAsset]
        let screenDur = try await screenAsset.load(.duration).seconds
        let total = max(screenDur, project.meta.duration)
        let ranges = Composer.keptRanges(style: style, total: total)

        guard let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: StyleInstruction.screenTrackID) else {
            throw NSError(domain: "capturepro", code: 2, userInfo: [NSLocalizedDescriptionKey: "Piste écran impossible"])
        }
        let srcV = try await screenAsset.loadTracks(withMediaType: .video).first
        if let s = srcV {
            let natural = try await s.load(.naturalSize)
            box.screenSize = natural
        }

        var camTrack: AVMutableCompositionTrack?
        var camSrc: AVAssetTrack?
        var camDur = 0.0
        if let cu = project.cameraURL, style.avatarSource == .camera || style.layout == .cameraOnly || style.layout == .sideBySide || !style.focusRanges.isEmpty {
            let ca = AVURLAsset(url: cu)
            keepAlive.append(ca)
            camSrc = try await ca.loadTracks(withMediaType: .video).first
            if let c = camSrc {
                camTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: StyleInstruction.cameraTrackID)
                box.cameraSize = try await c.load(.naturalSize)
                camDur = try await ca.load(.duration).seconds
            }
        }
        box.hasCamera = camTrack != nil

        // Audio : micro et son système, chacun avec son décalage de synchro
        struct AudioIn { var url: URL; var offset: Double; var volume: Double }
        var audioDurs: [Double] = []
        var audios: [AudioIn] = []
        if let m = project.micURL { audios.append(AudioIn(url: m, offset: project.meta.micOffset, volume: style.micVolume)) }
        if let s = project.systemURL { audios.append(AudioIn(url: s, offset: project.meta.systemOffset, volume: style.systemVolume)) }
        var audioTracks: [(AVMutableCompositionTrack, AVAssetTrack, Double, Double)] = []
        for a in audios {
            let asset = AVURLAsset(url: a.url)
            keepAlive.append(asset)
            guard let src = try await asset.loadTracks(withMediaType: .audio).first,
                  let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            audioTracks.append((t, src, a.offset, a.volume))
            audioDurs.append((try? await asset.load(.duration).seconds) ?? .infinity)
        }

        var cursor = 0.0
        var instructions: [StyleInstruction] = []
        let ts: CMTimeScale = 600
        for (a, b) in ranges {
            let len = b - a
            let at = CMTime(seconds: cursor, preferredTimescale: ts)
            if let s = srcV {
                try? vTrack.insertTimeRange(CMTimeRange(start: CMTime(seconds: a, preferredTimescale: ts),
                                                        duration: CMTime(seconds: len, preferredTimescale: ts)), of: s, at: at)
            }
            // Une piste (caméra, micro) peut commencer plus tard ou finir plus tôt que l'écran, surtout avec un iPhone :
            // on n'insère que ce qu'elle contient, sinon AVFoundation refuse toute la plage et la piste disparaît.
            func insert(_ t: AVMutableCompositionTrack, _ src: AVAssetTrack, off: Double, srcDur: Double, label: String) {
                var srcStart = a - off
                var dest = cursor
                var l = len
                if srcStart < 0 { dest += -srcStart; l += srcStart; srcStart = 0 }
                l = min(l, srcDur - srcStart)
                guard l > 0.02 else { return }
                do {
                    try t.insertTimeRange(CMTimeRange(start: CMTime(seconds: srcStart, preferredTimescale: ts),
                                                      duration: CMTime(seconds: l, preferredTimescale: ts)),
                                          of: src, at: CMTime(seconds: dest, preferredTimescale: ts))
                } catch { log("\(label) insert: \(error)") }
            }
            if let ct = camTrack, let cs = camSrc {
                insert(ct, cs, off: project.meta.cameraOffset, srcDur: camDur, label: "caméra")
            }
            for (k, (t, src, off, _)) in audioTracks.enumerated() {
                insert(t, src, off: off, srcDur: audioDurs[k], label: "audio")
            }
            let range = CMTimeRange(start: at, duration: CMTime(seconds: len, preferredTimescale: ts))
            instructions.append(StyleInstruction(timeRange: range, box: box, sourceOffset: a - cursor, hasCamera: camTrack != nil))
            cursor += len
        }
        duration = cursor

        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = StyleCompositor.self
        vc.renderSize = style.canvasSize
        vc.frameDuration = CMTime(value: 1, timescale: 30)
        vc.instructions = instructions

        var params: [AVMutableAudioMixInputParameters] = []
        for (t, _, _, vol) in audioTracks {
            let p = AVMutableAudioMixInputParameters(track: t)
            p.setVolume(Float(vol), at: .zero)
            params.append(p)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params

        composition = comp
        videoComposition = vc
        audioMix = (params.isEmpty || audioTracks.allSatisfy { $0.3 == 1 }) ? nil : mix
    }

    /// À appeler quand le format change : taille de rendu.
    func updateRenderSize() {
        videoComposition?.renderSize = box.style.canvasSize
    }

    // MARK: - Export

    func export(to url: URL, progress: @escaping (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "capturepro", code: 3, userInfo: [NSLocalizedDescriptionKey: "Export impossible"])
        }
        session.outputURL = url
        session.outputFileType = .mp4
        session.videoComposition = ProcessInfo.processInfo.environment["CP_NOVC"] != nil ? nil : videoComposition
        session.audioMix = audioMix
        session.shouldOptimizeForNetworkUse = true
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 0.2)
        timer.setEventHandler { progress(Double(session.progress)) }
        timer.resume()
        defer { timer.cancel() }
        await session.export()
        if session.status != .completed {
            throw session.error ?? NSError(domain: "capturepro", code: 4, userInfo: [NSLocalizedDescriptionKey: "Export échoué"])
        }
        progress(1)
    }
}
