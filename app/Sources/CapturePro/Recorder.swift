import AVFoundation
import ScreenCaptureKit
import AppKit
import CoreMedia

/// Suit les pauses : les échantillons pendant une pause sont jetés, le temps est recollé après.
final class PauseTracker {
    private var intervals: [(Double, Double)] = []
    private var openStart: Double?
    private let lock = NSLock()

    func pause(at t: Double) { lock.lock(); if openStart == nil { openStart = t }; lock.unlock() }
    func resume(at t: Double) {
        lock.lock()
        if let s = openStart { intervals.append((s, t)); openStart = nil }
        lock.unlock()
    }
    var isPaused: Bool { lock.lock(); defer { lock.unlock() }; return openStart != nil }
    /// Durée cumulée des pauses jusqu'à `now` (pause en cours comprise).
    func pausedTotal(at now: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        var total = intervals.reduce(0) { $0 + ($1.1 - $1.0) }
        if let s = openStart { total += max(0, now - s) }
        return total
    }

    /// Décalage à retrancher pour un échantillon horodaté `pts`, nil si dans une pause.
    func shift(for pts: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        if let s = openStart, pts >= s { return nil }
        var total = 0.0
        for (a, b) in intervals {
            if pts >= a && pts < b { return nil }
            if pts >= b { total += b - a }
        }
        return total
    }
}

/// Écrit un flux (vidéo ou audio) dans un fichier, en ramenant l'horloge à zéro.
final class StreamWriter {
    let url: URL
    let isVideo: Bool
    let pauses: PauseTracker
    private let fileType: AVFileType
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var failed = false
    private(set) var firstPTS: Double?
    /// Horloge hôte à l'arrivée du premier échantillon (sert quand la caméra utilise une autre horloge, ex. iPhone).
    private(set) var firstArrival: Double?
    private var clockDelta = 0.0
    private(set) var lastEffective: Double = 0
    private(set) var frameSize: CGSize = .zero
    var videoSize: CGSize?          // taille de sortie voulue (vidéo)
    var bitrate: Int = 8_000_000
    private let lock = NSLock()

    init(url: URL, isVideo: Bool, fileType: AVFileType, pauses: PauseTracker) {
        self.url = url; self.isVideo = isVideo; self.fileType = fileType; self.pauses = pauses
    }

    private func setup(first sb: CMSampleBuffer) -> Bool {
        guard let fd = CMSampleBufferGetFormatDescription(sb) else { return false }
        try? FileManager.default.removeItem(at: url)
        guard let w = try? AVAssetWriter(outputURL: url, fileType: fileType) else { return false }
        var settings: [String: Any]
        if isVideo {
            let dims = CMVideoFormatDescriptionGetDimensions(fd)
            let size = videoSize ?? CGSize(width: Int(dims.width), height: Int(dims.height))
            frameSize = size
            settings = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width) & ~1,
                AVVideoHeightKey: Int(size.height) & ~1,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoMaxKeyFrameIntervalKey: 60,
                    AVVideoExpectedSourceFrameRateKey: 30,
                ],
            ]
        } else {
            var sr = 48000.0, ch = 2
            if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                sr = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48000
                ch = max(1, min(2, Int(asbd.mChannelsPerFrame)))
            }
            settings = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sr,
                AVNumberOfChannelsKey: ch,
                AVEncoderBitRateKey: 128_000,
            ]
        }
        let inp = AVAssetWriterInput(mediaType: isVideo ? .video : .audio, outputSettings: settings)
        inp.expectsMediaDataInRealTime = true
        guard w.canAdd(inp) else { return false }
        w.add(inp)
        guard w.startWriting() else { log("startWriting: \(String(describing: w.error))"); return false }
        w.startSession(atSourceTime: .zero)
        writer = w; input = inp
        return true
    }

    func append(_ sb: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        if failed { return }
        guard CMSampleBufferDataIsReady(sb) else { return }
        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        guard rawPTS.isFinite else { return }
        if firstPTS == nil {
            // une caméra externe (iPhone) peut horodater avec sa propre horloge : on la ramène à l'horloge de l'Mac
            let now = hostSeconds()
            if abs(now - rawPTS) > 1.0 { clockDelta = now - rawPTS }
            firstArrival = now
            log("\(url.lastPathComponent) : 1er échantillon, horloge décalée de \(String(format: "%.2f", clockDelta)) s")
        }
        let pts = rawPTS + clockDelta
        guard let shift = pauses.shift(for: pts) else { return }
        if firstPTS == nil {
            guard setup(first: sb) else { failed = true; return }
            firstPTS = pts - shift
        }
        guard let base = firstPTS, let w = writer, let inp = input, w.status == .writing else {
            if let w = writer, w.status == .failed { log("writer échoué (\(url.lastPathComponent)): \(String(describing: w.error))"); failed = true }
            return
        }
        guard inp.isReadyForMoreMediaData else { return }
        let delta = CMTime(seconds: base + shift - clockDelta, preferredTimescale: 90000)
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return }
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        for i in 0..<count {
            timing[i].presentationTimeStamp = CMTimeSubtract(timing[i].presentationTimeStamp, delta)
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = CMTimeSubtract(timing[i].decodeTimeStamp, delta) }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: count,
                                              sampleTimingArray: &timing, sampleBufferOut: &out)
        guard let o = out else { return }
        if inp.append(o) { lastEffective = max(lastEffective, CMSampleBufferGetPresentationTimeStamp(o).seconds) }
    }

    /// Ferme le fichier. Retourne false si aucun échantillon n'a été reçu.
    func finish() async -> Bool {
        lock.lock()
        let w = writer, inp = input
        lock.unlock()
        guard let w = w, let inp = inp, w.status == .writing else {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        inp.markAsFinished()
        await w.finishWriting()
        if w.status != .completed { log("finishWriting \(url.lastPathComponent): \(String(describing: w.error))"); return false }
        return true
    }
}

/// Enregistre la position et les clics de la souris pendant la capture (pour surbrillance et zoom).
final class PointerTracker {
    private var monitors: [Any] = []
    private(set) var events: [(t: Double, p: CGPoint, kind: String)] = []   // t = horloge hôte
    private let region: CGRect          // coordonnées globales AppKit (origine bas gauche)
    private var lastMove = 0.0
    private let lock = NSLock()
    let pauses: PauseTracker

    init(region: CGRect, pauses: PauseTracker) { self.region = region; self.pauses = pauses }

    func start() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.handle(e) }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.handle(e); return e }) { monitors.append(m) }
    }

    private func handle(_ e: NSEvent) {
        let now = hostSeconds()
        guard pauses.shift(for: now) != nil else { return }
        let isDown = e.type == .leftMouseDown || e.type == .rightMouseDown || e.type == .otherMouseDown
        if !isDown && now - lastMove < 1.0 / 30 { return }
        if !isDown { lastMove = now }
        let loc = NSEvent.mouseLocation
        lock.lock()
        events.append((now, loc, isDown ? "down" : "move"))
        lock.unlock()
    }

    func stop() { monitors.forEach { NSEvent.removeMonitor($0) }; monitors = [] }

    /// Convertit en événements normalisés, relatifs au début de la vidéo écran, en tenant compte des pauses.
    func normalized(base: Double) -> [PointerEvent] {
        lock.lock(); defer { lock.unlock() }
        return events.compactMap { ev in
            guard let shift = pauses.shift(for: ev.t) else { return nil }
            let x = (ev.p.x - region.minX) / max(1, region.width)
            let y = (region.maxY - ev.p.y) / max(1, region.height)
            return PointerEvent(t: ev.t - base - shift, x: x, y: y, kind: ev.kind)
        }.filter { $0.t >= 0 }
    }
}

extension SCShareableContent {
    /// Écran qui contient le plus la fenêtre, et son cadre (coordonnées globales, origine haut gauche) borné à cet écran.
    /// Une fenêtre est filmée comme une zone d'écran : une autre app qui passe à cet endroit apparaît dans la vidéo.
    func area(of w: SCWindow) -> (display: SCDisplay, rect: CGRect)? {
        func overlap(_ d: SCDisplay) -> CGFloat { let i = d.frame.intersection(w.frame); return i.isNull ? 0 : i.width * i.height }
        guard let d = displays.max(by: { overlap($0) < overlap($1) }) else { return nil }
        let r = d.frame.intersection(w.frame)
        guard !r.isNull, r.width >= 2, r.height >= 2 else { return nil }
        return (d, r)
    }
}

enum CaptureTarget {
    case display(NSScreen)
    case area(NSScreen, CGRect)        // rect global AppKit
    case window(SCWindow)
}

struct RecordingOptions {
    var fps = 30
    var showCursor = true
    var systemAudio = false
    var mic = true
    var camera = true
    var micDeviceID = ""
    var cameraDeviceID = ""
    var hideDesktopIcons = false
    var maxHeight = 0
    var excludedWindowIDs: [CGWindowID] = []
}

enum RecorderError: LocalizedError {
    case noDisplay, noPermission(String), failed(String)
    var errorDescription: String? {
        switch self {
        case .noDisplay: return "Aucun écran trouvé pour la capture."
        case .noPermission(let s): return s
        case .failed(let s): return s
        }
    }
}

/// Une session d'enregistrement : écran (+ son système), caméra et micro sur des pistes séparées.
final class RecordingSession: NSObject, SCStreamOutput, SCStreamDelegate,
                              AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let folder: URL
    let options: RecordingOptions
    let target: CaptureTarget
    let pauses = PauseTracker()
    var onError: ((String) -> Void)?

    private var stream: SCStream?
    private var screenWriter: StreamWriter!
    private var systemWriter: StreamWriter?
    private var cameraWriter: StreamWriter?
    private var micWriter: StreamWriter?
    private var capture: AVCaptureSession?          // caméra
    private var audioCapture: AVCaptureSession?     // micro, dans sa propre session : n'interfère pas avec la caméra (iPhone)
    private var camOutput: AVCaptureVideoDataOutput?
    /// Image caméra brute, pour l'aperçu retouché en direct.
    var onCameraFrame: ((CMSampleBuffer) -> Void)?
    private var micOutput: AVCaptureAudioDataOutput?
    private var pointer: PointerTracker?
    private let screenQueue = DispatchQueue(label: "capturepro.screen", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "capturepro.sysaudio", qos: .userInteractive)
    private let camQueue = DispatchQueue(label: "capturepro.camera", qos: .userInteractive)
    private let micQueue = DispatchQueue(label: "capturepro.mic", qos: .userInteractive)
    private var region = CGRect.zero
    private var startedAt = Date()
    private(set) var pixelSize = CGSize.zero

    init(target: CaptureTarget, options: RecordingOptions) {
        self.target = target
        self.options = options
        let name = "Enregistrement \(Fmt.stamp()).cpproj"
        folder = AppSettings.shared.projectsFolder.appendingPathComponent(name, isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: - Démarrage

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var filter: SCContentFilter
        let cfg = SCStreamConfiguration()
        var scale: CGFloat = 2
        var sizePoints = CGSize.zero

        var excluded = content.windows.filter { options.excludedWindowIDs.contains($0.windowID) }
        if options.hideDesktopIcons {
            excluded += content.windows.filter { $0.owningApplication?.bundleIdentifier == "com.apple.finder" && $0.windowLayer < 0 }
        }

        func display(for screen: NSScreen) -> SCDisplay? {
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            return content.displays.first { $0.displayID == id } ?? content.displays.first
        }

        switch target {
        case .display(let screen):
            guard let d = display(for: screen) else { throw RecorderError.noDisplay }
            filter = SCContentFilter(display: d, excludingWindows: excluded)
            scale = screen.backingScaleFactor
            sizePoints = screen.frame.size
            region = screen.frame
        case .area(let screen, let rect):
            guard let d = display(for: screen) else { throw RecorderError.noDisplay }
            filter = SCContentFilter(display: d, excludingWindows: excluded)
            scale = screen.backingScaleFactor
            let f = screen.frame
            cfg.sourceRect = CGRect(x: rect.minX - f.minX, y: f.maxY - rect.maxY, width: rect.width, height: rect.height)
            sizePoints = rect.size
            region = rect
        case .window(let w):
            guard let (d, r) = content.area(of: w) else { throw RecorderError.noDisplay }
            filter = SCContentFilter(display: d, excludingWindows: excluded)
            scale = NSScreen.screens.first(where: { ScreenCapture.displayID($0) == d.displayID })?.backingScaleFactor ?? 2
            cfg.sourceRect = CGRect(x: r.minX - d.frame.minX, y: r.minY - d.frame.minY, width: r.width, height: r.height)
            sizePoints = r.size
            // cadre AppKit (origine bas gauche)
            let primaryH = NSScreen.screens.first?.frame.height ?? 0
            region = CGRect(x: r.minX, y: primaryH - r.maxY, width: r.width, height: r.height)
        }

        var px = CGSize(width: sizePoints.width * scale, height: sizePoints.height * scale)
        let maxH = options.maxHeight > 0 ? CGFloat(options.maxHeight) : 2160
        let maxW: CGFloat = 4096
        let k = min(1, maxH / px.height, maxW / px.width)
        px = CGSize(width: floor(px.width * k / 2) * 2, height: floor(px.height * k / 2) * 2)
        pixelSize = px
        cfg.width = Int(px.width)
        cfg.height = Int(px.height)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = options.showCursor
        cfg.queueDepth = 6
        if options.systemAudio {
            cfg.capturesAudio = true
            cfg.sampleRate = 48000
            cfg.channelCount = 2
            cfg.excludesCurrentProcessAudio = true
        }

        // Écrivains
        screenWriter = StreamWriter(url: folder.appendingPathComponent("screen.mov"), isVideo: true, fileType: .mov, pauses: pauses)
        screenWriter.videoSize = px
        screenWriter.bitrate = Int(min(40_000_000, max(6_000_000, px.width * px.height * Double(options.fps) * 0.09)))
        if options.systemAudio {
            systemWriter = StreamWriter(url: folder.appendingPathComponent("system.m4a"), isVideo: false, fileType: .m4a, pauses: pauses)
        }

        try await startCaptureDevices()

        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: screenQueue)
        if options.systemAudio { try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue) }
        stream = s

        pointer = PointerTracker(region: region, pauses: pauses)
        pointer?.start()
        startedAt = Date()
        try await s.startCapture()
    }

    private func startCaptureDevices() async throws {
        guard options.camera || options.mic else { return }
        let session = AVCaptureSession()
        let micSession = AVCaptureSession()
        session.beginConfiguration()
        micSession.beginConfiguration()
        if options.camera {
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                throw RecorderError.noPermission("La caméra n'est pas autorisée. Ouvre Réglages Système > Confidentialité > Caméra.")
            }
            let dev = Self.videoDevice(id: options.cameraDeviceID)
            guard let d = dev, let input = try? AVCaptureDeviceInput(device: d), session.canAddInput(input) else {
                throw RecorderError.failed("Caméra introuvable ou déjà utilisée.")
            }
            session.addInput(input)
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            let out = AVCaptureVideoDataOutput()
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: camQueue)
            if session.canAddOutput(out) { session.addOutput(out) }
            camOutput = out
            let cw = StreamWriter(url: folder.appendingPathComponent("camera.mov"), isVideo: true, fileType: .mov, pauses: pauses)
            cw.bitrate = 5_000_000
            cameraWriter = cw
        }
        if options.mic {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                throw RecorderError.noPermission("Le micro n'est pas autorisé. Ouvre Réglages Système > Confidentialité > Microphone.")
            }
            let dev = Self.audioDevice(id: options.micDeviceID)
            guard let d = dev, let input = try? AVCaptureDeviceInput(device: d), micSession.canAddInput(input) else {
                throw RecorderError.failed("Micro introuvable ou déjà utilisé.")
            }
            micSession.addInput(input)
            let out = AVCaptureAudioDataOutput()
            out.setSampleBufferDelegate(self, queue: micQueue)
            if micSession.canAddOutput(out) { micSession.addOutput(out) }
            micOutput = out
            micWriter = StreamWriter(url: folder.appendingPathComponent("mic.m4a"), isVideo: false, fileType: .m4a, pauses: pauses)
        }
        session.commitConfiguration()
        micSession.commitConfiguration()
        if options.camera {
            capture = session
            session.startRunning()
            log("session caméra démarrée (\(Self.videoDevice(id: options.cameraDeviceID)?.localizedName ?? "?"))")
        }
        if options.mic {
            audioCapture = micSession
            micSession.startRunning()
            log("session micro démarrée")
        }
    }

    static func videoDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
    }
    static func audioDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }
    static func videoDevice(id: String) -> AVCaptureDevice? {
        if !id.isEmpty, let d = AVCaptureDevice(uniqueID: id) { return d }
        return AVCaptureDevice.default(for: .video) ?? videoDevices().first
    }
    static func audioDevice(id: String) -> AVCaptureDevice? {
        if !id.isEmpty, let d = AVCaptureDevice(uniqueID: id) { return d }
        return AVCaptureDevice.default(for: .audio) ?? audioDevices().first
    }

    var captureSession: AVCaptureSession? { capture }
    /// Durée enregistrée, pauses retranchées (le chrono se fige pendant une pause).
    var elapsed: TimeInterval { max(0, Date().timeIntervalSince(startedAt) - pauses.pausedTotal(at: hostSeconds())) }

    /// Temps écran effectif (pauses retranchées), tel que lu par l'éditeur. Pendant une pause : dernier instant connu.
    func effectiveTime() -> Double {
        guard let t0 = screenWriter.firstPTS else { return 0 }
        let now = hostSeconds()
        guard let shift = pauses.shift(for: now) else { return screenWriter.lastEffective }
        return max(0, now - t0 - shift)
    }

    func pause() { pauses.pause(at: hostSeconds()) }
    func resume() { pauses.resume(at: hostSeconds()) }
    var isPaused: Bool { pauses.isPaused }

    // MARK: - Réception des échantillons

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            guard let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let a = arr.first, let raw = a[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
            screenWriter.append(sb)
        case .audio:
            systemWriter?.append(sb)
        default: break
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === camOutput { cameraWriter?.append(sb); onCameraFrame?(sb) }
        else if output === micOutput { micWriter?.append(sb) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("SCStream arrêté: \(error)")
        onError?("La capture d'écran s'est arrêtée : \(error.localizedDescription)")
    }

    // MARK: - Arrêt

    /// Termine tous les fichiers et retourne le projet créé.
    func stop(name: String? = nil) async throws -> Project {
        if pauses.isPaused { pauses.resume(at: hostSeconds()) }
        pointer?.stop()
        if let s = stream { try? await s.stopCapture() }
        stream = nil
        capture?.stopRunning()
        capture = nil
        audioCapture?.stopRunning()
        audioCapture = nil
        // laisse partir les derniers tampons
        try? await Task.sleep(nanoseconds: 150_000_000)

        guard await screenWriter.finish(), let t0 = screenWriter.firstPTS else {
            throw RecorderError.failed("Aucune image d'écran reçue. Vérifie l'autorisation « Enregistrement de l'écran » dans Réglages Système.")
        }
        var meta = ProjectMeta(id: UUID().uuidString, name: name ?? folder.deletingPathExtension().lastPathComponent,
                               createdAt: Date(), screenFile: "screen.mov",
                               screenWidth: screenWriter.frameSize.width, screenHeight: screenWriter.frameSize.height,
                               duration: screenWriter.lastEffective)
        if let w = cameraWriter, await w.finish(), let f = w.firstPTS {
            meta.cameraFile = "camera.mov"; meta.cameraOffset = f - t0
        }
        if let w = micWriter, await w.finish(), let f = w.firstPTS {
            meta.micFile = "mic.m4a"; meta.micOffset = f - t0
        }
        if let w = systemWriter, await w.finish(), let f = w.firstPTS {
            meta.systemFile = "system.m4a"; meta.systemOffset = f - t0
        }
        // durée = plus long des flux
        meta.duration = max(meta.duration, screenWriter.lastEffective)
        let ev = pointer?.normalized(base: t0 + 0) ?? []
        if let d = try? JSONEncoder().encode(ev) { try? d.write(to: folder.appendingPathComponent("events.json")) }
        let p = Project(folder: folder, meta: meta, style: Style())
        p.save()
        return p
    }

    /// Abandon voulu par l'utilisateur : ferme l'enregistrement et met le dossier à la corbeille (récupérable).
    func discard() async {
        _ = try? await stop()
        try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
    }

    /// Abandon : ferme et garde les fichiers (jamais supprimés sans demande).
    func cancelKeepingFiles() async { _ = try? await stop() }
}
