import SwiftUI
import Foundation
import AppKit
import AVFoundation

/// Modes de test en ligne de commande (sans interface).
enum SelfTest {
    static func exportProject(folder: URL, out: URL) {
        guard let p = Project.load(folder: folder) else { print("projet illisible"); exit(1) }
        let sem = DispatchSemaphore(value: 0)
        Task {
            do {
                let c = Composer(project: p)
                try await c.build()
                print("durée composition: \(c.duration)")
                try await c.export(to: out) { _ in }
                print("OK export -> \(out.path)")
            } catch { print("ERREUR: \(error)") }
            sem.signal()
        }
        sem.wait()
        exit(0)
    }
}

extension SelfTest {
    /// Page haute synthétique : lignes de texte variées, pour tester l'assemblage.
    static func tallPage(width: Int, height: Int) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var seed: UInt64 = 42
        func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((seed >> 33) % 1000) / 1000 }
        var y = 0
        while y < height - 30 {
            c.setFillColor(CGColor(red: rnd(), green: rnd(), blue: rnd(), alpha: 1))
            c.fill(CGRect(x: 20 + Int(rnd() * 100), y: y, width: 100 + Int(rnd() * 600), height: 18 + Int(rnd() * 12)))
            y += 40 + Int(rnd() * 20)
        }
        return c.makeImage()!
    }

    static func stitch() {
        let W = 800, H = 700, total = 3600
        let page = tallPage(width: W, height: total)
        let headerH = 80, footerH = 60
        func frame(offset: Int) -> CGImage {
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            // le CGImage a l'origine en bas : on découpe par le haut
            let crop = page.cropping(to: CGRect(x: 0, y: offset, width: W, height: H))!
            c.draw(crop, in: CGRect(x: 0, y: 0, width: W, height: H))
            if ProcessInfo.processInfo.environment["CP_ANIMATED"] != nil {
                // bannières animées : couleurs différentes à chaque image, au même endroit de l'écran
                for (bx, by) in [(250, 130), (480, 400)] {
                    c.setFillColor(CGColor(red: CGFloat.random(in: 0...1), green: CGFloat.random(in: 0...1), blue: CGFloat.random(in: 0...1), alpha: 1))
                    c.fill(CGRect(x: bx, y: by, width: 220, height: 90))
                    c.setFillColor(CGColor(red: CGFloat.random(in: 0...1), green: CGFloat.random(in: 0...1), blue: CGFloat.random(in: 0...1), alpha: 1))
                    c.fill(CGRect(x: bx + 20, y: by + 20, width: 90, height: 40))
                }
            }
            if ProcessInfo.processInfo.environment["CP_FIXED_SIDES"] != nil {
                // fond fixe de chaque côté (habillage publicitaire, position: fixed) : ne défile pas avec la page
                var sd: UInt64 = 7
                func r() -> CGFloat { sd = sd &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((sd >> 33) % 1000) / 1000 }
                var yy = 0
                while yy < H {
                    let h = 6 + Int(r() * 20)
                    c.setFillColor(CGColor(red: r(), green: r(), blue: r(), alpha: 1))
                    c.fill(CGRect(x: 0, y: yy, width: 150, height: h))
                    c.setFillColor(CGColor(red: r(), green: r(), blue: r(), alpha: 1))
                    c.fill(CGRect(x: W - 150, y: yy, width: 150, height: h))
                    yy += h
                }
            }
            c.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.4, alpha: 1))
            c.fill(CGRect(x: 0, y: H - headerH, width: W, height: headerH))     // en-tête fixe (haut)
            c.setFillColor(CGColor(red: 0.4, green: 0.1, blue: 0.1, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: W, height: footerH))               // pied fixe (bas)
            return c.makeImage()!
        }
        let st = ScrollStitcher()
        var offset = 0
        var log: [String] = []
        while offset + H <= total {
            let r = st.add(frame(offset: offset))
            log.append("\(offset): \(r)")
            offset += 300
        }
        // dernière image sans mouvement
        log.append("fin: \(st.add(frame(offset: offset - 300)))")
        print(log.joined(separator: "\n"))
        if let img = st.result() {
            print("résultat: \(img.width)x\(img.height) (attendu environ \(total - headerH * 0 ))")
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
        } else { print("aucun résultat") }
    }

    static func ocr() {
        let img = NSImage(size: NSSize(width: 900, height: 300))
        img.lockFocus()
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 900, height: 300).fill()
        ("Bonjour Abdou\nCapture d'écran Cleantium 2026" as NSString).draw(in: NSRect(x: 20, y: 60, width: 860, height: 200),
            withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
        img.unlockFocus()
        let sem = DispatchSemaphore(value: 0)
        Task {
            let t1 = await OCR.recognize(img.cgRep!, keepLineBreaks: true)
            let t2 = await OCR.recognize(img.cgRep!, keepLineBreaks: false)
            print("OCR lignes:\n\(t1)\nOCR continu: \(t2)")
            sem.signal()
        }
        sem.wait()
    }

    static func annotate(out: String) {
        let base = NSImage(size: NSSize(width: 800, height: 500))
        base.lockFocus()
        NSGradient(colors: [NSColor(hex: "#DDE6F5"), NSColor(hex: "#F5E6DD")])!.draw(in: NSRect(x: 0, y: 0, width: 800, height: 500), angle: 20)
        ("Tableau de bord Cleantium" as NSString).draw(at: NSPoint(x: 40, y: 420), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 34)])
        ("Mot de passe : 123456" as NSString).draw(at: NSPoint(x: 40, y: 300), withAttributes: [.font: NSFont.systemFont(ofSize: 28)])
        base.unlockFocus()
        let doc = AnnotationDoc(image: base)
        doc.annotations = [
            Annotation(kind: .arrow, p1: CGPoint(x: 100, y: 400), p2: CGPoint(x: 330, y: 200), color: .systemRed, lineWidth: 6),
            Annotation(kind: .rect, p1: CGPoint(x: 30, y: 60), p2: CGPoint(x: 420, y: 130), color: .systemBlue, lineWidth: 4),
            Annotation(kind: .blur, p1: CGPoint(x: 300, y: 170), p2: CGPoint(x: 560, y: 215), color: .black, lineWidth: 1),
            { var a = Annotation(kind: .text, p1: CGPoint(x: 460, y: 300), p2: .zero, color: .systemGreen, lineWidth: 4); a.text = "Ici !"; a.fontSize = 40; return a }(),
            { var a = Annotation(kind: .number, p1: CGPoint(x: 700, y: 100), p2: .zero, color: .systemOrange, lineWidth: 5); a.number = 1; return a }(),
        ]
        doc.crop = CGRect(x: 0, y: 20, width: 780, height: 460)
        doc.bg.enabled = true
        let img = doc.renderFinal()
        try? img.pngData()?.write(to: URL(fileURLWithPath: out))
        print("annoté: \(img.size) -> \(out)")
    }
}

extension SelfTest {
    /// Alimente StreamWriter avec une vidéo existante dont les horodatages sont décalés (horloge hôte simulée) et une pause.
    static func writer(video: String, outDir: String) {
        let pauses = PauseTracker()
        let base = 5000.0
        pauses.pause(at: base + 2.0)
        pauses.resume(at: base + 3.0)
        let out = URL(fileURLWithPath: outDir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let w = StreamWriter(url: out.appendingPathComponent("w_screen.mov"), isVideo: true, fileType: .mov, pauses: pauses)
        w.videoSize = CGSize(width: 1440, height: 900)
        let asset = AVURLAsset(url: URL(fileURLWithPath: video))
        let sem = DispatchSemaphore(value: 0)
        Task {
            do {
                let track = try await asset.loadTracks(withMediaType: .video).first!
                let reader = try AVAssetReader(asset: asset)
                let o = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                reader.add(o); reader.startReading()
                var n = 0, kept = 0
                while let sb = o.copyNextSampleBuffer() {
                    n += 1
                    var timing = CMSampleTimingInfo()
                    CMSampleBufferGetSampleTimingInfo(sb, at: 0, timingInfoOut: &timing)
                    timing.presentationTimeStamp = CMTimeAdd(timing.presentationTimeStamp, CMTime(seconds: base, preferredTimescale: 90000))
                    var out: CMSampleBuffer?
                    CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &out)
                    if let s = out {
                        let before = w.lastEffective
                        w.append(s)
                        if w.lastEffective != before || n == 1 { kept += 1 }
                    }
                    try? await Task.sleep(nanoseconds: 2_000_000)
                }
                let ok = await w.finish()
                print("images lues: \(n), gardées: \(kept), fichier ok: \(ok), durée écrite: \(w.lastEffective)")
            } catch { print("ERREUR \(error)") }
            sem.signal()
        }
        sem.wait()
    }

    /// Test réel : fenêtre avec du texte qui défile en continu (positions fractionnaires), capturée par le flux comme
    /// la vraie capture défilante, puis assemblée.
    static func live(out: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard CGPreflightScreenCaptureAccess() else { print("pas d'autorisation d'enregistrement d'écran pour ce processus"); exit(1) }
        let screen = NSScreen.main!
        let frame = NSRect(x: screen.frame.minX + 120, y: screen.frame.midY - 250, width: 700, height: 500)
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.level = .floating
        let scroll = NSScrollView(frame: NSRect(origin: .zero, size: frame.size))
        scroll.hasVerticalScroller = false
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 100))
        tv.isEditable = false
        tv.font = .systemFont(ofSize: 15)
        tv.textContainerInset = NSSize(width: 20, height: 20)
        var text = ""
        for i in 1...160 { text += "Ligne \(i) : le défilement doit être suivi sans trou ni doublon, paragraphe \(i * 7 % 13) \(String(repeating: "abc ", count: i % 9))\n" }
        tv.string = text
        tv.isVerticallyResizable = true
        tv.textContainer?.widthTracksTextView = true
        tv.sizeToFit()
        scroll.documentView = tv
        win.contentView = scroll
        win.orderFrontRegardless()
        let docH = tv.frame.height
        print("document: \(Int(docH)) pt")
        let clip = scroll.contentView
        var y: CGFloat = 0
        var speed: CGFloat = 7.3          // pt par tick à 60 Hz
        var ticks = 0
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            ticks += 1
            if ticks > 60 { y = min(docH - frame.height, y + speed) }          // 1 s d'attente puis défilement
            if ticks % 120 == 0 { speed = speed > 20 ? 7.3 : speed * 1.7 }       // accélère par paliers
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
        }
        RunLoop.main.add(timer, forMode: .common)
        let grabber = AreaGrabber()
        let st = ScrollStitcher()
        Task {
            do { try await grabber.start(screen: screen, rect: frame, excludeOwn: false) } catch { print("flux: \(error)"); exit(1) }
            var counts: [String: Int] = [:]
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 30, y < docH - frame.height - 1 || ticks < 100 {
                if let f = grabber.takeNew() {
                    let r = st.add(f)
                    let k: String
                    switch r { case .first: k = "first"; case .appended: k = "appended"; case .noChange: k = "noChange"; case .noMatch: k = "noMatch"; case .limit: k = "limit" }
                    counts[k, default: 0] += 1
                } else { try? await Task.sleep(nanoseconds: 15_000_000) }
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            while let f = grabber.takeNew() { _ = st.add(f) }
            await grabber.stop()
            print("résultats: \(counts)")
            let scale = screen.backingScaleFactor
            if let img = st.result() {
                print("assemblé: \(img.width)x\(img.height) px, attendu ≈ \(Int((docH) * scale)) px")
                let rep = NSBitmapImageRep(cgImage: img)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            } else { print("aucun résultat") }
            exit(0)
        }
        app.run()
    }

    /// Enregistre 5 s d'écran + caméra comme l'app, puis affiche ce qui a été écrit.
    static func record(deviceName: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        print("caméras :")
        for d in RecordingSession.videoDevices() { print("  - \(d.localizedName) | \(d.uniqueID) | \(d.deviceType.rawValue)") }
        print("autorisation caméra:", AVCaptureDevice.authorizationStatus(for: .video).rawValue, "écran:", CGPreflightScreenCaptureAccess())
        let dev = RecordingSession.videoDevices().first { deviceName.isEmpty || $0.localizedName.contains(deviceName) }
        Task {
            guard await Permissions.ensure(.video) else { print("caméra refusée"); exit(1) }
            if ProcessInfo.processInfo.environment["CP_PREVIEW"] != nil, let d = dev, let input = try? AVCaptureDeviceInput(device: d) {
                // même séquence que l'app : aperçu direct de la caméra, arrêté juste avant l'enregistrement
                let ps = AVCaptureSession()
                ps.addInput(input)
                ps.startRunning()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                ps.stopRunning(); ps.inputs.forEach { ps.removeInput($0) }
                print("aperçu arrêté")
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            var o = RecordingOptions()
            o.mic = ProcessInfo.processInfo.environment["CP_MIC"] != nil; o.systemAudio = ProcessInfo.processInfo.environment["CP_SYS"] != nil; o.camera = true; o.cameraDeviceID = dev?.uniqueID ?? ""
            let rs = RecordingSession(target: .display(NSScreen.main!), options: o)
            do {
                try await rs.start()
                print("démarré avec :", dev?.localizedName ?? "défaut")
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let p = try await rs.stop()
                print("projet:", p.folder.path)
                print("cameraFile:", p.meta.cameraFile ?? "AUCUN", "offset:", p.meta.cameraOffset, "durée:", p.meta.duration)
            } catch { print("erreur:", error) }
            exit(0)
        }
        app.run()
    }

    /// Rend la barre d'options hors écran avant/après un changement de zone : le chiffre doit changer.
    static func toolbar(outPrefix: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let model = RegionModel(rect: CGRect(x: 100, y: 100, width: 861, height: 607), canResize: true,
                                screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let host = NSHostingView(rootView: RecordToolbarView(meter: MicMeter(), region: model, scale: 2, onChoice: { _ in }, onSettings: {}))
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        win.orderFrontRegardless()
        func snap(_ name: String) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: outPrefix + name + ".png"))
        }
        snap("_avant")
        model.resize(toWidth: 1920, height: 1080)
        print("rect après:", model.rect)
        snap("_apres")
        exit(0)
    }

    /// Simule un glisser sur la poignée de la fenêtre du sujet : agrandir puis réduire.
    static func resize() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var st = Style()
        for shape in [AvatarShape.rounded, .circle] {
            st.shape = shape
            let p = CameraPreviewPanel(near: CGRect(x: 300, y: 300, width: 1000, height: 700), style: st)
            guard let host = p.panel.contentView as? SubjectHostView else { print("pas d'hôte"); exit(1) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            host.layoutSubtreeIfNeeded()
            let primaryH = NSScreen.screens.first!.frame.height
            func warp(_ x: CGFloat, _ yAppKit: CGFloat) { CGWarpMouseCursorPosition(CGPoint(x: x, y: primaryH - yAppKit)); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            func event(_ type: NSEvent.EventType, _ loc: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: loc, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: p.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            func drag(by dx: CGFloat, _ dy: CGFloat, label: String) {
                let g = host.grip.frame
                let gw = NSPoint(x: g.midX, y: g.midY)                                   // dans la vue (= fenêtre)
                let screenStart = NSPoint(x: p.panel.frame.minX + gw.x, y: p.panel.frame.minY + gw.y)
                warp(screenStart.x, screenStart.y)
                host.mouseDown(with: event(.leftMouseDown, gw))
                warp(screenStart.x + dx, screenStart.y + dy)
                host.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: gw.x + dx, y: gw.y + dy)))
                host.mouseUp(with: event(.leftMouseUp, NSPoint(x: gw.x + dx, y: gw.y + dy)))
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                print("\(shape) \(label): hauteur \(Int(p.panel.frame.height)) pt")
            }
            print("\(shape) départ: hauteur \(Int(p.panel.frame.height)) pt, poignée \(host.grip.frame)")
            drag(by: 60, -60, label: "agrandir")
            drag(by: -100, 100, label: "réduire")
            p.close()
        }
        exit(0)
    }
}
