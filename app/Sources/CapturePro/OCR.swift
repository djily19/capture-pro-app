import AppKit
import Vision

enum OCR {
    /// Reconnaît le texte d'une image. `keepLineBreaks` false : tout sur une ligne par paragraphe.
    static func recognize(_ image: CGImage, keepLineBreaks: Bool) async -> String {
        await withCheckedContinuation { cont in
            let req = VNRecognizeTextRequest { req, _ in
                let obs = (req.results as? [VNRecognizedTextObservation]) ?? []
                // ordre de lecture : haut vers bas, puis gauche vers droite
                let sorted = obs.sorted {
                    let a = $0.boundingBox, b = $1.boundingBox
                    if abs(a.midY - b.midY) > min(a.height, b.height) * 0.6 { return a.midY > b.midY }
                    return a.minX < b.minX
                }
                let lines = sorted.compactMap { $0.topCandidates(1).first?.string }
                cont.resume(returning: keepLineBreaks ? lines.joined(separator: "\n") : lines.joined(separator: " "))
            }
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.recognitionLanguages = ["fr-FR", "en-US"]
            req.automaticallyDetectsLanguage = true
            DispatchQueue.global(qos: .userInitiated).async {
                do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([req]) }
                catch { cont.resume(returning: "") }
            }
        }
    }
}
