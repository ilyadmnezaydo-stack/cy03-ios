import SwiftUI
import AVFoundation

/// Hosts the shared AVSampleBufferDisplayLayer inside SwiftUI.
struct PlayerLayerView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    final class Host: UIView {
        private let hosted: CALayer
        init(hosted: CALayer) {
            self.hosted = hosted
            super.init(frame: .zero)
            backgroundColor = .black
            self.layer.addSublayer(hosted)
        }
        required init?(coder: NSCoder) {
            fatalError("init(coder:) not supported")
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosted.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> Host {
        Host(hosted: layer)
    }

    func updateUIView(_ uiView: Host, context: Context) {}
}
