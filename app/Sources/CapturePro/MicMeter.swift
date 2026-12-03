import AVFoundation
import SwiftUI

/// Mesure en direct le niveau du micro choisi (barre de modulation de la voix).
final class MicMeter: NSObject, ObservableObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    @Published var level: Double = 0      // 0...1
    private var session: AVCaptureSession?
    private let queue = DispatchQueue(label: "capturepro.micmeter")
    private var generation = 0

    func start(deviceID: String) {
        stop()
        generation += 1
        let gen = generation
        Task { @MainActor in
            guard await Permissions.ensure(.audio), gen == self.generation,
                  let dev = RecordingSession.audioDevice(id: deviceID),
                  let input = try? AVCaptureDeviceInput(device: dev) else { return }
            let s = AVCaptureSession()
            let out = AVCaptureAudioDataOutput()
            out.setSampleBufferDelegate(self, queue: self.queue)
            guard s.canAddInput(input), s.canAddOutput(out) else { return }
            s.addInput(input); s.addOutput(out)
            self.session = s
            self.queue.async { s.startRunning() }
        }
    }

    func stop() {
        generation += 1
        let s = session
        session = nil
        queue.async { s?.stopRunning() }
        DispatchQueue.main.async { self.level = 0 }
    }

    private var logged = false

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee else { return }
        var abl = AudioBufferList()
        var block: CMBlockBuffer?
        let st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sb, bufferListSizeNeededOut: nil, bufferListOut: &abl, bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &block)
        guard st == noErr, let data = abl.mBuffers.mData else {
            if !logged { logged = true; log("micro : lecture du tampon audio impossible (\(st))") }
            return
        }
        let bytes = Int(abl.mBuffers.mDataByteSize)
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        var sum = 0.0, n = 0
        if isFloat && asbd.mBitsPerChannel == 32 {
            n = bytes / 4
            let p = data.bindMemory(to: Float.self, capacity: n)
            for i in 0..<n { let v = Double(p[i]); sum += v * v }
        } else if asbd.mBitsPerChannel == 16 {
            n = bytes / 2
            let p = data.bindMemory(to: Int16.self, capacity: n)
            for i in 0..<n { let v = Double(p[i]) / 32768; sum += v * v }
        } else if !logged { logged = true; log("micro : format audio non géré (\(asbd.mBitsPerChannel) bits)") }
        guard n > 0 else { return }
        let rms = (sum / Double(n)).squareRoot()
        let db = 20 * log10(max(rms, 0.000_01))
        let lv = max(0, min(1, (db + 55) / 45))      // -55 dB … -10 dB : la voix normale remplit la barre
        DispatchQueue.main.async { self.level = max(lv, self.level * 0.7) }
    }
}

/// Barre de niveau horizontale.
struct LevelBar: View {
    let level: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(level > 0.85 ? Color.red : (level > 0.6 ? Color.yellow : Color.green))
                    .frame(width: max(3, g.size.width * level))
            }
        }
        .frame(height: 4)
    }
}
