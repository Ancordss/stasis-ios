import StasisMedia
import StasisProtocol
import SwiftUI
import UIKit

/// Transparent touch surface over the video: normalized multi-touch
/// (pointers 0..9) and two-finger scroll with `UIPanGestureRecognizer`.
struct TouchSurfaceView: UIViewRepresentable {
    let controller: SessionController
    let videoSize: CGSize

    func makeUIView(context: Context) -> TouchSurfaceUIView {
        let view = TouchSurfaceUIView()
        configure(view)
        return view
    }

    func updateUIView(_ uiView: TouchSurfaceUIView, context: Context) {
        configure(uiView)
    }

    static func dismantleUIView(_ uiView: TouchSurfaceUIView, coordinator: ()) {
        uiView.cancelActiveTouches()
    }

    private func configure(_ view: TouchSurfaceUIView) {
        view.videoSize = videoSize
        view.isInputEnabled = { [weak controller] in
            controller?.isStreaming ?? false
        }
        view.sendTouch = { [weak controller] kind, pointerID, x, y, pressure in
            controller?.touch(
                kind: kind,
                pointerID: pointerID,
                x: x,
                y: y,
                pressure: pressure
            )
        }
        view.sendScroll = { [weak controller] x, y, dx, dy in
            controller?.scroll(x: x, y: y, dx: dx, dy: dy)
        }
    }
}

@MainActor
final class TouchSurfaceUIView: UIView {
    private struct ActiveTouch {
        let pointerID: UInt8
        var x: UInt16
        var y: UInt16
        var pressure: UInt16
    }

    var videoSize = CGSize(width: 720, height: 1600)
    var isInputEnabled: () -> Bool = { false }
    var sendTouch: (InputKind, UInt8, UInt16, UInt16, UInt16) -> Void = { _, _, _, _, _ in }
    var sendScroll: (UInt16, UInt16, Int16, Int16) -> Void = { _, _, _, _ in }

    private var activeTouches: [ObjectIdentifier: ActiveTouch] = [:]
    private var scrollActive = false
    private var panStartedInsideRect = false
    private var panRecognizer: UIPanGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        addGestureRecognizer(pan)
        panRecognizer = pan
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            cancelActiveTouches()
            scrollActive = false
            panStartedInsideRect = false
        }
    }

    override func removeFromSuperview() {
        cancelActiveTouches()
        super.removeFromSuperview()
    }

    // MARK: Geometry

    private var contentRect: CGRect {
        AspectFit.contentRect(videoSize: videoSize, in: bounds.size)
    }

    private func normalized(_ point: CGPoint, in rect: CGRect) -> (x: UInt16, y: UInt16)? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        let clamped = CGPoint(
            x: min(max(point.x, rect.minX), rect.maxX),
            y: min(max(point.y, rect.minY), rect.maxY)
        )
        guard let normalized = AspectFit.normalize(point: clamped, in: rect) else { return nil }
        return (normalized.xNorm, normalized.yNorm)
    }

    private func pressure(for touch: UITouch) -> UInt16 {
        guard touch.force > 0, touch.maximumPossibleForce > 0 else { return 65535 }
        let ratio = Double(touch.force / touch.maximumPossibleForce)
        let scaled = (ratio * 65535.0).rounded()
        return UInt16(min(max(scaled, 0), 65535))
    }

    private func allocatePointerID() -> UInt8? {
        let used = Set(activeTouches.values.map { $0.pointerID })
        for candidate in UInt8(0)...UInt8(9) where !used.contains(candidate) {
            return candidate
        }
        return nil
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !scrollActive, isInputEnabled() else { return }
        let rect = contentRect
        for touch in touches {
            let key = ObjectIdentifier(touch)
            guard activeTouches[key] == nil else { continue }
            let location = touch.location(in: self)
            guard let normalized = AspectFit.normalize(point: location, in: rect) else { continue }
            guard let pointerID = allocatePointerID() else { continue }
            let pressureValue = pressure(for: touch)
            activeTouches[key] = ActiveTouch(
                pointerID: pointerID,
                x: normalized.xNorm,
                y: normalized.yNorm,
                pressure: pressureValue
            )
            sendTouch(.touchDown, pointerID, normalized.xNorm, normalized.yNorm, pressureValue)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !scrollActive, isInputEnabled() else { return }
        let rect = contentRect
        for touch in touches {
            let key = ObjectIdentifier(touch)
            guard var active = activeTouches[key] else { continue }
            guard let normalized = normalized(touch.location(in: self), in: rect) else { continue }
            let pressureValue = pressure(for: touch)
            active.x = normalized.x
            active.y = normalized.y
            active.pressure = pressureValue
            activeTouches[key] = active
            sendTouch(.touchMove, active.pointerID, normalized.x, normalized.y, pressureValue)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let rect = contentRect
        for touch in touches {
            let key = ObjectIdentifier(touch)
            guard let active = activeTouches.removeValue(forKey: key) else { continue }
            guard isInputEnabled(),
                  let normalized = normalized(touch.location(in: self), in: rect) else { continue }
            sendTouch(
                .touchUp,
                active.pointerID,
                normalized.x,
                normalized.y,
                pressure(for: touch)
            )
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelActiveTouches()
    }

    func cancelActiveTouches() {
        let touches = activeTouches.values.sorted { $0.pointerID < $1.pointerID }
        activeTouches.removeAll()
        guard isInputEnabled() else { return }
        for touch in touches {
            sendTouch(.touchCancel, touch.pointerID, touch.x, touch.y, touch.pressure)
        }
    }

    // MARK: Gestures

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let rect = contentRect
        switch gesture.state {
        case .began:
            let location = gesture.location(in: self)
            let inside = rect.width > 0 && rect.height > 0
                && location.x >= rect.minX && location.x <= rect.maxX
                && location.y >= rect.minY && location.y <= rect.maxY
            panStartedInsideRect = inside
            scrollActive = inside
            if inside {
                cancelActiveTouches()
                gesture.setTranslation(.zero, in: self)
            }
        case .changed:
            guard scrollActive, panStartedInsideRect else { return }
            emitScroll(gesture, rect: rect)
        case .ended:
            if scrollActive, panStartedInsideRect {
                emitScroll(gesture, rect: rect)
            }
            scrollActive = false
            panStartedInsideRect = false
        case .cancelled, .failed:
            scrollActive = false
            panStartedInsideRect = false
        default:
            break
        }
    }

    private func emitScroll(_ gesture: UIPanGestureRecognizer, rect: CGRect) {
        let translation = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        guard isInputEnabled() else { return }
        guard let normalized = normalized(gesture.location(in: self), in: rect) else { return }

        let dx = scrollDelta(translation.x, extent: rect.width)
        let dy = scrollDelta(translation.y, extent: rect.height)
        guard dx != 0 || dy != 0 else { return }
        sendScroll(normalized.x, normalized.y, dx, dy)
    }

    private func scrollDelta(_ value: CGFloat, extent: CGFloat) -> Int16 {
        guard extent > 0 else { return 0 }
        let ratio = value / extent
        let clamped = max(CGFloat(-1), min(CGFloat(1), ratio))
        let scaled = (Double(clamped) * 32_767.0).rounded()
        let bounded = max(-32_767.0, min(32_767.0, scaled))
        return Int16(bounded)
    }

}
