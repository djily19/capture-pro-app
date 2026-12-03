import AVFoundation
import CoreImage
import AppKit

/// Rend en direct la caméra avec la retouche et le fond du style (aperçu avant et pendant l'enregistrement).
/// Le même code que le montage (`FrameRenderer.processedCamera`) : ce qu'on voit est ce qu'on obtient.
final class LiveCameraRenderer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let renderer = FrameRenderer()
    private let ctx = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private let lock = NSLock()
    private var _style = Style()
    private var _enabled = false
    private var busy = false
    let queue = DispatchQueue(label: "capturepro.livecam", qos: .userInteractive)
    /// Reçoit l'image traitée (appelé sur le thread principal).
    var onImage: ((CGImage) -> Void)?

    func update(style: Style, enabled: Bool) {
        lock.lock(); _style = style; _enabled = enabled; lock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        submit(sb)
    }

    func submit(_ sb: CMSampleBuffer) {
        lock.lock()
        let style = _style, on = _enabled, skip = busy
        if on && !skip { busy = true }
        lock.unlock()
        guard on, !skip, let px = CMSampleBufferGetImageBuffer(sb) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let img = self.renderer.processedCamera(CIImage(cvPixelBuffer: px), style: style)
            let cg = self.ctx.createCGImage(img, from: img.extent)
            self.lock.lock(); self.busy = false; self.lock.unlock()
            if let cg { DispatchQueue.main.async { self.onImage?(cg) } }
        }
    }
}
