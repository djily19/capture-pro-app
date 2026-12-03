import Foundation
import Network
import AppKit
import AVFoundation

/// Petit serveur HTTP local (127.0.0.1 uniquement) qui reçoit les captures et enregistrements de l'extension Chrome.
final class LocalServer {
    static let shared = LocalServer()
    static let port: UInt16 = 17382
    private var listener: NWListener?
    private(set) var isRunning = false
    private var sessions: [String: URL] = [:]       // identifiant -> dossier du projet en cours
    private let lock = NSLock()

    func start() {
        guard !isRunning else { return }
        let params = NWParameters.tcp
        // lié à 127.0.0.1 uniquement : invisible depuis le réseau
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: LocalServer.port)!)
        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] st in
                switch st {
                case .ready: self?.isRunning = true
                case .failed(let e): log("serveur local: \(e)"); self?.isRunning = false
                default: break
                }
            }
            l.start(queue: .global(qos: .userInitiated))
            listener = l
        } catch { log("serveur local impossible: \(error)") }
    }

    func stop() { listener?.cancel(); listener = nil; isRunning = false }

    private func accept(_ c: NWConnection) {
        let conn = HTTPConn(connection: c, server: self)
        conn.start()
    }

    // MARK: - Sessions d'enregistrement Chrome

    func newSession() -> (String, URL) {
        let id = UUID().uuidString
        let name = "Enregistrement Chrome \(Fmt.stamp()).cpproj"
        let folder = AppSettings.shared.projectsFolder.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        lock.lock(); sessions[id] = folder; lock.unlock()
        return (id, folder)
    }

    func folder(for id: String) -> URL? { lock.lock(); defer { lock.unlock() }; return sessions[id] }
    func end(_ id: String) { lock.lock(); sessions[id] = nil; lock.unlock() }
}

private struct HTTPRequest {
    var method = "", path = "", query: [String: String] = [:]
    var headers: [String: String] = [:]
    var contentLength = 0
}

private final class HTTPConn {
    let c: NWConnection
    unowned let server: LocalServer
    private var buffer = Data()
    private var req: HTTPRequest?
    private var received = 0
    private var memBody = Data()
    private var file: FileHandle?
    private var fileURL: URL?
    private var sessionID: String?
    private var kind = ""
    private var done = false

    init(connection: NWConnection, server: LocalServer) { c = connection; self.server = server }

    func start() {
        c.start(queue: .global(qos: .userInitiated))
        read()
    }

    private func read() {
        // capture forte volontaire : la connexion vit tant qu'elle lit, puis se libère
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, isDone, err in
            let s = self
            if let d = data, !d.isEmpty { s.consume(d) }
            if s.done { return }
            if isDone || err != nil { s.c.cancel(); return }
            s.read()
        }
    }

    private func consume(_ d: Data) {
        if req == nil {
            buffer.append(d)
            guard let r = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > 64 * 1024 { respond(431, ["error": "en-têtes trop longs"]) }
                return
            }
            let head = String(data: buffer[..<r.lowerBound], encoding: .utf8) ?? ""
            let rest = buffer[r.upperBound...]
            buffer = Data()
            guard let parsed = parse(head) else { respond(400, ["error": "requête invalide"]); return }
            req = parsed
            guard validate(parsed) else { return }
            if !prepareSink(parsed) { return }
            if !rest.isEmpty { body(Data(rest)) } else if parsed.contentLength == 0 { complete() }
        } else {
            body(d)
        }
    }

    private func parse(_ head: String) -> HTTPRequest? {
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let p = first.split(separator: " ")
        guard p.count >= 2 else { return nil }
        var r = HTTPRequest()
        r.method = String(p[0])
        let target = String(p[1])
        if let q = target.firstIndex(of: "?") {
            r.path = String(target[..<q])
            for kv in target[target.index(after: q)...].split(separator: "&") {
                let pair = kv.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { r.query[String(pair[0])] = String(pair[1]).removingPercentEncoding ?? String(pair[1]) }
            }
        } else { r.path = target }
        for l in lines.dropFirst() {
            if let i = l.firstIndex(of: ":") {
                r.headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        r.contentLength = Int(r.headers["content-length"] ?? "0") ?? 0
        return r
    }

    /// Seule l'extension Chrome (origine chrome-extension://) et l'hôte local sont acceptés.
    private func validate(_ r: HTTPRequest) -> Bool {
        let host = r.headers["host"] ?? ""
        guard host == "127.0.0.1:\(LocalServer.port)" || host == "localhost:\(LocalServer.port)" else {
            respond(403, ["error": "hôte refusé"]); return false
        }
        let origin = r.headers["origin"] ?? ""
        if r.method == "OPTIONS" { respond(204, nil); return false }
        guard origin.hasPrefix("chrome-extension://") else { respond(403, ["error": "origine refusée"]); return false }
        return true
    }

    private func prepareSink(_ r: HTTPRequest) -> Bool {
        switch (r.method, r.path) {
        case ("GET", "/ping"): complete(); return false
        case ("POST", "/capture"):
            fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("cp-\(UUID().uuidString).png")
        case ("POST", "/recording/upload"):
            guard let sid = r.query["session"], let folder = server.folder(for: sid), let k = r.query["kind"],
                  ["screen", "camera", "mic"].contains(k) else { respond(400, ["error": "session ou type invalide"]); return false }
            sessionID = sid; kind = k
            fileURL = folder.appendingPathComponent("\(k)-chrome.mp4")
        case ("POST", "/recording/start"), ("POST", "/recording/finish"): break
        default: respond(404, ["error": "inconnu"]); return false
        }
        if let u = fileURL {
            FileManager.default.createFile(atPath: u.path, contents: nil)
            file = try? FileHandle(forWritingTo: u)
        }
        return true
    }

    private func body(_ d: Data) {
        guard let r = req else { return }
        received += d.count
        if let f = file { try? f.write(contentsOf: d) } else {
            if memBody.count + d.count > 8 * 1024 * 1024 { respond(413, ["error": "trop gros"]); return }
            memBody.append(d)
        }
        if received >= r.contentLength { complete() }
    }

    private func complete() {
        guard let r = req, !done else { return }
        try? file?.close()
        switch (r.method, r.path) {
        case ("GET", "/ping"): respond(200, ["ok": true, "app": "capture-pro"])
        case ("POST", "/capture"):
            guard let u = fileURL, let img = NSImage(contentsOf: u) else { respond(400, ["error": "image illisible"]); return }
            DispatchQueue.main.async {
                CaptureFlow.shared.finish(image: img, prefix: "Capture web")
                try? FileManager.default.removeItem(at: u)
            }
            respond(200, ["ok": true])
        case ("POST", "/recording/start"):
            let (id, _) = server.newSession()
            respond(200, ["ok": true, "session": id])
        case ("POST", "/recording/upload"):
            respond(200, ["ok": true])
        case ("POST", "/recording/finish"):
            guard let sid = r.query["session"], let folder = server.folder(for: sid) else { respond(400, ["error": "session inconnue"]); return }
            let info = (try? JSONSerialization.jsonObject(with: memBody)) as? [String: Any] ?? [:]
            Task {
                do {
                    let p = try await ChromeImport.makeProject(folder: folder, info: info)
                    server.end(sid)
                    DispatchQueue.main.async { VideoEditorWindow.show(project: p) }
                    self.respond(200, ["ok": true])
                } catch { self.respond(500, ["error": error.localizedDescription]) }
            }
        default: respond(404, ["error": "inconnu"])
        }
    }

    private func respond(_ code: Int, _ json: [String: Any]?) {
        guard !done else { return }
        done = true
        let origin = req?.headers["origin"] ?? ""
        var body = Data()
        if let j = json, let d = try? JSONSerialization.data(withJSONObject: j) { body = d }
        let reason = [200: "OK", 204: "No Content", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 413: "Payload Too Large", 431: "Header Too Large", 500: "Internal Server Error"][code] ?? "OK"
        var head = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if origin.hasPrefix("chrome-extension://") {
            head += "Access-Control-Allow-Origin: \(origin)\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type\r\nAccess-Control-Allow-Private-Network: true\r\nVary: Origin\r\n"
        }
        head += "\r\n"
        var out = Data(head.utf8); out.append(body)
        c.send(content: out, completion: .contentProcessed { [weak self] _ in self?.c.cancel() })
    }
}

/// Transforme les fichiers reçus de l'extension en projet capture-pro.
enum ChromeImport {
    static func makeProject(folder: URL, info: [String: Any]) async throws -> Project {
        let fm = FileManager.default
        let screenURL = folder.appendingPathComponent("screen-chrome.mp4")
        guard fm.fileExists(atPath: screenURL.path) else {
            throw RecorderError.failed("L'extension n'a pas envoyé la vidéo de l'onglet.")
        }
        let asset = AVURLAsset(url: screenURL)
        let dur = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RecorderError.failed("Vidéo illisible.") }
        let size = try await track.load(.naturalSize)
        func off(_ key: String) -> Double {
            guard let s = info["screenStartMs"] as? Double, let o = info[key] as? Double else { return 0 }
            return (o - s) / 1000
        }
        var meta = ProjectMeta(id: UUID().uuidString, name: folder.deletingPathExtension().lastPathComponent, createdAt: Date(),
                               screenFile: "screen-chrome.mp4", screenWidth: size.width, screenHeight: size.height, duration: dur, source: "chrome")
        // le son de l'onglet est dans la piste audio du fichier écran
        if let _ = try await asset.loadTracks(withMediaType: .audio).first {
            meta.systemFile = "screen-chrome.mp4"; meta.systemOffset = 0
        }
        if fm.fileExists(atPath: folder.appendingPathComponent("camera-chrome.mp4").path) {
            meta.cameraFile = "camera-chrome.mp4"; meta.cameraOffset = off("cameraStartMs")
        }
        if fm.fileExists(atPath: folder.appendingPathComponent("mic-chrome.mp4").path) {
            meta.micFile = "mic-chrome.mp4"; meta.micOffset = off("micStartMs")
        }
        if let evs = info["events"] as? [[String: Any]] {
            let list: [PointerEvent] = evs.compactMap { e in
                guard let t = e["t"] as? Double, let x = e["x"] as? Double, let y = e["y"] as? Double, let k = e["kind"] as? String else { return nil }
                return PointerEvent(t: t, x: x, y: y, kind: k)
            }
            if let d = try? JSONEncoder().encode(list) { try? d.write(to: folder.appendingPathComponent("events.json")) }
        }
        var style = Style()
        if meta.cameraFile == nil { style.avatarSource = .none; style.layout = .screenOnly }
        let p = Project(folder: folder, meta: meta, style: style)
        p.save()
        return p
    }
}

enum ExtensionInstaller {
    /// Dossier de l'extension, copié à un emplacement stable (Application Support).
    @discardableResult
    static func prepare() -> URL {
        let fm = FileManager.default
        let dest = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("capture-pro/chrome-extension", isDirectory: true)
        var src = Bundle.main.resourceURL?.appendingPathComponent("chrome-extension")
        if src == nil || !fm.fileExists(atPath: src!.path) {
            // exécution hors du paquet .app : dossier du dépôt
            src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("chrome-extension")
        }
        if let s = src, fm.fileExists(atPath: s.path) {
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let items = try? fm.contentsOfDirectory(at: s, includingPropertiesForKeys: nil) {
                try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
                for it in items {
                    let target = dest.appendingPathComponent(it.lastPathComponent)
                    try? fm.removeItem(at: target)
                    try? fm.copyItem(at: it, to: target)
                }
            }
        }
        return dest
    }
}
