import AppKit
import CoreGraphics

/// Image en niveaux de gris, réduite en largeur seulement (les lignes restent exactes en hauteur).
struct GrayImage {
    let w: Int, h: Int
    var data: [UInt8]

    init?(_ cg: CGImage) {
        let f = max(1, cg.width / 320)
        w = max(1, cg.width / f); h = cg.height
        data = [UInt8](repeating: 0, count: w * h)
        let cs = CGColorSpaceCreateDeviceGray()
        let ok = data.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: cs,
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .low
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if !ok { return nil }
    }

    /// Colonnes utilisées pour comparer : toutes, ou seulement celles qui défilent (le reste est un fond fixe).
    var cols: [Int] = []

    func rowDiff(_ y: Int, _ other: GrayImage, _ oy: Int) -> Double {
        var s = 0
        let a = y * w, b = oy * other.w
        data.withUnsafeBufferPointer { pa in
            other.data.withUnsafeBufferPointer { pb in
                if cols.isEmpty { for x in 0..<w { s += abs(Int(pa[a + x]) - Int(pb[b + x])) } }
                else { for x in cols { s += abs(Int(pa[a + x]) - Int(pb[b + x])) } }
            }
        }
        return Double(s) / Double(cols.isEmpty ? w : cols.count)
    }

    func rowVariance(_ y: Int) -> Double {
        let a = y * w
        var mn = 255, mx = 0
        if cols.isEmpty { for x in 0..<w { let v = Int(data[a + x]); mn = min(mn, v); mx = max(mx, v) } }
        else { for x in cols { let v = Int(data[a + x]); mn = min(mn, v); mx = max(mx, v) } }
        return Double(mx - mn)
    }

    /// Colonnes qui changent entre deux images au même emplacement : le contenu qui défile.
    /// Un fond fixe (habillage, barre latérale) reste identique et fausse la recherche du décalage.
    func movingColumns(versus other: GrayImage) -> [Int] {
        var out: [Int] = []
        var y0 = 0
        let step = max(1, h / 60)
        for x in 0..<w {
            var s = 0, n = 0
            y0 = 0
            while y0 < h {
                s += abs(Int(data[y0 * w + x]) - Int(other.data[y0 * other.w + x])); n += 1
                y0 += step
            }
            if Double(s) / Double(max(1, n)) > 1.5 { out.append(x) }
        }
        return out
    }
}

/// Assemble des captures successives d'une zone qui défile en une seule grande image.
final class ScrollStitcher {
    enum Result { case first, appended(Int), noChange, noMatch, limit }

    static let maxHeight = 20_000
    private var pieces: [CGImage] = []
    private(set) var totalHeight = 0
    private var prev: CGImage?
    private var prevGray: GrayImage?
    private var footer: CGImage?

    var isEmpty: Bool { pieces.isEmpty }
    /// Nombre de morceaux assemblés (1 = seulement l'image de départ, rien n'a encore défilé).
    var pieceCount: Int { pieces.count }
    /// Dernière image assemblée : sert à démarrer la partie suivante exactement où celle-ci s'arrête.
    var lastFrame: CGImage? { prev }
    /// Dernier décalage retrouvé avec certitude : sert d'estimation quand un raccord échoue en plein défilement.
    private var lastShift = 0
    private var guessStreak = 0

    func add(_ frame: CGImage) -> Result {
        guard var g = GrayImage(frame) else { return .noMatch }
        guard let p = prev, var pg = prevGray, p.width == frame.width, p.height == frame.height else {
            if prev == nil {
                pieces = [frame]; totalHeight = frame.height
                prev = frame; prevGray = g
                return .first
            }
            return .noMatch
        }
        let h = g.h
        // fond fixe sur les côtés : on ne compare que les colonnes qui défilent (au moins un quart de la largeur)
        g.cols = []; pg.cols = []
        let moving = g.movingColumns(versus: pg)
        if moving.count >= g.w / 4 && moving.count < g.w * 95 / 100 { g.cols = moving; pg.cols = moving }
        // Image identique : plus rien à ajouter
        var same = true
        var yy = 0
        while yy < h { if g.rowDiff(yy, pg, yy) > 0.8 { same = false; break }; yy += 3 }
        if same { return .noChange }
        // Lignes identiques en haut / bas : en-têtes et pieds de page fixes
        let capStatic = h / 3
        var topStatic = 0
        while topStatic < capStatic, g.rowDiff(topStatic, pg, topStatic) < 0.8 { topStatic += 1 }
        if topStatic >= h - 2 { return .noChange }         // image identique
        var botStatic = 0
        while botStatic < capStatic, g.rowDiff(h - 1 - botStatic, pg, h - 1 - botStatic) < 0.8 { botStatic += 1 }
        let r0 = topStatic, r1 = h - botStatic         // zone défilante [r0, r1)
        let rh = r1 - r0
        guard rh > 40 else { return .noMatch }
        // Deux tentatives : bande haute (défilement modéré), puis toute la zone (défilement rapide)
        // Lignes à contraste net, réparties sur toute la hauteur (une par tranche) : une bannière animée ne les monopolise pas.
        func pickSamples(from lo: Int, to hi: Int) -> [Int] {
            let bands = 48
            let span = max(1, (hi - 1 - lo) / bands)
            var out: [Int] = []
            var y0 = lo
            while y0 < hi - 1 {
                var bestRow = -1, bestScore = 4.0
                for y in y0..<min(y0 + span, hi - 1) {
                    let sc = g.rowDiff(y, g, y + 1) + g.rowVariance(y) * 0.05
                    if sc > bestScore { bestScore = sc; bestRow = y }
                }
                if bestRow >= 0 { out.append(bestRow); out.append(bestRow + 1) }
                y0 += span
            }
            return out
        }
        /// Moyenne des erreurs sans les plus grandes (40 %) : les zones animées (pubs, vidéos) ne font pas échouer le raccord.
        func trimmed(_ e: [Double]) -> Double {
            let s = e.sorted()
            let keep = max(1, Int(Double(s.count) * 0.6))
            return s.prefix(keep).reduce(0, +) / Double(keep)
        }
        func mean(_ e: [Double]) -> Double { e.isEmpty ? .infinity : e.reduce(0, +) / Double(e.count) }
        /// Retourne (décalage, score) ; score < 4 = accepté. Raccord exact d'abord ; à défaut, raccord tolérant aux zones
        /// animées, accepté seulement s'il est net (très bon score ET sans autre décalage presque aussi bon).
        func findShift(_ samples: [Int], maxD: Int, minValid: Int) -> (Int, Double) {
            guard !samples.isEmpty else { return (0, .infinity) }
            // 1) passe grossière : une quarantaine de lignes, tous les décalages possibles
            let step = max(1, samples.count / 40)
            let coarse = stride(from: 0, to: samples.count, by: step).map { samples[$0] }
            let coarseMin = max(3, minValid * coarse.count / samples.count)
            var cands: [(d: Int, key: Double)] = []
            var errs: [Double] = []
            errs.reserveCapacity(coarse.count)
            for d in 1...max(1, maxD) {
                errs.removeAll(keepingCapacity: true)
                for r in coarse where r + d < r1 { errs.append(g.rowDiff(r, pg, r + d)) }
                if errs.count >= coarseMin { cands.append((d, trimmed(errs) + 0.3 * mean(errs))) }
            }
            cands.sort { $0.key < $1.key }
            // 2) affinage : les meilleurs candidats sont rejugés sur toutes les lignes
            var refined: [(d: Int, mean: Double, trim: Double)] = []
            for c in cands.prefix(12) {
                errs.removeAll(keepingCapacity: true)
                for r in samples where r + c.d < r1 { errs.append(g.rowDiff(r, pg, r + c.d)) }
                if errs.count < minValid { continue }
                refined.append((c.d, mean(errs), trimmed(errs)))
            }
            if let exact = refined.min(by: { $0.mean < $1.mean }), exact.mean < 4.0 { return (exact.d, exact.mean) }
            guard let t = refined.min(by: { $0.trim < $1.trim }), t.trim < 1.5 else { return (0, .infinity) }
            let rival = refined.filter { abs($0.d - t.d) > 2 }.map { $0.trim }.min() ?? .infinity
            return rival > t.trim * 3 + 1 ? (t.d, 3.99) : (0, .infinity)
        }
        let lo = r0 + rh / 12
        var (bestD, bestScore) = findShift(pickSamples(from: lo, to: r0 + Int(Double(rh) * 0.34)), maxD: Int(Double(rh) * 0.64), minValid: 6)
        if bestD == 0 || bestScore >= 4.0 {
            let wide = pickSamples(from: lo, to: r1 - rh / 12)
            (bestD, bestScore) = findShift(wide, maxD: Int(Double(rh) * 0.85), minValid: max(6, wide.count / 4))
        }
        if ProcessInfo.processInfo.environment["CP_DEBUG"] != nil { log("stitch top=\(topStatic) bot=\(botStatic) bestD=\(bestD) score=\(bestScore)") }
        if bestD > 0 && bestScore < 4.0 {
            lastShift = bestD; guessStreak = 0
        } else {
            // Pas de raccord sûr. Cas 1 : la page n'a pas bougé, seul un détail a changé (image chargée, bannière) :
            // on repart de cette image sans rien ajouter. Cas 2 : la page défile : on estime le décalage d'après le
            // précédent plutôt que de s'arrêter, car un seul échec bloquerait toute la capture (le défilement continue).
            var calm = 0, total = 0
            var y = 0
            while y < h { total += 1; if g.rowDiff(y, pg, y) <= 2.0 { calm += 1 }; y += 3 }
            if calm * 100 >= total * 88 { prev = frame; prevGray = g; return .noChange }
            guard lastShift > 0, guessStreak < 4 else { return .noMatch }
            bestD = min(lastShift, rh - 1)
            guessStreak += 1
        }
        // contenu nouveau = dernières bestD lignes de la zone défilante de la nouvelle image
        let scale = 1  // lignes exactes (seule la largeur est réduite)
        let newTop = (r1 - bestD) * scale, newBot = r1 * scale
        if totalHeight + bestD > ScrollStitcher.maxHeight { return .limit }
        // le pied de page fixe du premier cadre n'a pas sa place au milieu du résultat
        if pieces.count == 1, botStatic > 0, let f = pieces.first, f.height > botStatic,
           let trimmed = f.cropping(to: CGRect(x: 0, y: 0, width: f.width, height: f.height - botStatic)) {
            pieces[0] = trimmed; totalHeight -= botStatic
        }
        if let slice = frame.cropping(to: CGRect(x: 0, y: newTop, width: frame.width, height: newBot - newTop)) {
            pieces.append(slice)
            totalHeight += slice.height
        }
        footer = botStatic > 0 ? frame.cropping(to: CGRect(x: 0, y: h - botStatic, width: frame.width, height: botStatic)) : nil
        prev = frame; prevGray = g
        return .appended(bestD)
    }

    /// Aperçu réduit de ce qui est assemblé jusqu'ici (le bas de l'image = position actuelle).
    func preview(width: Int) -> CGImage? {
        guard let first = pieces.first, first.width > 0 else { return nil }
        let k = Double(width) / Double(first.width)
        let total = max(1, Int((Double(totalHeight) * k).rounded(.up)))
        let cs = first.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: width, height: total, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.interpolationQuality = .medium
        var y = Double(total)
        for p in pieces {
            let ph = Double(p.height) * k
            y -= ph
            c.draw(p, in: CGRect(x: 0, y: y, width: Double(width), height: ph))
        }
        return c.makeImage()
    }

    func result() -> CGImage? {
        guard let first = pieces.first else { return nil }
        var parts = pieces
        if let f = footer, totalHeight + f.height <= ScrollStitcher.maxHeight + 400 { parts.append(f) }
        let total = parts.reduce(0) { $0 + $1.height }
        let cs = first.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: first.width, height: total, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        var y = total
        for p in parts {
            y -= p.height
            c.draw(p, in: CGRect(x: 0, y: y, width: p.width, height: p.height))
        }
        return c.makeImage()
    }
}
