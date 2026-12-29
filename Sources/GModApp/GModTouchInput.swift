import Foundation
import GModEngine

#if canImport(SwiftUI)
import SwiftUI
#endif

#if canImport(SwiftUI) && canImport(UIKit)
import UIKit
#endif

/// Derma expects wheel notches. Keep sub-notch trackpad movement during
/// one pan, and never share a remainder between two different menu owners.
struct GModMenuWheelState: Sendable {
    private var remainder = 0.0
    mutating func reset() { remainder = 0 }
    mutating func consume(points: Double) -> Double? {
        guard points.isFinite else { return nil }
        remainder += points / 32
        let notches = remainder.rounded(.towardZero)
        remainder -= notches
        return notches == 0 ? nil : max(-8, min(8, notches))
    }
}

struct GModTouchSample: Sendable, Equatable {
    let x: Double
    let y: Double
    let viewWidth: Double
    let viewHeight: Double
    let phase: GMLuaPointerPhase
    let timestamp: TimeInterval
    var button: GMLuaPointerButton = .primary
}

/// Wait only on a direct C-menu touch. A drag starts at its original
/// coordinate and a two-finger scroll never presses an underlying control.
struct GModContextPress {
    private(set) var pending: GModTouchSample?
    mutating func begin(_ sample: GModTouchSample) { pending = sample }
    mutating func resolve(_ sample: GModTouchSample, held: Bool = false) -> GModTouchSample? {
        guard var start = pending else { return nil }
        if sample.phase == .cancelled { pending = nil; return nil }
        let stationary = hypot(sample.x - start.x, sample.y - start.y) <= 9
        if stationary && !held && sample.phase == .moved { return nil }
        pending = nil
        if stationary && (held || sample.timestamp - start.timestamp >= 0.45) {
            start.button = .secondary
        }
        return start
    }
}

/// A single-touch lifecycle shared by the UIKit bridge and the pure control
/// reducers. Closing the lifecycle before invoking a handler makes terminal
/// delivery idempotent even when that handler synchronously removes the view.
struct GModSingleTouchLifecycle: Sendable, Equatable {
    private(set) var isActive = false

    mutating func accept(_ phase: GMLuaPointerPhase) -> Bool {
        switch phase {
        case .began:
            guard !isActive else { return false }
            isActive = true
            return true
        case .moved:
            return isActive
        case .ended, .cancelled:
            guard isActive else { return false }
            isActive = false
            return true
        case .scroll:
            return false
        }
    }
}

struct GModJoystickTouchOutput: Sendable, Equatable {
    let offsetX: Double
    let offsetY: Double
    let forward: Float
    let side: Float

    static let zero = GModJoystickTouchOutput(
        offsetX: 0,
        offsetY: 0,
        forward: 0,
        side: 0
    )
}

/// Pure joystick state keeps visual and submitted axes on the same lifecycle.
/// A real UIKit cancellation therefore produces exactly one zero output.
struct GModJoystickTouchState: Sendable, Equatable {
    private var lifecycle = GModSingleTouchLifecycle()
    private(set) var output = GModJoystickTouchOutput.zero

    /// Thumb travel is radial. Applying the response to X and Y separately
    /// makes even a fully extended diagonal stick command a slow walk.
    static func movementAxis(_ raw: Double) -> Float {
        guard raw.isFinite else { return 0 }
        let magnitude = min(1, max(0, (abs(raw) - 0.10) / 0.80))
        return Float(magnitude * (raw < 0 ? -1 : 1))
    }

    var isTracking: Bool { lifecycle.isActive }

    mutating func consume(
        _ sample: GModTouchSample,
        radius: Double
    ) -> GModJoystickTouchOutput? {
        switch sample.phase {
        case .began, .moved:
            guard sample.x.isFinite, sample.y.isFinite,
                  sample.viewWidth.isFinite, sample.viewHeight.isFinite,
                  radius.isFinite, radius > 0,
                  lifecycle.accept(sample.phase) else {
                return nil
            }
            var dx = sample.x - sample.viewWidth * 0.5
            var dy = sample.y - sample.viewHeight * 0.5
            let length = (dx * dx + dy * dy).squareRoot()
            guard length.isFinite else { return nil }
            let magnitude = Self.movementAxis(length / radius)
            let divisor = min(radius, length)
            if length > radius {
                let scale = radius / length
                dx *= scale
                dy *= scale
            }
            output = GModJoystickTouchOutput(
                offsetX: dx,
                offsetY: dy,
                forward: divisor > 0 ? Float(-dy / divisor) * magnitude : 0,
                side: divisor > 0 ? Float(dx / divisor) * magnitude : 0
            )
            return output
        case .ended, .cancelled:
            guard lifecycle.accept(sample.phase) else { return nil }
            output = .zero
            return output
        case .scroll:
            return nil
        }
    }
}

struct GModLookTouchDelta: Sendable, Equatable {
    let x: Float
    let y: Float
}

/// Tracks the prior absolute touch point instead of relying on SwiftUI's drag
/// translation. Cancellation clears it, so the next gesture cannot inherit a
/// stale delta origin.
struct GModLookTouchState: Sendable, Equatable {
    private var lifecycle = GModSingleTouchLifecycle()
    private var priorX: Double?
    private var priorY: Double?

    var isTracking: Bool { lifecycle.isActive }
    var hasPriorLocation: Bool { priorX != nil && priorY != nil }

    mutating func reset() {
        lifecycle = GModSingleTouchLifecycle()
        priorX = nil
        priorY = nil
    }

    mutating func consume(
        _ sample: GModTouchSample
    ) -> GModLookTouchDelta? {
        switch sample.phase {
        case .began:
            guard sample.x.isFinite, sample.y.isFinite,
                  lifecycle.accept(.began) else {
                return nil
            }
            priorX = sample.x
            priorY = sample.y
            return nil
        case .moved:
            guard sample.x.isFinite, sample.y.isFinite,
                  lifecycle.accept(.moved),
                  let priorX, let priorY else {
                return nil
            }
            let delta = GModLookTouchDelta(
                x: Float(sample.x - priorX),
                y: Float(sample.y - priorY)
            )
            self.priorX = sample.x
            self.priorY = sample.y
            guard delta.x != 0 || delta.y != 0 else { return nil }
            return delta
        case .ended, .cancelled:
            guard lifecycle.accept(sample.phase) else { return nil }
            priorX = nil
            priorY = nil
            return nil
        case .scroll:
            return nil
        }
    }
}

#if canImport(UIKit)
@MainActor
struct GModTouchInputBridge: UIViewRepresentable {
    var menuPointer = false
    var contextPress = false
    let onTouch: (GModTouchSample) -> Void

    func makeUIView(context: Context) -> GModSingleTouchCaptureView {
        let view = GModSingleTouchCaptureView()
        if menuPointer { view.enableMenuPointer(contextPress: contextPress) }
        view.onTouch = onTouch
        return view
    }

    func updateUIView(
        _ uiView: GModSingleTouchCaptureView,
        context: Context
    ) {
        uiView.onTouch = onTouch
    }

    static func dismantleUIView(
        _ uiView: GModSingleTouchCaptureView,
        coordinator: Void
    ) {
        uiView.cancelActiveTouch(
            timestamp: ProcessInfo.processInfo.systemUptime
        )
        uiView.onTouch = nil
    }
}

@MainActor
final class GModSingleTouchCaptureView: UIView {
    var onTouch: ((GModTouchSample) -> Void)?

    private var lifecycle = GModSingleTouchLifecycle()
    private var activeTouch: UITouch?
    private var wheel = GModMenuWheelState()
    private var isMenuPointer = false
    private var scrolling = false
    private var lastX: Double = 0
    private var lastY: Double = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
    }

    private var contextPress = false
    private var menuPress = GModContextPress()
    private var hold: Task<Void, Never>?
    private var pressedButton = GMLuaPointerButton.primary

    func enableMenuPointer(contextPress: Bool = false) {
        self.contextPress = contextPress
        guard !isMenuPointer else { return }
        isMenuPointer = true
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleMenuPan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(pan)

        let trackpad = UIPanGestureRecognizer(target: self, action: #selector(handleMenuPan(_:)))
        trackpad.allowedTouchTypes = []
        trackpad.allowedScrollTypesMask = .all
        addGestureRecognizer(trackpad)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleMenuHover(_:))))
    }

    @objc private func handleMenuHover(_ hover: UIHoverGestureRecognizer) {
        guard activeTouch == nil, !scrolling,
              hover.state == .began || hover.state == .changed else { return }
        sendMenuEvent(hover.location(in: self), phase: .moved)
    }

    @objc private func handleMenuPan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            scrolling = true
            wheel.reset()
            cancelActiveTouch(timestamp: ProcessInfo.processInfo.systemUptime)
        case .changed: break
        default:
            scrolling = false
            wheel.reset()
            return
        }
        let delta = Double(pan.translation(in: self).y)
        pan.setTranslation(.zero, in: self)
        guard let ticks = wheel.consume(points: delta) else { return }
        sendMenuEvent(pan.location(in: self), phase: .scroll(delta: ticks))
    }

    private func sendMenuEvent(_ point: CGPoint, phase: GMLuaPointerPhase) {
        onTouch?(.init(x: Double(point.x), y: Double(point.y),
            viewWidth: Double(bounds.width), viewHeight: Double(bounds.height),
            phase: phase, timestamp: ProcessInfo.processInfo.systemUptime))
    }

    override func touchesBegan(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        if isMenuPointer && (scrolling || touches.count > 1 || activeTouch != nil) {
            cancelActiveTouch(timestamp: event?.timestamp ?? ProcessInfo.processInfo.systemUptime)
            return
        }
        guard activeTouch == nil,
              let touch = touches.first,
              lifecycle.accept(.began) else {
            return
        }
        activeTouch = touch
        pressedButton = isMenuPointer && event?.buttonMask.contains(.secondary) == true ? .secondary : .primary
        emit(touch, phase: .began, event: event)
    }

    override func touchesMoved(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        guard let touch = matchingActiveTouch(in: touches),
              lifecycle.accept(.moved) else {
            return
        }
        emit(touch, phase: .moved, event: event)
    }

    override func touchesEnded(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        finishActiveTouch(in: touches, phase: .ended, event: event)
    }

    override func touchesCancelled(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        finishActiveTouch(in: touches, phase: .cancelled, event: event)
    }

    func cancelActiveTouch(timestamp: TimeInterval) {
        guard lifecycle.accept(.cancelled) else {
            activeTouch = nil
            return
        }
        activeTouch = nil
        let sample = GModTouchSample(
            x: lastX,
            y: lastY,
            viewWidth: Double(bounds.width),
            viewHeight: Double(bounds.height),
            phase: .cancelled,
            timestamp: timestamp
        )
        deliver(sample, direct: false)
    }

    private func matchingActiveTouch(
        in touches: Set<UITouch>
    ) -> UITouch? {
        guard let activeTouch else { return nil }
        return touches.first(where: { $0 === activeTouch })
    }

    private func finishActiveTouch(
        in touches: Set<UITouch>,
        phase: GMLuaPointerPhase,
        event: UIEvent?
    ) {
        guard let touch = matchingActiveTouch(in: touches) else { return }
        let point = touch.location(in: self)
        lastX = Double(point.x)
        lastY = Double(point.y)

        // Clear before the callback: it may synchronously dismantle this view.
        activeTouch = nil
        guard lifecycle.accept(phase) else { return }
        deliver(GModTouchSample(
            x: lastX,
            y: lastY,
            viewWidth: Double(bounds.width),
            viewHeight: Double(bounds.height),
            phase: phase,
            timestamp: event?.timestamp ?? touch.timestamp
        ), direct: touch.type == .direct)
    }

    private func emit(
        _ touch: UITouch,
        phase: GMLuaPointerPhase,
        event: UIEvent?
    ) {
        let point = touch.location(in: self)
        lastX = Double(point.x)
        lastY = Double(point.y)
        deliver(GModTouchSample(
            x: lastX,
            y: lastY,
            viewWidth: Double(bounds.width),
            viewHeight: Double(bounds.height),
            phase: phase,
            timestamp: event?.timestamp ?? touch.timestamp
        ), direct: touch.type == .direct)
    }

    private func deliver(_ sample: GModTouchSample, direct: Bool) {
        if sample.phase == .began, contextPress, direct, pressedButton == .primary {
            menuPress.begin(sample)
            hold = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 450_000_000) } catch { return }
                guard let self, !Task.isCancelled, self.activeTouch != nil,
                      let press = self.menuPress.resolve(sample, held: true) else { return }
                self.pressedButton = press.button
                self.onTouch?(press)
            }
            return
        }
        if menuPress.pending != nil {
            let press = menuPress.resolve(sample)
            if menuPress.pending != nil { return }
            hold?.cancel()
            hold = nil
            guard let press else { return }
            pressedButton = press.button
            onTouch?(press)
        }
        var event = sample
        event.button = pressedButton
        onTouch?(event)
    }
}

/// Look-specific bridge whose reducer lives in the stable UIKit coordinator.
/// The former SwiftUI `@State` reducer invalidated the complete game view for
/// each UITouch move before the angle itself was even submitted.
@MainActor
struct GModLookTouchInputBridge: UIViewRepresentable {
    let onDelta: (_ deltaX: Float, _ deltaY: Float) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDelta: onDelta)
    }

    func makeUIView(context: Context) -> GModSingleTouchCaptureView {
        let view = GModSingleTouchCaptureView()
        let coordinator = context.coordinator
        view.onTouch = { [weak coordinator] sample in
            coordinator?.consume(sample)
        }
        return view
    }

    func updateUIView(
        _ uiView: GModSingleTouchCaptureView,
        context: Context
    ) {
        context.coordinator.onDelta = onDelta
    }

    static func dismantleUIView(
        _ uiView: GModSingleTouchCaptureView,
        coordinator: Coordinator
    ) {
        uiView.cancelActiveTouch(
            timestamp: ProcessInfo.processInfo.systemUptime
        )
        uiView.onTouch = nil
        coordinator.reset()
    }

    @MainActor
    final class Coordinator {
        var onDelta: (_ deltaX: Float, _ deltaY: Float) -> Void
        private var state = GModLookTouchState()

        init(
            onDelta: @escaping (_ deltaX: Float, _ deltaY: Float) -> Void
        ) {
            self.onDelta = onDelta
        }

        func consume(_ sample: GModTouchSample) {
            guard let delta = state.consume(sample) else { return }
            onDelta(delta.x, delta.y)
        }

        func reset() {
            state.reset()
        }
    }
}
#elseif canImport(SwiftUI)
/// Non-UIKit fallback keeps the Swift package usable on macOS. The shipped
/// iPad target always takes the native UIView path above.
@MainActor
struct GModTouchInputBridge: View {
    var menuPointer = false
    var contextPress = false
    let onTouch: (GModTouchSample) -> Void
    @State private var lifecycle = GModSingleTouchLifecycle()

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            let timestamp = ProcessInfo.processInfo.systemUptime
                            if lifecycle.accept(.began) {
                                send(
                                    value.startLocation,
                                    size: geometry.size,
                                    phase: .began,
                                    timestamp: timestamp
                                )
                            }
                            if lifecycle.accept(.moved) {
                                send(
                                    value.location,
                                    size: geometry.size,
                                    phase: .moved,
                                    timestamp: timestamp
                                )
                            }
                        }
                        .onEnded { value in
                            guard lifecycle.accept(.ended) else { return }
                            send(
                                value.location,
                                size: geometry.size,
                                phase: .ended,
                                timestamp: ProcessInfo.processInfo.systemUptime
                            )
                        }
                )
        }
    }

    private func send(
        _ point: CGPoint,
        size: CGSize,
        phase: GMLuaPointerPhase,
        timestamp: TimeInterval
    ) {
        onTouch(GModTouchSample(
            x: Double(point.x),
            y: Double(point.y),
            viewWidth: Double(size.width),
            viewHeight: Double(size.height),
            phase: phase,
            timestamp: timestamp
        ))
    }
}

@MainActor
struct GModLookTouchInputBridge: View {
    let onDelta: (_ deltaX: Float, _ deltaY: Float) -> Void
    @State private var state = GModLookTouchState()

    var body: some View {
        GModTouchInputBridge { sample in
            guard let delta = state.consume(sample) else { return }
            onDelta(delta.x, delta.y)
        }
    }
}
#endif
