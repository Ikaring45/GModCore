import Foundation
import GModEngine
import GModGameSession

enum GModGameClientMenu: String, Sendable, Equatable {
    case spawn
    case context

    var statusName: String {
        switch self {
        case .spawn: return "Spawn Menu"
        case .context: return "Context Menu"
        }
    }

    var playableMenu: GModPlayableClientMenu {
        switch self {
        case .spawn: return .spawn
        case .context: return .context
        }
    }

    init(_ playableMenu: GModPlayableClientMenu) {
        switch playableMenu {
        case .spawn: self = .spawn
        case .context: self = .context
        }
    }
}

/// A tap can start and end between two simulation ticks. Retain its rising
/// edge until one positive tick while leaving continuously held axes intact.
struct GModGameTouchButtons: Sendable {
    private var pending: SourceInputButtons = []
    private var held: SourceInputButtons = []
    private var sampled: SourceInputButtons = []

    mutating func update(_ buttons: SourceInputButtons) {
        let actions = buttons.intersection([.attack, .attack2, .use, .reload, .jump])
        pending.formUnion(actions.subtracting(held))
        held = actions
    }

    mutating func cancel(_ button: SourceInputButtons) { pending.subtract(button) }

    /// A release followed by a new press between samples still needs an up
    /// tick. Otherwise Use (including vehicle exit), jump and semi-auto fire
    /// see one continuous hold. Preserve just the newest press per action.
    mutating func sample(_ input: GModPlayableMovementInput, ticks: Int)
        -> (input: GModPlayableMovementInput, split: Bool) {
        guard ticks > 0 else { return (input, false) }
        let release = pending.intersection(sampled)
        sampled = held.union(pending).subtracting(release)
        pending = release
        let pulse = sampled.subtracting(held)
        guard !pulse.isEmpty || !release.isEmpty else { return (input, false) }
        return (.init(viewAngles: input.viewAngles,
                      forwardMove: input.forwardMove, sideMove: input.sideMove, upMove: input.upMove,
                      buttons: input.buttons.subtracting(release).union(pulse),
                      normalizedAxes: input.normalizedAxes,
                      usesSourceCommandScale: input.usesSourceCommandScale,
                      physgunManipulation: input.physgunManipulation), ticks > 1)
    }
}

/// One-shot deltas belong to the currently held PhysObj. Regular view input
/// stays continuous, while the session lane applies these only on tick zero.
struct GModPhysgunTouchInput: Sendable {
    private var pending = SourceCanonicalPhysgunManipulationInput.idle
    private var freezeRequested = false

    mutating func adjust(distance: Float = 0, pitch: Float = 0, yaw: Float = 0, roll: Float = 0) {
        let next = pending.distanceDeltaSourceUnits + distance
        let angles = pending.rotationDelta
        let rotation = SourceQAngle(pitch: angles.pitch + pitch, yaw: angles.yaw + yaw, roll: angles.roll + roll)
        guard next.isFinite, rotation.pitch.isFinite, rotation.yaw.isFinite, rotation.roll.isFinite else { return }
        pending = .init(distanceDeltaSourceUnits: next, rotationDelta: rotation)
    }

    /// ALT and FIRE may both lift between ticks after ALT was pressed during
    /// a hold. Preserve that chord only for the original ALT press.
    mutating func requestFreeze() { freezeRequested = true }

    mutating func consume(_ input: GModPlayableMovementInput, ticks: Int) -> GModPlayableMovementInput {
        guard ticks > 0 else { return input }
        defer { self = Self() }
        let freeze = freezeRequested && input.buttons.contains(.attack2)
        guard freeze || (input.buttons.contains(.attack) && pending != .idle) else { return input }
        return .init(viewAngles: input.viewAngles, forwardMove: input.forwardMove,
                     sideMove: input.sideMove, upMove: input.upMove,
                     buttons: input.buttons.union(.attack), normalizedAxes: input.normalizedAxes,
                     usesSourceCommandScale: input.usesSourceCommandScale,
                     physgunManipulation: freeze ? .idle : pending)
    }

    /// The first-person origin follows the existing Metal beam convention.
    /// Its far endpoint is the CLIENT's body-local hit transformed each frame.
    static func beam(eye: SourceVector3, angles: SourceQAngle, hit: SourceVector3,
                     drawsDefaultEffects: Bool) -> SourceSandboxLine? {
        guard drawsDefaultEffects, hit.x.isFinite, hit.y.isFinite, hit.z.isFinite else { return nil }
        let axes = angles.sourceBasis
        let start = eye + axes.forward * 14 + axes.right * 5 - axes.up * 4
        guard start.x.isFinite, start.y.isFinite, start.z.isFinite else { return nil }
        return .init(start: start, end: hit, kind: .beam, isPhysgunBeam: true)
    }
}

enum GModGameWorldInputPolicy {
    static func accepts(
        isReady: Bool,
        isInputSuspended: Bool,
        activeMenu: GModGameClientMenu?,
        transitioningMenu: GModGameClientMenu?,
        isHostPopupPresented: Bool = false
    ) -> Bool {
        isReady && !isInputSuspended && activeMenu == nil &&
            transitioningMenu == nil && !isHostPopupPresented
    }

    static func movementInput(
        acceptsWorldInput: Bool,
        viewAngles: SourceQAngle,
        forwardAxis: Float,
        sideAxis: Float,
        jumpPressed: Bool,
        heldActionButtons: SourceInputButtons = []
    ) -> GModPlayableMovementInput {
        guard acceptsWorldInput else { return .idle }
        var buttons: SourceInputButtons = []
        if forwardAxis > 0 { buttons.insert(.forward) }
        if forwardAxis < 0 { buttons.insert(.back) }
        if sideAxis > 0 { buttons.insert(.moveRight) }
        if sideAxis < 0 { buttons.insert(.moveLeft) }
        if jumpPressed { buttons.insert(.jump) }
        buttons.formUnion(
            heldActionButtons.intersection([
                .attack, .attack2, .use, .reload, .duck, .speed,
            ])
        )
        return GModPlayableMovementInput(
            viewAngles: viewAngles,
            forwardMove: forwardAxis,
            sideMove: sideAxis,
            buttons: buttons,
            normalizedAxes: true,
            usesSourceCommandScale: true
        )
    }
}

/// The native Surface scene represents either the foreground Q/C tree or the
/// engine-owned OverlayPanel subtree used by stock notification/hint Lua.
enum GModGameClientSurfaceCapturePolicy {
    static func shouldCapture(
        activeMenu: GModGameClientMenu?,
        transitioningMenu: GModGameClientMenu?,
        hasVisibleOverlayPanels: Bool = false
    ) -> Bool {
        transitioningMenu == nil &&
            (activeMenu != nil || hasVisibleOverlayPanels)
    }
}

struct GModGameSurfaceRefreshRequest: Sendable, Equatable {
    let generation: GModGameSessionGenerationToken
    let scope: GMLuaVGUIRenderScope

    init(
        generation: GModGameSessionGenerationToken,
        scope: GMLuaVGUIRenderScope = .all
    ) {
        self.generation = generation
        self.scope = scope
    }
}

/// One renderer refresh can be expensive while pointer callbacks must remain
/// ordered and low-latency. Keep only the newest generation request while a
/// prior Surface snapshot/build is in flight.
struct GModGameSurfaceRefreshPendingQueue: Sendable, Equatable {
    private(set) var pending: GModGameSurfaceRefreshRequest?

    mutating func submit(_ request: GModGameSurfaceRefreshRequest) {
        pending = request
    }

    mutating func takeLatest() -> GModGameSurfaceRefreshRequest? {
        defer { pending = nil }
        return pending
    }

    mutating func removeAll() {
        pending = nil
    }
}

/// Coalesces fixed ticks while the serialized gameplay lane is busy without
/// allowing a transient UI stall to become a permanent catch-up spiral.
/// Each GMEngine.frame call *consumes* its own elapsed time. Losing earlier
/// calls slows movement and gravity whenever simulation spans multiple draws.
/// Retain at most 120 ms and discard any excess instead of building a queue.
struct GModGameFixedTickCatchUpAccumulator: Sendable, Equatable {
    static let defaultMaximumPendingTickCount = 8

    let maximumPendingTickCount: Int
    private(set) var pendingTickCount = 0

    init(
        maximumPendingTickCount: Int =
            Self.defaultMaximumPendingTickCount
    ) {
        precondition(
            maximumPendingTickCount >= 0,
            "fixed-tick catch-up maximum must be nonnegative"
        )
        self.maximumPendingTickCount = maximumPendingTickCount
    }

    mutating func submit(_ incomingTickCount: Int) {
        let available = maximumPendingTickCount - pendingTickCount
        pendingTickCount += min(available, max(0, incomingTickCount))
    }

    mutating func takePendingTicks() -> Int {
        defer { pendingTickCount = 0 }
        return pendingTickCount
    }

    mutating func reset() {
        pendingTickCount = 0
    }
}

/// Limits gameplay HUD captures without changing the foreground Q/C menu
/// cadence. OverlayPanel rendering executes original Lua on the same serial
/// lane as movement; admitting it at the 120 Hz Metal cadence can otherwise
/// turn one stock Hint into a permanent fixed-tick backlog. Expiry/position
/// still advance from CLIENT Think every host frame, while the small visual
/// overlay is sampled at a bounded presentation rate.
struct GModGameOverlaySurfaceFramePacer: Sendable, Equatable {
    static let defaultMinimumInterval: TimeInterval = 1.0 / 30.0

    let minimumInterval: TimeInterval
    private(set) var lastAdmissionTime: TimeInterval?

    init(
        minimumInterval: TimeInterval = Self.defaultMinimumInterval
    ) {
        precondition(
            minimumInterval.isFinite && minimumInterval >= 0,
            "overlay Surface minimum interval must be finite and nonnegative"
        )
        self.minimumInterval = minimumInterval
    }

    mutating func shouldAdmit(
        scope: GMLuaVGUIRenderScope,
        at now: TimeInterval,
        captureInFlight: Bool
    ) -> Bool {
        guard scope == .overlay else {
            // The foreground Q/C owner uses the latest-only pending queue and
            // must react to every pointer mutation even while a build runs.
            reset()
            return true
        }
        guard now.isFinite, now >= 0, !captureInFlight else { return false }
        guard let lastAdmissionTime else {
            self.lastAdmissionTime = now
            return true
        }
        // A replaced host clock must not suppress the first frame forever.
        guard now >= lastAdmissionTime else {
            self.lastAdmissionTime = now
            return true
        }
        guard now - lastAdmissionTime >= minimumInterval else { return false }
        self.lastAdmissionTime = now
        return true
    }

    mutating func reset() {
        lastAdmissionTime = nil
    }
}

enum GModGameWorldActionButton: Sendable, Equatable {
    case attack
    case attack2
    case use
    case reload
    case duck
    case speed

    var sourceButton: SourceInputButtons {
        switch self {
        case .attack: return .attack
        case .attack2: return .attack2
        case .use: return .use
        case .reload: return .reload
        case .duck: return .duck
        case .speed: return .speed
        }
    }
}

struct GModGameSessionGenerationToken: Sendable, Equatable {
    let application: UInt64
    let lane: UInt64

    func matches(application: UInt64, lane: UInt64?) -> Bool {
        self.application == application && lane == Optional(self.lane)
    }
}

/// Identifies one host-input admission interval within a live session. The
/// input epoch is deliberately independent of both application and lane
/// generations: suspension and UI input boundaries retire already-popped
/// frame batches without pretending that the whole session was replaced.
struct GModGameFrameToken: Sendable, Equatable {
    let generation: GModGameSessionGenerationToken
    let inputEpoch: UInt64

    func matches(
        application: UInt64,
        lane: UInt64?,
        inputEpoch: UInt64?
    ) -> Bool {
        generation.matches(application: application, lane: lane)
            && self.inputEpoch == inputEpoch
    }
}

struct GModSurfacePublicationToken: Sendable, Equatable {
    let generation: GModGameSessionGenerationToken
    let requestRevision: UInt64
    let activeMenu: GModGameClientMenu?

    func matches(
        application: UInt64,
        lane: UInt64?,
        requestRevision: UInt64,
        activeMenu: GModGameClientMenu?
    ) -> Bool {
        generation.matches(application: application, lane: lane)
            && self.requestRevision == requestRevision
            && self.activeMenu == activeMenu
    }
}

struct GModGamePointerSample: Sendable, Equatable {
    let generation: GModGameSessionGenerationToken
    let pointerEpoch: UInt64
    let x: Double
    let y: Double
    let phase: GMLuaPointerPhase
    let timestamp: TimeInterval
    var button: GMLuaPointerButton = .primary
}

struct GModGamePointerLocation: Sendable, Equatable {
    let x: Double
    let y: Double
}

/// Maps SwiftUI gesture coordinates (logical points) into the logical VGUI
/// viewport. Metal drawable pixels intentionally never enter this boundary.
enum GModGamePointerCoordinateMapper {
    static func map(
        x: Double,
        y: Double,
        viewWidth: Double,
        viewHeight: Double,
        viewportWidth: Int,
        viewportHeight: Int
    ) -> GModGamePointerLocation? {
        guard x.isFinite, y.isFinite,
              viewWidth.isFinite, viewHeight.isFinite,
              viewWidth > 0, viewHeight > 0,
              viewportWidth > 0, viewportHeight > 0 else {
            return nil
        }
        let mapped = GModGamePointerLocation(
            x: x / viewWidth * Double(viewportWidth),
            y: y / viewHeight * Double(viewportHeight)
        )
        guard mapped.x.isFinite, mapped.y.isFinite else { return nil }
        return mapped
    }
}

struct GModGamePointerQueueSubmission: Sendable, Equatable {
    let acceptedSample: Bool
    let droppedSampleCount: Int
    let coalescedMoveCount: Int
}

/// Pure bounded queue kept separate from the Task scheduler so capacity,
/// coalescing, and critical phase ordering have deterministic unit tests.
struct GModGamePointerPendingQueue: Sendable {
    private enum InputGestureState: Sendable {
        case idle
        case admitted
        case rejected
    }

    let capacity: Int
    private(set) var samples: [GModGamePointerSample] = []
    private var inputGestureState = InputGestureState.idle

    init(capacity: Int = 32) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    mutating func enqueue(
        _ sample: GModGamePointerSample
    ) -> GModGamePointerQueueSubmission {
        switch sample.phase {
        case .began:
            return enqueueGestureBegan(sample)
        case .ended, .cancelled:
            return enqueueGestureClosure(sample)
        case .moved:
            return enqueueMove(sample)
        case .scroll:
            return enqueueStandalone(sample)
        }
    }

    mutating func popFirst() -> GModGamePointerSample? {
        guard !samples.isEmpty else { return nil }
        return samples.removeFirst()
    }

    private mutating func enqueueGestureBegan(
        _ sample: GModGamePointerSample
    ) -> GModGamePointerQueueSubmission {
        guard inputGestureState == .idle else {
            return Self.droppedIncoming
        }
        guard capacity >= 2 else {
            inputGestureState = .rejected
            return Self.droppedIncoming
        }

        // Reserve one slot for this gesture's eventual ended/cancelled sample.
        // Space is recovered only by removing noncritical samples or a whole
        // completed gesture whose begin and closure are both still pending.
        let evicted = evictSafely(untilCountIsAtMost: capacity - 2)
        guard samples.count <= capacity - 2 else {
            inputGestureState = .rejected
            return GModGamePointerQueueSubmission(
                acceptedSample: false,
                droppedSampleCount: evicted + 1,
                coalescedMoveCount: 0
            )
        }
        samples.append(sample)
        inputGestureState = .admitted
        return GModGamePointerQueueSubmission(
            acceptedSample: true,
            droppedSampleCount: evicted,
            coalescedMoveCount: 0
        )
    }

    private mutating func enqueueGestureClosure(
        _ sample: GModGamePointerSample
    ) -> GModGamePointerQueueSubmission {
        switch inputGestureState {
        case .idle:
            // Never create an orphan closure in the pending stream.
            return Self.droppedIncoming
        case .rejected:
            // The matching begin was rejected, so reject the whole gesture.
            inputGestureState = .idle
            return Self.droppedIncoming
        case .admitted:
            // enqueueGestureBegan reserved this slot, and move/scroll paths
            // preserve it until the gesture closes.
            samples.append(sample)
            inputGestureState = .idle
            return GModGamePointerQueueSubmission(
                acceptedSample: true,
                droppedSampleCount: 0,
                coalescedMoveCount: 0
            )
        }
    }

    private mutating func enqueueMove(
        _ sample: GModGamePointerSample
    ) -> GModGamePointerQueueSubmission {
        guard inputGestureState != .rejected else {
            return Self.droppedIncoming
        }
        if let last = samples.indices.last,
           Self.isMove(samples[last].phase) {
            samples[last] = sample
            return GModGamePointerQueueSubmission(
                acceptedSample: true,
                droppedSampleCount: 0,
                coalescedMoveCount: 1
            )
        }

        let limit = inputGestureState == .admitted
            ? capacity - 1
            : capacity
        guard samples.count < limit else {
            return Self.droppedIncoming
        }
        samples.append(sample)
        return GModGamePointerQueueSubmission(
            acceptedSample: true,
            droppedSampleCount: 0,
            coalescedMoveCount: 0
        )
    }

    private mutating func enqueueStandalone(
        _ sample: GModGamePointerSample
    ) -> GModGamePointerQueueSubmission {
        guard inputGestureState != .rejected else {
            return Self.droppedIncoming
        }
        let limit = inputGestureState == .admitted
            ? capacity - 1
            : capacity
        guard samples.count < limit else {
            return Self.droppedIncoming
        }
        samples.append(sample)
        return GModGamePointerQueueSubmission(
            acceptedSample: true,
            droppedSampleCount: 0,
            coalescedMoveCount: 0
        )
    }

    private mutating func evictSafely(
        untilCountIsAtMost targetCount: Int
    ) -> Int {
        var evicted = 0
        while samples.count > targetCount {
            if let noncritical = samples.firstIndex(where: {
                Self.isMove($0.phase) || Self.isScroll($0.phase)
            }) {
                samples.remove(at: noncritical)
                evicted += 1
                continue
            }
            guard let range = oldestCompleteGestureRange() else { break }
            evicted += range.count
            samples.removeSubrange(range)
        }
        return evicted
    }

    /// Returns only a gesture whose begin and closure are both pending. A
    /// leading closure may correspond to a begin already delivered to the
    /// consumer and therefore must never be evicted by itself.
    private func oldestCompleteGestureRange() -> Range<Int>? {
        var pendingBegin: Int?
        for index in samples.indices {
            switch samples[index].phase {
            case .began:
                if pendingBegin == nil { pendingBegin = index }
            case .ended, .cancelled:
                if let pendingBegin {
                    return pendingBegin..<(index + 1)
                }
            case .moved, .scroll:
                break
            }
        }
        return nil
    }

    private static func isMove(_ phase: GMLuaPointerPhase) -> Bool {
        if case .moved = phase { return true }
        return false
    }

    private static func isScroll(_ phase: GMLuaPointerPhase) -> Bool {
        if case .scroll = phase { return true }
        return false
    }

    private static let droppedIncoming = GModGamePointerQueueSubmission(
        acceptedSample: false,
        droppedSampleCount: 1,
        coalescedMoveCount: 0
    )
}
