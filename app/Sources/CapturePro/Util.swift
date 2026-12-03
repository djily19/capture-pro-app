import AppKit
import CoreImage
import CoreMedia

extension NSColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        if s.count == 8 {
            self.init(srgbRed: CGFloat((v >> 24) & 255) / 255, green: CGFloat((v >> 16) & 255) / 255,
                      blue: CGFloat((v >> 8) & 255) / 255, alpha: CGFloat(v & 255) / 255)
        } else {
            self.init(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                      blue: CGFloat(v & 255) / 255, alpha: 1)
        }
    }
    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
}

extension CIColor {
    convenience init(hex: String) {
        let c = NSColor(hex: hex).usingColorSpace(.sRGB) ?? NSColor.black
        self.init(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: c.alphaComponent)
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
    /// Rectangle de taille `size` inscrit (aspect fit) dans self, centré.
    func aspectFit(_ size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return self }
        let s = Swift.min(width / size.width, height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: midX - w / 2, y: midY - h / 2, width: w, height: h)
    }
    /// Rectangle de taille `size` couvrant self (aspect fill), centré.
    func aspectFill(_ size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return self }
        let s = Swift.max(width / size.width, height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: midX - w / 2, y: midY - h / 2, width: w, height: h)
    }
}

func hostSeconds() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

/// Journal : écrit en arrière-plan, fichier gardé ouvert. Ouvrir le fichier à chaque ligne
/// coûtait quelques millisecondes sur le thread appelant, y compris pendant une capture.
private enum Journal {
    static let queue = DispatchQueue(label: "capture-pro.log", qos: .utility)
    static let formatter = ISO8601DateFormatter()
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/capture-pro.log")
    nonisolated(unsafe) static var handle: FileHandle?

    static func write(_ stamped: String) {
        if handle == nil {
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            handle = try? FileHandle(forWritingTo: url)
            handle?.seekToEndOfFile()
        }
        guard let h = handle else { return }
        h.write(Data(stamped.utf8))
    }
}

func log(_ s: String) {
    let line = "[capture-pro] " + s + "\n"
    FileHandle.standardError.write(Data(line.utf8))
    // journal persistant (~/Library/Logs/capture-pro.log) : utile quand l'app est lancée depuis le Finder
    let date = Date()
    Journal.queue.async { Journal.write(Journal.formatter.string(from: date) + " " + line) }
}

extension NSImage {
    var cgRep: CGImage? {
        var r = CGRect(origin: .zero, size: size)
        return cgImage(forProposedRect: &r, context: nil, hints: nil)
    }
    func pngData() -> Data? {
        guard let cg = cgRep else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
    func jpegData(quality: Double = 0.92) -> Data? {
        guard let cg = cgRep else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}

func runProcess(_ path: String, _ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    p.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (p.terminationStatus, out)
}

func alert(_ title: String, _ message: String) {
    DispatchQueue.main.async {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}
