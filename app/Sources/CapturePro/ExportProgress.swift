import AppKit
import SwiftUI

final class ExportProgressModel: ObservableObject {
    @Published var value: Double = 0
}

struct ExportProgressView: View {
    @ObservedObject var m: ExportProgressModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Export de la vidéo…").font(.headline)
                Spacer()
                Text("\(Int(m.value * 100)) %").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            }
            // barre dessinée à la main : la fenêtre ne prend jamais le focus, une ProgressView y resterait grise
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(Color.blue).frame(width: geo.size.width * m.value)
                }
            }
            .frame(height: 8)
            .animation(.linear(duration: 0.2), value: m.value)
        }
        .padding(16)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Fenêtre flottante qui suit l'export d'une vidéo lancé depuis l'aperçu, sans éditeur ouvert.
@MainActor
final class ExportProgressPanel {
    private static var open: [ExportProgressPanel] = []

    private let model = ExportProgressModel()
    private let panel: NSPanel

    init() {
        let host = NSHostingView(rootView: ExportProgressView(m: model))
        let size = host.fittingSize
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        // en haut au centre ; plusieurs exports simultanés s'empilent vers le bas
        if let screen = NSScreen.main?.visibleFrame {
            let y = screen.maxY - 24 - size.height - CGFloat(Self.open.count) * (size.height + 10)
            panel.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: y))
        }
        Self.open.append(self)
        panel.orderFrontRegardless()
    }

    func update(_ value: Double) { model.value = min(1, max(0, value)) }

    func close() {
        panel.orderOut(nil)
        Self.open.removeAll { $0 === self }
    }
}
