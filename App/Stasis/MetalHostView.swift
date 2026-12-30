import QuartzCore
import StasisMedia
import SwiftUI
import UIKit

/// Host UIView for the `MetalVideoRenderer` `CAMetalLayer`.
struct MetalHostView: UIViewRepresentable {
    let renderer: MetalVideoRenderer?

    func makeUIView(context: Context) -> MetalHostUIView {
        let view = MetalHostUIView()
        view.attach(renderer: renderer)
        return view
    }

    func updateUIView(_ uiView: MetalHostUIView, context: Context) {
        uiView.attach(renderer: renderer)
    }
}

@MainActor
final class MetalHostUIView: UIView {
    private weak var renderer: MetalVideoRenderer?
    private var videoLayer: CAMetalLayer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isOpaque = true
        isUserInteractionEnabled = false
        layer.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutVideoLayer()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        layoutVideoLayer()
    }

    func attach(renderer newRenderer: MetalVideoRenderer?) {
        if renderer === newRenderer, (videoLayer != nil || newRenderer == nil) {
            layoutVideoLayer()
            return
        }

        videoLayer?.removeFromSuperlayer()
        renderer = newRenderer
        guard let newRenderer else {
            videoLayer = nil
            return
        }

        let metalLayer = newRenderer.makeLayer()
        metalLayer.frame = bounds
        layer.addSublayer(metalLayer)
        videoLayer = metalLayer
        layoutVideoLayer()
    }

    private func layoutVideoLayer() {
        guard let videoLayer else { return }
        let traitScale = traitCollection.displayScale
        let windowScale = window?.traitCollection.displayScale ?? 0
        let scale = traitScale > 0 ? traitScale : (windowScale > 0 ? windowScale : 2)

        videoLayer.contentsScale = scale
        videoLayer.frame = bounds
        videoLayer.drawableSize = CGSize(
            width: max(1, (bounds.width * scale).rounded()),
            height: max(1, (bounds.height * scale).rounded())
        )
    }
}
