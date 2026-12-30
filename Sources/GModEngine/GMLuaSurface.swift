import Foundation
import GModLua

public enum GMLuaFontOrigin: String, Sendable, Equatable {
    case builtInUnresolved
    case customUnresolved
}

/// Normalized `FontData` retained independently of the platform text backend.
/// `hasPlatformFontBacking` remains false until the iPad renderer resolves the
/// requested face through UIKit/CoreText and creates glyph resources.
public struct GMLuaFontDescriptor: Sendable, Equatable {
    public let name: LuaString
    public let font: LuaString
    public let extended: Bool
    public let size: Int
    public let weight: Int
    public let blurSize: Int
    public let scanlines: Int
    public let antialias: Bool
    public let underline: Bool
    public let italic: Bool
    public let strikeout: Bool
    public let symbol: Bool
    public let rotary: Bool
    public let shadow: Bool
    public let additive: Bool
    public let outline: Bool
    public let origin: GMLuaFontOrigin
    public let hasPlatformFontBacking: Bool
}

public enum GMLuaTextMeasurementFidelity: String, Sendable, Equatable {
    /// Deterministic layout-only estimate. It is not UIKit/CoreText glyph
    /// measurement and must not be reported as pixel-exact rendering output.
    case logicalEstimate
    case platformGlyphMetrics
}

public struct GMLuaTextMeasurement: Sendable, Equatable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public struct GMLuaSurfaceColor: Sendable, Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

public enum GMLuaTextureFilter: Int, Sendable, Equatable {
    case none = 0
    case point = 1
    case linear = 2
    case anisotropic = 3
}

/// Effective filter override attached to one retained textured draw command.
/// `nil` means that stack had no override; `.none` is an explicit pushed
/// TEXFILTER.NONE value and remains distinguishable for stack fidelity.
public struct GMLuaSurfaceTextureFilterSnapshot: Sendable, Equatable {
    public let commandIndex: Int
    public let minification: GMLuaTextureFilter?
    public let magnification: GMLuaTextureFilter?

    public init(
        commandIndex: Int,
        minification: GMLuaTextureFilter?,
        magnification: GMLuaTextureFilter?
    ) {
        self.commandIndex = commandIndex
        self.minification = minification
        self.magnification = magnification
    }
}

public enum GMLuaSurfaceDrawCommand: Sendable, Equatable {
    case geometry(SourceVGUIGeometry, texture: LuaString?, color: GMLuaSurfaceColor, clip: GMLuaPanelRect)
    case rectangle(
        frame: GMLuaPanelRect,
        color: GMLuaSurfaceColor,
        clip: GMLuaPanelRect
    )
    case texturedRectangle(
        frame: GMLuaPanelRect,
        uv: GMLuaPanelRect,
        textureName: LuaString,
        color: GMLuaSurfaceColor,
        clip: GMLuaPanelRect
    )
    case text(
        value: LuaString,
        position: GMLuaCursorPosition,
        font: GMLuaFontDescriptor,
        color: GMLuaSurfaceColor,
        clip: GMLuaPanelRect
    )
}

public struct GMLuaSurfaceCommandCaptureDiagnostics: Sendable, Equatable {
    public let attemptedCommandCount: Int
    public let retainedCommandCount: Int
    public let droppedCommandCount: Int
    public let estimatedRetainedByteCount: Int
    public let maximumCommandCount: Int
    public let maximumEstimatedByteCount: Int

    public var overflowed: Bool { droppedCommandCount > 0 }
}

/// Persistent surface registries cannot silently substitute a different
/// texture or font without breaking GLua identity semantics. Once a registry
/// is full, only a new unique registration is rejected; existing handles and
/// same-name font redefinitions remain valid.
public enum GMLuaSurfacePersistentResourceOverflowPolicy: String, Sendable, Equatable {
    case rejectNewUniqueRegistrationWithLuaRuntimeError
}

public struct GMLuaSurfacePersistentResourceDiagnostics: Sendable, Equatable {
    public let allocatedTextureCount: Int
    public let maximumTextureCount: Int
    public let registeredFontCount: Int
    public let maximumRegisteredFontCount: Int
    public let customFontCount: Int
    public let maximumCustomFontCount: Int
    public let rejectedTextureRegistrationCount: Int
    public let rejectedFontRegistrationCount: Int
    public let overflowPolicy: GMLuaSurfacePersistentResourceOverflowPolicy

    public var rejectedRegistrationCount: Int {
        let sum = rejectedTextureRegistrationCount.addingReportingOverflow(
            rejectedFontRegistrationCount
        )
        return sum.overflow ? Int.max : sum.partialValue
    }

    public var overflowed: Bool { rejectedRegistrationCount > 0 }
}

/// One renderer-neutral `surface.PlaySound` request. The App audio adapter may
/// resolve `soundPath` against mounted Source content, but this layer neither
/// decodes nor claims audible playback.
public struct GMLuaSurfaceSoundRequest: Sendable, Equatable {
    public let sequenceNumber: UInt64
    public let frameNumber: UInt64
    public let eventIndex: Int
    public let soundPath: LuaString
    public let hasAudioBacking: Bool

    public init(
        sequenceNumber: UInt64,
        frameNumber: UInt64,
        eventIndex: Int,
        soundPath: LuaString,
        hasAudioBacking: Bool = false
    ) {
        self.sequenceNumber = sequenceNumber
        self.frameNumber = frameNumber
        self.eventIndex = eventIndex
        self.soundPath = soundPath
        self.hasAudioBacking = hasAudioBacking
    }
}

public struct GMLuaSurfaceSoundRequestDiagnostics: Sendable, Equatable {
    public let attemptedRequestCount: Int
    public let retainedRequestCount: Int
    public let droppedRequestCount: Int
    public let estimatedRetainedByteCount: Int
    public let maximumRequestCount: Int
    public let maximumEstimatedByteCount: Int

    public var overflowed: Bool { droppedRequestCount > 0 }
}

/// Bounded, drainable handoff from Lua UI actions to an App-owned audio layer.
public struct GMLuaSurfaceSoundRequestReport: Sendable, Equatable {
    public let requests: [GMLuaSurfaceSoundRequest]
    public let diagnostics: GMLuaSurfaceSoundRequestDiagnostics
}

public struct GMLuaSurfaceFrameSnapshot: Sendable, Equatable {
    public let viewportWidth: Int
    public let viewportHeight: Int
    public let commands: [GMLuaSurfaceDrawCommand]
    public let textureFilters: [GMLuaSurfaceTextureFilterSnapshot]
    public let textureCount: Int
    public let captureDiagnostics: GMLuaSurfaceCommandCaptureDiagnostics

    public var drawCallCount: Int { commands.count }
}

/// Host boundary for replacing deterministic layout estimates with the real
/// iPad text backend without changing GLua's surface API.
public protocol GMLuaTextMeasurer: Sendable {
    var fidelity: GMLuaTextMeasurementFidelity { get }
    func measure(_ text: LuaString, using font: GMLuaFontDescriptor) -> GMLuaTextMeasurement
}

public struct GMLuaLogicalTextMeasurer: GMLuaTextMeasurer {
    public init() {}

    public let fidelity = GMLuaTextMeasurementFidelity.logicalEstimate

    public func measure(
        _ text: LuaString,
        using font: GMLuaFontDescriptor
    ) -> GMLuaTextMeasurement {
        let decoded = String(decoding: text.bytes, as: UTF8.self)
        let lines = decoded.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        let lineCount = max(1, lines.count)
        let longestLine = lines.map { $0.count }.max() ?? 0
        // This cell-width approximation is deliberately simple and stable.
        // UIKit/CoreText injection owns kerning, fallback glyphs, blur, and
        // outline expansion when platformGlyphMetrics becomes available.
        let width = Int(ceil(Double(longestLine * font.size) * 0.5))
        return GMLuaTextMeasurement(
            width: width,
            height: lineCount * font.size
        )
    }
}

/// Converts Source's `FontData.size` contract (font tall in pixels) to and
/// from platform text metrics. Apple text APIs consume point sizes, whose
/// ascent/descent/leading total is not generally equal to that point size.
public enum GMLuaSourceFontTallMetrics {
    public static func scaledPointSize(
        unscaledPointSize: Double,
        unscaledLineHeight: Double,
        requestedTall: Int
    ) -> Double {
        let tall = Double(max(1, requestedTall))
        guard unscaledPointSize.isFinite,
              unscaledPointSize > 0,
              unscaledLineHeight.isFinite,
              unscaledLineHeight > 0 else {
            return tall
        }
        let scaled = unscaledPointSize * tall / unscaledLineHeight
        return scaled.isFinite && scaled > 0 ? scaled : tall
    }

    public static func exactTextHeight(
        lineCount: Int,
        requestedTall: Int
    ) -> Int {
        let normalizedLineCount = max(1, lineCount)
        let normalizedTall = max(1, requestedTall)
        let (height, overflow) = normalizedLineCount
            .multipliedReportingOverflow(by: normalizedTall)
        return overflow ? Int.max : height
    }
}

/// State retained by the client/menu portion of GLua's `surface` API.
///
/// Texture IDs and fonts are logical descriptors only. Resolving VMT/VTF
/// assets, rasterizing glyphs, and submitting draw commands to Metal are
/// deliberately outside this layer.
public final class GMLuaSurfaceCommandState: @unchecked Sendable {
    /// Large enough for the stock Spawn Menu with ample headroom, while still
    /// preventing an addon Paint loop from allocating an unbounded command
    /// stream or issuing an unbounded number of Metal draws.
    public static let defaultMaximumDrawCommandCount = 16_384
    public static let defaultMaximumEstimatedCommandByteCount = 8 * 1_024 * 1_024
    /// Persistent registries deliberately have separate limits from a frame's
    /// draw-command budget. These defaults leave ample room for stock Derma
    /// while bounding a long-running addon's unique-name churn.
    public static let defaultMaximumPersistentTextureCount = 16_384
    public static let defaultMaximumCustomFontCount = 4_096
    public static let defaultMaximumSoundRequestCount = 1_024
    public static let defaultMaximumEstimatedSoundRequestByteCount = 512 * 1_024

    private struct PaintContext {
        let originX: Double
        let originY: Double
        let clip: GMLuaPanelRect
        let alphaMultiplier: Double
    }

    private let lock = NSLock()
    private var textureIDs: [LuaString: Int] = [:]
    private var textureNames: [Int: LuaString] = [:]
    private var nextTextureID = 1
    private var selectedTexture: Int?
    private var fontDescriptors: [LuaString: GMLuaFontDescriptor] = [:]
    private var customFontKeys: Set<LuaString> = []
    private var builtInFontDescriptorCount = 0
    private var rejectedTextureRegistrationCount = 0
    private var rejectedFontRegistrationCount = 0
    private var selectedFontKey: LuaString?
    weak var worldRenderer: GMLuaRenderCommandState?
    fileprivate var currentDrawColor: GMLuaSurfaceColor {
        lock.lock()
        defer { lock.unlock() }
        return drawColor
    }

    fileprivate var currentTextColor: GMLuaSurfaceColor {
        lock.lock()
        defer { lock.unlock() }
        return textColor
    }

    fileprivate var currentAlphaMultiplier: Double {
        lock.lock()
        defer { lock.unlock() }
        return surfaceAlphaMultiplier
    }

    private var drawColor = GMLuaSurfaceColor(red: 255, green: 255, blue: 255, alpha: 255)
    private var textColor = GMLuaSurfaceColor(red: 255, green: 255, blue: 255, alpha: 255)
    private var textPosition = GMLuaCursorPosition(x: 0, y: 0)
    private var contexts: [PaintContext] = []
    private var commands: [GMLuaSurfaceDrawCommand] = []
    private var textureFilterSnapshots: [GMLuaSurfaceTextureFilterSnapshot] = []
    private var minificationFilterStack: [GMLuaTextureFilter] = []
    private var magnificationFilterStack: [GMLuaTextureFilter] = []
    private var attemptedCommandCount = 0
    private var droppedCommandCount = 0
    private var estimatedCommandByteCount = 0
    private var viewportWidth = 0
    private var viewportHeight = 0
    private var clippingDisabled = false
    private var scissorRect: GMLuaPanelRect?
    private var surfaceAlphaMultiplier = 1.0
    private var pendingSoundRequests: [GMLuaSurfaceSoundRequest] = []
    private var attemptedSoundRequestCount = 0
    private var droppedSoundRequestCount = 0
    private var estimatedSoundRequestByteCount = 0
    private var currentFrameNumber: UInt64 = 0
    private var nextSoundEventIndex = 0
    private var nextSoundRequestSequence: UInt64 = 0
    private let textMeasurer: any GMLuaTextMeasurer
    private let maximumDrawCommandCount: Int
    private let maximumEstimatedCommandByteCount: Int
    private let maximumPersistentTextureCount: Int
    private let maximumCustomFontCount: Int
    private let maximumSoundRequestCount: Int
    private let maximumEstimatedSoundRequestByteCount: Int

    fileprivate init(
        textMeasurer: any GMLuaTextMeasurer,
        maximumDrawCommandCount: Int,
        maximumEstimatedCommandByteCount: Int,
        maximumPersistentTextureCount: Int,
        maximumCustomFontCount: Int,
        maximumSoundRequestCount: Int,
        maximumEstimatedSoundRequestByteCount: Int
    ) {
        self.textMeasurer = textMeasurer
        self.maximumDrawCommandCount = max(0, maximumDrawCommandCount)
        self.maximumEstimatedCommandByteCount = max(
            0,
            maximumEstimatedCommandByteCount
        )
        self.maximumPersistentTextureCount = max(
            0,
            maximumPersistentTextureCount
        )
        self.maximumCustomFontCount = max(0, maximumCustomFontCount)
        self.maximumSoundRequestCount = max(0, maximumSoundRequestCount)
        self.maximumEstimatedSoundRequestByteCount = max(
            0,
            maximumEstimatedSoundRequestByteCount
        )
        installBuiltInFontDescriptors()
        builtInFontDescriptorCount = fontDescriptors.count
        selectedFontKey = Self.canonicalFontName("Default")
    }

    public var selectedTextureID: Int? {
        lock.lock()
        defer { lock.unlock() }
        return selectedTexture
    }

    public var allocatedTextureCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return textureIDs.count
    }

    public var customFontCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return customFontKeys.count
    }

    public var registeredFontCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return fontDescriptors.count
    }

    /// Cumulative lifetime diagnostics. Unlike command-capture diagnostics,
    /// these counts intentionally survive `beginFrame` because the underlying
    /// texture/font registries survive it too.
    public var persistentResourceDiagnostics: GMLuaSurfacePersistentResourceDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        return GMLuaSurfacePersistentResourceDiagnostics(
            allocatedTextureCount: textureIDs.count,
            maximumTextureCount: maximumPersistentTextureCount,
            registeredFontCount: fontDescriptors.count,
            maximumRegisteredFontCount: Self.saturatingAdd(
                builtInFontDescriptorCount,
                maximumCustomFontCount
            ),
            customFontCount: customFontKeys.count,
            maximumCustomFontCount: maximumCustomFontCount,
            rejectedTextureRegistrationCount: rejectedTextureRegistrationCount,
            rejectedFontRegistrationCount: rejectedFontRegistrationCount,
            overflowPolicy: .rejectNewUniqueRegistrationWithLuaRuntimeError
        )
    }

    public var selectedFontName: LuaString? {
        lock.lock()
        defer { lock.unlock() }
        guard let selectedFontKey else { return nil }
        return fontDescriptors[selectedFontKey]?.name
    }

    public var pendingSoundRequestReport: GMLuaSurfaceSoundRequestReport {
        lock.lock()
        defer { lock.unlock() }
        return soundRequestReportLocked()
    }

    /// Transfers retained requests to the App audio adapter and resets this
    /// bounded report window. Sequence and frame numbers remain monotonic.
    public func drainSoundRequestReport() -> GMLuaSurfaceSoundRequestReport {
        lock.lock()
        let report = soundRequestReportLocked()
        pendingSoundRequests.removeAll(keepingCapacity: true)
        attemptedSoundRequestCount = 0
        droppedSoundRequestCount = 0
        estimatedSoundRequestByteCount = 0
        lock.unlock()
        return report
    }

    public var textMeasurementFidelity: GMLuaTextMeasurementFidelity {
        textMeasurer.fidelity
    }

    public func fontDescriptor(named name: LuaString) -> GMLuaFontDescriptor? {
        lock.lock()
        defer { lock.unlock() }
        return fontDescriptors[Self.canonicalFontName(name)]
    }

    public func measureText(_ text: LuaString) throws -> GMLuaTextMeasurement {
        let descriptor: GMLuaFontDescriptor
        lock.lock()
        if let selectedFontKey, let selected = fontDescriptors[selectedFontKey] {
            descriptor = selected
            lock.unlock()
        } else {
            lock.unlock()
            throw LuaError.runtime("surface.GetTextSize called without a selected font")
        }
        return textMeasurer.measure(text, using: descriptor)
    }

    /// Measures with a named font without changing `surface`'s selected font.
    /// VGUI controls own their font selection independently from the immediate
    /// mode surface API, so consulting a Label must not leak into later draws.
    public func measureText(
        _ text: LuaString,
        usingFontNamed name: LuaString,
        fallbackFontNamed fallbackName: LuaString? = nil
    ) throws -> GMLuaTextMeasurement {
        let descriptor: GMLuaFontDescriptor
        lock.lock()
        if let selected = fontDescriptors[Self.canonicalFontName(name)] {
            descriptor = selected
            lock.unlock()
        } else if let fallbackName,
                  let fallback = fontDescriptors[Self.canonicalFontName(fallbackName)] {
            descriptor = fallback
            lock.unlock()
        } else {
            lock.unlock()
            throw LuaError.runtime(
                "surface text measurement: invalid font '\(name.utf8String)'"
            )
        }
        return textMeasurer.measure(text, using: descriptor)
    }

    // Player:GetEyeTrace caches its result for the current client frame.
    // Read the same sequence that timestamps UI sound requests.
    fileprivate var frameNumber: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return currentFrameNumber
    }

    public func beginFrame(viewportWidth: Int, viewportHeight: Int) {
        lock.lock()
        currentFrameNumber &+= 1
        nextSoundEventIndex = 0
        self.viewportWidth = max(0, viewportWidth)
        self.viewportHeight = max(0, viewportHeight)
        commands.removeAll(keepingCapacity: true)
        textureFilterSnapshots.removeAll(keepingCapacity: true)
        attemptedCommandCount = 0
        droppedCommandCount = 0
        estimatedCommandByteCount = 0
        contexts.removeAll(keepingCapacity: true)
        clippingDisabled = false
        scissorRect = nil
        surfaceAlphaMultiplier = 1
        lock.unlock()
    }

    public var frameSnapshot: GMLuaSurfaceFrameSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return GMLuaSurfaceFrameSnapshot(
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight,
            commands: commands,
            textureFilters: textureFilterSnapshots,
            textureCount: textureIDs.count,
            captureDiagnostics: GMLuaSurfaceCommandCaptureDiagnostics(
                attemptedCommandCount: attemptedCommandCount,
                retainedCommandCount: commands.count,
                droppedCommandCount: droppedCommandCount,
                estimatedRetainedByteCount: estimatedCommandByteCount,
                maximumCommandCount: maximumDrawCommandCount,
                maximumEstimatedByteCount: maximumEstimatedCommandByteCount
            )
        )
    }

    func pushPanelContext(frame: GMLuaPanelRect, clip: GMLuaPanelRect, alpha: Double) {
        lock.lock()
        contexts.append(PaintContext(
            originX: frame.x,
            originY: frame.y,
            clip: clip,
            alphaMultiplier: min(1, max(0, alpha / 255))
        ))
        lock.unlock()
    }

    func popPanelContext() {
        lock.lock()
        if !contexts.isEmpty { contexts.removeLast() }
        lock.unlock()
    }

    func appendPanelText(
        _ panel: GMLuaPanelRenderSnapshot,
        displayedText: LuaString
    ) {
        guard !displayedText.isEmpty else { return }
        lock.lock()
        let descriptor = fontDescriptors[Self.canonicalFontName(panel.fontName)]
            ?? fontDescriptors[Self.canonicalFontName("Default")]
        guard let descriptor else {
            lock.unlock()
            return
        }
        let color = panel.foregroundColor.map {
            GMLuaSurfaceColor(red: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha)
        } ?? GMLuaSurfaceColor(red: 230, green: 230, blue: 230, alpha: 255)
        let measurement = textMeasurer.measure(displayedText, using: descriptor)
        // Valve Label::Paint applies the horizontal inset from the aligned
        // edge (add for west, subtract for east, ignore for centered text),
        // and always adds the vertical inset after vertical alignment.
        // Integer center division truncates toward zero. Preserve negative
        // aligned origins so oversized text clips at the panel edge instead
        // of being incorrectly pinned to its top-left.
        let horizontal: Double
        switch panel.contentAlignment {
        case 2, 5, 8:
            horizontal = (
                (panel.frame.width - Double(measurement.width)) * 0.5
            ).rounded(.towardZero)
        case 3, 6, 9:
            horizontal = panel.frame.width - Double(measurement.width)
                - Double(panel.textInsetX)
        default:
            horizontal = Double(panel.textInsetX)
        }
        let vertical: Double
        switch panel.contentAlignment {
        case 4, 5, 6:
            vertical = (
                (panel.frame.height - Double(measurement.height)) * 0.5
            ).rounded(.towardZero)
        case 1, 2, 3:
            vertical = panel.frame.height - Double(measurement.height)
        default:
            vertical = 0
        }
        let position = GMLuaCursorPosition(
            x: panel.frame.x + horizontal,
            y: panel.frame.y + vertical + Double(panel.textInsetY)
        )
        var pendingCommands: [GMLuaSurfaceDrawCommand] = []
        if let shadow = panel.expensiveShadow, shadow.distance != 0 {
            let shadowColor = GMLuaSurfaceColor(
                red: shadow.color.red,
                green: shadow.color.green,
                blue: shadow.color.blue,
                alpha: shadow.color.alpha
            )
            pendingCommands.append(.text(
                value: displayedText,
                position: GMLuaCursorPosition(
                    x: position.x + shadow.distance,
                    y: position.y + shadow.distance
                ),
                font: descriptor,
                color: multipliedAlpha(shadowColor, panel.alpha / 255),
                clip: panel.clipRect
            ))
        }
        pendingCommands.append(.text(
            value: displayedText,
            position: position,
            font: descriptor,
            color: multipliedAlpha(color, panel.alpha / 255),
            clip: panel.clipRect
        ))
        appendCommandsWithinBudget(pendingCommands)
        lock.unlock()
    }

    /// Records native TextEntry glyphs and, when focused, the caret derived
    /// from the registry's exact UTF-8 character boundary. Selection remains
    /// empty until an input path explicitly creates one.
    func appendTextEntryText(
        value: LuaString,
        fontName: LuaString,
        color: GMLuaPanelColorSnapshot,
        insetX: Int,
        insetY: Int,
        panelHeight: Double,
        caretPrefix: LuaString?,
        cursorColor: GMLuaPanelColorSnapshot
    ) throws {
        lock.lock()
        guard let context = contexts.last else {
            lock.unlock()
            throw LuaError.runtime(
                "Panel:DrawTextEntryText called without a panel paint context"
            )
        }
        guard let descriptor = fontDescriptors[Self.canonicalFontName(fontName)]
                ?? fontDescriptors[Self.canonicalFontName("Default")] else {
            lock.unlock()
            throw LuaError.runtime(
                "Panel:DrawTextEntryText has no resolvable current font"
            )
        }
        let measurement = textMeasurer.measure(value, using: descriptor)
        let position = GMLuaCursorPosition(
            x: context.originX + Double(insetX),
            y: context.originY + (
                (panelHeight - Double(measurement.height)) * 0.5
            ).rounded(.towardZero) + Double(insetY)
        )
        let textColor = GMLuaSurfaceColor(
            red: color.red,
            green: color.green,
            blue: color.blue,
            alpha: color.alpha
        )
        var commands: [GMLuaSurfaceDrawCommand] = []
        if !value.isEmpty {
            commands.append(.text(
                value: value,
                position: position,
                font: descriptor,
                color: multipliedAlpha(textColor, context.alphaMultiplier),
                clip: effectiveClip(context)
            ))
        }
        if let caretPrefix {
            let prefixWidth = textMeasurer.measure(
                caretPrefix,
                using: descriptor
            ).width
            let caretColor = GMLuaSurfaceColor(
                red: cursorColor.red,
                green: cursorColor.green,
                blue: cursorColor.blue,
                alpha: cursorColor.alpha
            )
            commands.append(.rectangle(
                frame: GMLuaPanelRect(
                    x: position.x + Double(prefixWidth),
                    y: position.y,
                    width: 1,
                    height: Double(max(1, measurement.height))
                ),
                color: multipliedAlpha(caretColor, context.alphaMultiplier),
                clip: effectiveClip(context)
            ))
        }
        appendCommandsWithinBudget(commands)
        lock.unlock()
    }

    /// Native ModelImage uses the ordinary surface material path without
    /// leaking Lua draw state or growing the persistent GetTextureID table.
    func appendModelImage(_ panel: GMLuaPanelRenderSnapshot, texture: LuaString) {
        lock.lock()
        defer { lock.unlock() }
        guard let context = contexts.last else { return }
        let white = GMLuaSurfaceColor(red: 255, green: 255, blue: 255, alpha: 255)
        _ = appendCommandsWithinBudget([.texturedRectangle(
            frame: panel.frame, uv: GMLuaPanelRect(x: 0, y: 0, width: 1, height: 1),
            textureName: texture, color: multipliedAlpha(white, context.alphaMultiplier),
            clip: panel.clipRect
        )])
    }

    func appendPanelImage(_ panel: GMLuaPanelRenderSnapshot) throws {
        guard let imageName = panel.imageName else { return }
        try selectTexture(named: imageName)
        try appendTexturedRectangle(
            x: 0,
            y: 0,
            width: panel.frame.width,
            height: panel.frame.height,
            uv: GMLuaPanelRect(x: 0, y: 0, width: 1, height: 1)
        )
    }

    fileprivate func textureID(for name: LuaString) throws -> Int {
        lock.lock()
        defer { lock.unlock() }

        if let existing = textureIDs[name] {
            return existing
        }
        guard textureIDs.count < maximumPersistentTextureCount else {
            rejectedTextureRegistrationCount = Self.saturatingAdd(
                rejectedTextureRegistrationCount,
                1
            )
            throw LuaError.runtime(
                "surface.GetTextureID: persistent texture registry limit " +
                    "(\(maximumPersistentTextureCount)) exceeded"
            )
        }
        guard nextTextureID <= Int(Int32.max) else {
            throw LuaError.runtime("surface texture ID space exhausted")
        }
        let identifier = nextTextureID
        nextTextureID += 1
        textureIDs[name] = identifier
        textureNames[identifier] = name
        return identifier
    }

    fileprivate func selectTexture(_ identifier: Int) {
        lock.lock()
        selectedTexture = identifier
        lock.unlock()
    }

    fileprivate func selectTexture(named name: LuaString) throws {
        let identifier = try textureID(for: name)
        lock.lock()
        selectedTexture = identifier
        lock.unlock()
    }

    fileprivate func setDrawColor(_ color: GMLuaSurfaceColor) {
        lock.lock()
        drawColor = color
        lock.unlock()
    }

    fileprivate func setTextColor(_ color: GMLuaSurfaceColor) {
        lock.lock()
        textColor = color
        lock.unlock()
    }

    fileprivate func setTextPosition(x: Double, y: Double) {
        lock.lock()
        textPosition = GMLuaCursorPosition(x: x, y: y)
        lock.unlock()
    }

    fileprivate func setClippingDisabled(_ disabled: Bool) -> Bool {
        lock.lock()
        let previous = clippingDisabled
        clippingDisabled = disabled
        lock.unlock()
        return previous
    }

    /// surface.GetScissorRect reports VGUI's panel culling rectangle.
    /// render.SetScissorRect is applied separately when submitting the draw.
    fileprivate func panelScissorRect() -> GMLuaPanelRect? {
        lock.lock()
        defer { lock.unlock() }
        return clippingDisabled ? nil : contexts.last?.clip
    }

    fileprivate func setAlphaMultiplier(_ value: Double) {
        lock.lock()
        surfaceAlphaMultiplier = min(1, max(0, value))
        lock.unlock()
    }

    fileprivate func setScissorRect(
        startX: Double,
        startY: Double,
        endX: Double,
        endY: Double,
        enabled: Bool
    ) {
        lock.lock()
        if enabled {
            scissorRect = GMLuaPanelRect(
                x: startX,
                y: startY,
                width: max(0, endX - startX),
                height: max(0, endY - startY)
            )
        } else {
            scissorRect = nil
        }
        lock.unlock()
    }

    fileprivate func pushTextureFilter(
        _ filter: GMLuaTextureFilter,
        minification: Bool
    ) {
        lock.lock()
        if minification {
            minificationFilterStack.append(filter)
        } else {
            magnificationFilterStack.append(filter)
        }
        lock.unlock()
    }

    fileprivate func popTextureFilter(minification: Bool) throws {
        lock.lock()
        if minification {
            guard !minificationFilterStack.isEmpty else {
                lock.unlock()
                throw LuaError.runtime(
                    "render.PopFilterMin called without matching render.PushFilterMin"
                )
            }
            minificationFilterStack.removeLast()
        } else {
            guard !magnificationFilterStack.isEmpty else {
                lock.unlock()
                throw LuaError.runtime(
                    "render.PopFilterMag called without matching render.PushFilterMag"
                )
            }
            magnificationFilterStack.removeLast()
        }
        lock.unlock()
    }

    fileprivate func appendSoundRequest(_ soundPath: LuaString) {
        lock.lock()
        attemptedSoundRequestCount = Self.saturatingAdd(
            attemptedSoundRequestCount,
            1
        )
        let eventIndex = nextSoundEventIndex
        nextSoundEventIndex = Self.saturatingAdd(nextSoundEventIndex, 1)
        let sequenceNumber = nextSoundRequestSequence
        nextSoundRequestSequence &+= 1
        let estimatedBytes = Self.saturatingAdd(64, soundPath.count)
        let countFits = pendingSoundRequests.count < maximumSoundRequestCount
        let bytesFit = estimatedBytes <= maximumEstimatedSoundRequestByteCount &&
            estimatedSoundRequestByteCount <=
                maximumEstimatedSoundRequestByteCount - estimatedBytes
        guard countFits, bytesFit else {
            droppedSoundRequestCount = Self.saturatingAdd(
                droppedSoundRequestCount,
                1
            )
            lock.unlock()
            return
        }
        pendingSoundRequests.append(GMLuaSurfaceSoundRequest(
            sequenceNumber: sequenceNumber,
            frameNumber: currentFrameNumber,
            eventIndex: eventIndex,
            soundPath: soundPath
        ))
        estimatedSoundRequestByteCount += estimatedBytes
        lock.unlock()
    }

    /// Requires `lock` to be held.
    private func soundRequestReportLocked() -> GMLuaSurfaceSoundRequestReport {
        GMLuaSurfaceSoundRequestReport(
            requests: pendingSoundRequests,
            diagnostics: GMLuaSurfaceSoundRequestDiagnostics(
                attemptedRequestCount: attemptedSoundRequestCount,
                retainedRequestCount: pendingSoundRequests.count,
                droppedRequestCount: droppedSoundRequestCount,
                estimatedRetainedByteCount: estimatedSoundRequestByteCount,
                maximumRequestCount: maximumSoundRequestCount,
                maximumEstimatedByteCount: maximumEstimatedSoundRequestByteCount
            )
        )
    }

    fileprivate func appendShape(_ points: [SIMD4<Float>], lines: Bool = false,
                                 tint: GMLuaSurfaceColor? = nil, requiresTexture: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard let context = contexts.last else { return }
        let texture = lines ? nil : selectedTexture.flatMap { textureNames[$0] }
        if requiresTexture && texture == nil { return }
        let clip = effectiveClip(context)
        let translation = SIMD4<Float>(Float(context.originX),Float(context.originY),0,0)
        guard let mesh = SourceVGUIGeometry(points.map { $0+translation },lines:lines,clip:clip) else { return }
        let index = commands.count
        let color = multipliedAlpha(tint ?? drawColor,context.alphaMultiplier)
        if appendCommandsWithinBudget([.geometry(mesh,texture:texture,color:color,clip:clip)]), texture != nil {
            textureFilterSnapshots.append(.init(commandIndex:index,minification:minificationFilterStack.last,
                                                magnification:magnificationFilterStack.last))
        }
    }

    fileprivate func appendRectangle(x: Double, y: Double, width: Double, height: Double) {
        lock.lock()
        guard let context = contexts.last, width > 0, height > 0 else {
            lock.unlock()
            return
        }
        appendCommandsWithinBudget([.rectangle(
            frame: GMLuaPanelRect(
                x: context.originX + x,
                y: context.originY + y,
                width: width,
                height: height
            ),
            color: multipliedAlpha(drawColor, context.alphaMultiplier),
            clip: effectiveClip(context)
        )])
        lock.unlock()
    }

    /// `surface.DrawOutlinedRect` keeps every border pixel inside the supplied
    /// outer rectangle. The command stream has no native outline primitive, so
    /// emit four non-overlapping filled edges. When the requested border leaves
    /// no positive inner rectangle, the mathematically equivalent result is one
    /// filled rectangle. Each logical outline is admitted or rejected as one
    /// atomic command-budget candidate set so a tight budget cannot retain only
    /// part of its border.
    fileprivate func appendOutlinedRectangle(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        thickness: Double
    ) {
        lock.lock()
        guard let context = contexts.last,
              width > 0,
              height > 0,
              thickness > 0 else {
            lock.unlock()
            return
        }

        let color = multipliedAlpha(drawColor, context.alphaMultiplier)
        let clip = effectiveClip(context)
        let outerFrame = GMLuaPanelRect(
            x: context.originX + x,
            y: context.originY + y,
            width: width,
            height: height
        )
        let innerWidth = width - thickness * 2
        let innerHeight = height - thickness * 2
        let candidates: [GMLuaSurfaceDrawCommand]
        if innerWidth <= 0 || innerHeight <= 0 {
            candidates = [.rectangle(frame: outerFrame, color: color, clip: clip)]
        } else {
            candidates = [
                .rectangle(
                    frame: GMLuaPanelRect(
                        x: outerFrame.x,
                        y: outerFrame.y,
                        width: width,
                        height: thickness
                    ),
                    color: color,
                    clip: clip
                ),
                .rectangle(
                    frame: GMLuaPanelRect(
                        x: outerFrame.x,
                        y: outerFrame.y + height - thickness,
                        width: width,
                        height: thickness
                    ),
                    color: color,
                    clip: clip
                ),
                .rectangle(
                    frame: GMLuaPanelRect(
                        x: outerFrame.x,
                        y: outerFrame.y + thickness,
                        width: thickness,
                        height: innerHeight
                    ),
                    color: color,
                    clip: clip
                ),
                .rectangle(
                    frame: GMLuaPanelRect(
                        x: outerFrame.x + width - thickness,
                        y: outerFrame.y + thickness,
                        width: thickness,
                        height: innerHeight
                    ),
                    color: color,
                    clip: clip
                )
            ]
        }
        appendCommandsWithinBudget(candidates)
        lock.unlock()
    }

    /// Native `Panel:DrawFilledRect` is exactly the current panel-local
    /// rectangle under the active Paint/PaintOver context. Routing through
    /// `appendRectangle` preserves surface color, cumulative panel alpha,
    /// clipping/scissor state, and the shared bounded command budget.
    func appendPanelFilledRectangle(width: Double, height: Double) {
        appendRectangle(x: 0, y: 0, width: width, height: height)
    }

    /// Native `Panel:DrawOutlinedRect` is the one-pixel shorthand for the
    /// global Surface primitive under the current panel Paint/PaintOver context.
    func appendPanelOutlinedRectangle(width: Double, height: Double) {
        appendOutlinedRectangle(
            x: 0,
            y: 0,
            width: width,
            height: height,
            thickness: 1
        )
    }

    fileprivate func appendTexturedRectangle(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        uv: GMLuaPanelRect
    ) throws {
        lock.lock()
        guard let context = contexts.last, width > 0, height > 0,
              let selectedTexture, let textureName = textureNames[selectedTexture] else {
            lock.unlock()
            return
        }
        let commandIndex = commands.count
        let retained = appendCommandsWithinBudget([.texturedRectangle(
            frame: GMLuaPanelRect(
                x: context.originX + x,
                y: context.originY + y,
                width: width,
                height: height
            ),
            uv: uv,
            textureName: textureName,
            color: multipliedAlpha(drawColor, context.alphaMultiplier),
            clip: effectiveClip(context)
        )])
        if retained {
            textureFilterSnapshots.append(GMLuaSurfaceTextureFilterSnapshot(
                commandIndex: commandIndex,
                minification: minificationFilterStack.last,
                magnification: magnificationFilterStack.last
            ))
        }
        lock.unlock()
    }

    fileprivate func appendText(_ value: LuaString) throws {
        let descriptor: GMLuaFontDescriptor
        lock.lock()
        guard let context = contexts.last,
              let selectedFontKey,
              let selected = fontDescriptors[selectedFontKey] else {
            lock.unlock()
            throw LuaError.runtime("surface.DrawText called without a selected font or panel paint context")
        }
        descriptor = selected
        appendCommandsWithinBudget([.text(
            value: value,
            position: GMLuaCursorPosition(
                x: context.originX + textPosition.x,
                y: context.originY + textPosition.y
            ),
            font: descriptor,
            color: multipliedAlpha(textColor, context.alphaMultiplier),
            clip: effectiveClip(context)
        )])
        lock.unlock()
    }

    private func effectiveClip(_ context: PaintContext) -> GMLuaPanelRect {
        let panelClip: GMLuaPanelRect
        if clippingDisabled {
            panelClip = GMLuaPanelRect(
                x: 0,
                y: 0,
                width: Double(viewportWidth),
                height: Double(viewportHeight)
            )
        } else {
            panelClip = context.clip
        }
        guard let scissorRect else { return panelClip }
        return panelClip.intersection(scissorRect) ?? GMLuaPanelRect(
            x: max(panelClip.x, scissorRect.x),
            y: max(panelClip.y, scissorRect.y),
            width: 0,
            height: 0
        )
    }

    private func multipliedAlpha(_ color: GMLuaSurfaceColor, _ multiplier: Double) -> GMLuaSurfaceColor {
        GMLuaSurfaceColor(
            red: color.red,
            green: color.green,
            blue: color.blue,
            alpha: color.alpha * min(1, max(0, multiplier)) * surfaceAlphaMultiplier
        )
    }

    /// Requires `lock` to be held. A multi-command logical operation (for
    /// example Label shadow + main glyphs) is admitted atomically so overflow
    /// never leaves only the decorative half of the operation in the frame.
    @discardableResult
    private func appendCommandsWithinBudget(
        _ candidates: [GMLuaSurfaceDrawCommand]
    ) -> Bool {
        guard !candidates.isEmpty else { return true }
        attemptedCommandCount = Self.saturatingAdd(
            attemptedCommandCount,
            candidates.count
        )

        var candidateBytes = 0
        for candidate in candidates {
            candidateBytes = Self.saturatingAdd(
                candidateBytes,
                Self.estimatedByteCount(of: candidate)
            )
        }
        let countFits = candidates.count <= maximumDrawCommandCount &&
            commands.count <= maximumDrawCommandCount - candidates.count
        let bytesFit = candidateBytes <= maximumEstimatedCommandByteCount &&
            estimatedCommandByteCount <=
                maximumEstimatedCommandByteCount - candidateBytes
        guard countFits, bytesFit else {
            droppedCommandCount = Self.saturatingAdd(
                droppedCommandCount,
                candidates.count
            )
            return false
        }
        commands.append(contentsOf: candidates)
        estimatedCommandByteCount += candidateBytes
        return true
    }

    private static func estimatedByteCount(
        of command: GMLuaSurfaceDrawCommand
    ) -> Int {
        switch command {
        case let .geometry(mesh,name,_,_):
            return 160 + mesh.vertices.count*MemoryLayout<SIMD4<Float>>.stride + (name?.count ?? 0)
        case .rectangle:
            return 128
        case let .texturedRectangle(_, _, textureName, _, _):
            return saturatingAdd(160, textureName.count)
        case let .text(value, _, font, _, _):
            return saturatingAdd(
                192,
                saturatingAdd(
                    value.count,
                    saturatingAdd(font.name.count, font.font.count)
                )
            )
        }
    }

    private static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let sum = lhs.addingReportingOverflow(rhs)
        return sum.overflow ? Int.max : sum.partialValue
    }

    fileprivate func registerFont(_ descriptor: GMLuaFontDescriptor) throws {
        let key = Self.canonicalFontName(descriptor.name)
        lock.lock()
        if customFontKeys.contains(key) {
            fontDescriptors[key] = descriptor
            lock.unlock()
            return
        }
        guard customFontKeys.count < maximumCustomFontCount else {
            rejectedFontRegistrationCount = Self.saturatingAdd(
                rejectedFontRegistrationCount,
                1
            )
            lock.unlock()
            throw LuaError.runtime(
                "surface.CreateFont: persistent custom font registry limit " +
                    "(\(maximumCustomFontCount)) exceeded"
            )
        }
        fontDescriptors[key] = descriptor
        customFontKeys.insert(key)
        lock.unlock()
    }

    fileprivate func selectFont(_ name: LuaString) throws {
        let key = Self.canonicalFontName(name)
        lock.lock()
        guard fontDescriptors[key] != nil else {
            lock.unlock()
            throw LuaError.runtime(
                "surface.SetFont: invalid font '\(name.utf8String)'"
            )
        }
        selectedFontKey = key
        lock.unlock()
    }

    private func installBuiltInFontDescriptors() {
        for (name, size) in Self.builtInFontSizes {
            let luaName = LuaString(name)
            fontDescriptors[Self.canonicalFontName(luaName)] = GMLuaFontDescriptor(
                name: luaName,
                font: "Arial",
                extended: false,
                size: size,
                weight: 500,
                blurSize: 0,
                scanlines: 0,
                antialias: true,
                underline: false,
                italic: false,
                strikeout: false,
                symbol: false,
                rotary: false,
                shadow: false,
                additive: false,
                outline: false,
                origin: .builtInUnresolved,
                hasPlatformFontBacking: false
            )
        }
    }

    /// Publicly documented ClientScheme/Derma font names. Exact platform face
    /// metadata is unresolved; named numeric fonts retain their documented
    /// height while the remaining logical descriptors use FontData's 13px
    /// default until a real scheme parser/text backend is connected.
    private static let builtInFontSizes: [String: Int] = [
        "BudgetLabel": 13,
        "CenterPrintText": 13,
        "ChatFont": 13,
        "CloseCaption_Bold": 13,
        "CloseCaption_BoldItalic": 13,
        "CloseCaption_Italic": 13,
        "CloseCaption_Normal": 13,
        "CreditsOutroText": 13,
        "CreditsText": 13,
        "DebugFixed": 13,
        "DebugFixedSmall": 13,
        "DebugOverlay": 13,
        "Default": 13,
        "DefaultFixed": 13,
        "DefaultFixedDropShadow": 13,
        "DefaultSmall": 13,
        "DefaultUnderline": 13,
        "DefaultVerySmall": 13,
        "HudDefault": 13,
        "HudHintTextLarge": 13,
        "HudHintTextSmall": 13,
        "HudSelectionNumbers": 13,
        "HudSelectionText": 13,
        "TargetID": 13,
        "TargetIDSmall": 13,
        "Trebuchet18": 18,
        "Trebuchet24": 24,
        "ClientTitleFont": 13,
        "CreditsLogo": 13,
        "CreditsOutroLogos": 13,
        "Crosshairs": 13,
        "HDRDemoText": 13,
        "HudNumbers": 13,
        "HudNumbersGlow": 13,
        "HudNumbersSmall": 13,
        "Marlett": 13,
        "QuickInfo": 13,
        "WeaponIcons": 13,
        "WeaponIconsSelected": 13,
        "WeaponIconsSmall": 13,
        "HL2MPTypeDeath": 13,
        "DermaDefault": 13,
        "DermaDefaultBold": 13,
        "DermaLarge": 32,
        "GModNotify": 13
    ]

    /// Source's font-name dictionaries are ASCII case-insensitive. Preserve
    /// arbitrary non-ASCII Lua bytes and fold only A-Z so behavior is stable
    /// across Windows and iPad locales.
    private static func canonicalFontName(_ name: LuaString) -> LuaString {
        LuaString(bytes: name.bytes.map { byte in
            (65...90).contains(byte) ? byte + 32 : byte
        })
    }
}

/// Installs the client/menu logical surface boundary used by draw.lua and the
/// Base/Sandbox UI bootstrap.
public enum GMLuaSurface {
    @discardableResult
    public static func install(
        into state: LuaState,
        typeSystem: GMLuaTypeSystem? = nil,
        languageRegistry: GMLuaLanguageRegistry? = nil,
        textMeasurer: any GMLuaTextMeasurer = GMLuaLogicalTextMeasurer(),
        maximumDrawCommandCount: Int =
            GMLuaSurfaceCommandState.defaultMaximumDrawCommandCount,
        maximumEstimatedCommandByteCount: Int =
            GMLuaSurfaceCommandState.defaultMaximumEstimatedCommandByteCount,
        maximumPersistentTextureCount: Int =
            GMLuaSurfaceCommandState.defaultMaximumPersistentTextureCount,
        maximumCustomFontCount: Int =
            GMLuaSurfaceCommandState.defaultMaximumCustomFontCount,
        maximumSoundRequestCount: Int =
            GMLuaSurfaceCommandState.defaultMaximumSoundRequestCount,
        maximumEstimatedSoundRequestByteCount: Int =
            GMLuaSurfaceCommandState.defaultMaximumEstimatedSoundRequestByteCount
    ) throws -> GMLuaSurfaceCommandState {
        let commandState = GMLuaSurfaceCommandState(
            textMeasurer: textMeasurer,
            maximumDrawCommandCount: maximumDrawCommandCount,
            maximumEstimatedCommandByteCount: maximumEstimatedCommandByteCount,
            maximumPersistentTextureCount: maximumPersistentTextureCount,
            maximumCustomFontCount: maximumCustomFontCount,
            maximumSoundRequestCount: maximumSoundRequestCount,
            maximumEstimatedSoundRequestByteCount: maximumEstimatedSoundRequestByteCount
        )
        let surfaceTable: LuaTable
        if case let .table(existing) = state.getGlobal("surface") {
            surfaceTable = existing
        } else {
            surfaceTable = LuaTable()
        }

        let playSound = LuaNativeFunctionBox(
            { [commandState] arguments in
                commandState.appendSoundRequest(
                    try safeLogicalSoundPath(arguments, function: "PlaySound")
                )
                return []
            },
            debugName: "surface.PlaySound"
        )
        try state.setRawTableValue(
            .nativeFunction(playSound),
            for: .string("PlaySound"),
            in: surfaceTable
        )

        let getTextureID = LuaNativeFunctionBox(
            { [commandState] arguments in
                guard let first = arguments.first, case let .string(name) = first else {
                    throw LuaError.runtime("bad argument #1 to 'GetTextureID' (string expected)")
                }
                return [.number(Double(try commandState.textureID(for: name)))]
            },
            debugName: "surface.GetTextureID"
        )
        try state.setRawTableValue(
            .nativeFunction(getTextureID),
            for: .string("GetTextureID"),
            in: surfaceTable
        )

        let setTexture = LuaNativeFunctionBox(
            { [commandState] arguments in
                guard let first = arguments.first, case let .number(rawIdentifier) = first else {
                    throw LuaError.runtime("bad argument #1 to 'SetTexture' (number expected)")
                }
                let truncated = rawIdentifier.rounded(.towardZero)
                guard truncated.isFinite,
                      truncated >= Double(Int32.min),
                      truncated <= Double(Int32.max) else {
                    throw LuaError.runtime("bad argument #1 to 'SetTexture' (valid texture ID expected)")
                }
                commandState.selectTexture(Int(truncated))
                return []
            },
            debugName: "surface.SetTexture"
        )
        try state.setRawTableValue(
            .nativeFunction(setTexture),
            for: .string("SetTexture"),
            in: surfaceTable
        )

        let createFont = LuaNativeFunctionBox(
            { [unowned state, commandState] arguments in
                guard let first = arguments.first, case let .string(name) = first else {
                    throw LuaError.runtime("bad argument #1 to 'CreateFont' (string expected)")
                }
                guard !name.isEmpty else {
                    throw LuaError.runtime("bad argument #1 to 'CreateFont' (non-empty string expected)")
                }
                guard arguments.count >= 2, case let .table(data) = arguments[1] else {
                    throw LuaError.runtime("bad argument #2 to 'CreateFont' (table expected)")
                }
                let descriptor = try fontDescriptor(name: name, data: data, state: state)
                try commandState.registerFont(descriptor)
                return []
            },
            debugName: "surface.CreateFont"
        )
        try state.setRawTableValue(
            .nativeFunction(createFont),
            for: .string("CreateFont"),
            in: surfaceTable
        )

        let setFont = LuaNativeFunctionBox(
            { [commandState] arguments in
                guard let first = arguments.first, case let .string(name) = first else {
                    throw LuaError.runtime("bad argument #1 to 'SetFont' (string expected)")
                }
                try commandState.selectFont(name)
                return []
            },
            debugName: "surface.SetFont"
        )
        try state.setRawTableValue(
            .nativeFunction(setFont),
            for: .string("SetFont"),
            in: surfaceTable
        )

        let getTextSize = LuaNativeFunctionBox(
            { [commandState] arguments in
                guard let first = arguments.first, case let .string(text) = first else {
                    throw LuaError.runtime("bad argument #1 to 'GetTextSize' (string expected)")
                }
                let measurement = try commandState.measureText(languageRegistry?.displayText(text) ?? text)
                return [
                    .number(Double(measurement.width)),
                    .number(Double(measurement.height))
                ]
            },
            debugName: "surface.GetTextSize"
        )
        try state.setRawTableValue(
            .nativeFunction(getTextSize),
            for: .string("GetTextSize"),
            in: surfaceTable
        )

        let setDrawColor = LuaNativeFunctionBox(
            { [unowned state, commandState] arguments in
                commandState.setDrawColor(try surfaceColor(arguments, state: state, function: "SetDrawColor"))
                return []
            },
            debugName: "surface.SetDrawColor"
        )
        let setTextColor = LuaNativeFunctionBox(
            { [unowned state, commandState] arguments in
                commandState.setTextColor(try surfaceColor(arguments, state: state, function: "SetTextColor"))
                return []
            },
            debugName: "surface.SetTextColor"
        )
        let drawRect = LuaNativeFunctionBox(
            { [commandState] arguments in
                let values = try finiteNumbers(arguments, count: 4, function: "DrawRect")
                if let renderer = commandState.worldRenderer, renderer.inCamera2D {
                    try renderer.drawCameraRectangle(values, color: commandState.currentDrawColor)
                } else {
                    commandState.appendRectangle(
                        x: values[0], y: values[1], width: values[2], height: values[3]
                    )
                }
                return []
            },
            debugName: "surface.DrawRect"
        )
        let drawOutlinedRect = LuaNativeFunctionBox(
            { [commandState] arguments in
                let values = try finiteNumbers(
                    arguments,
                    count: 4,
                    function: "DrawOutlinedRect"
                )
                let thickness: Double
                if arguments.indices.contains(4) {
                    switch arguments[4] {
                    case .nilValue:
                        thickness = 1
                    case let .number(value) where value.isFinite:
                        thickness = value
                    default:
                        throw LuaError.runtime(
                            "bad argument #5 to 'DrawOutlinedRect' (finite number expected)"
                        )
                    }
                } else {
                    thickness = 1
                }
                commandState.appendOutlinedRectangle(
                    x: values[0],
                    y: values[1],
                    width: values[2],
                    height: values[3],
                    thickness: thickness
                )
                return []
            },
            debugName: "surface.DrawOutlinedRect"
        )
        let setTextPos = LuaNativeFunctionBox(
            { [commandState] arguments in
                let values = try finiteNumbers(arguments, count: 2, function: "SetTextPos")
                commandState.setTextPosition(x: values[0], y: values[1])
                return []
            },
            debugName: "surface.SetTextPos"
        )
        let drawText = LuaNativeFunctionBox(
            { [commandState] arguments in
                guard let first = arguments.first, case let .string(value) = first else {
                    throw LuaError.runtime("bad argument #1 to 'DrawText' (string expected)")
                }
                try commandState.appendText(languageRegistry?.displayText(value) ?? value)
                return []
            },
            debugName: "surface.DrawText"
        )
        let drawTexturedRect = LuaNativeFunctionBox(
            { [commandState] arguments in
                let values = try finiteNumbers(arguments, count: 4, function: "DrawTexturedRect")
                try commandState.appendTexturedRectangle(
                    x: values[0], y: values[1], width: values[2], height: values[3],
                    uv: GMLuaPanelRect(x: 0, y: 0, width: 1, height: 1)
                )
                return []
            },
            debugName: "surface.DrawTexturedRect"
        )
        let drawTexturedRectUV = LuaNativeFunctionBox(
            { [commandState] arguments in
                let values = try finiteNumbers(arguments, count: 8, function: "DrawTexturedRectUV")
                try commandState.appendTexturedRectangle(
                    x: values[0], y: values[1], width: values[2], height: values[3],
                    uv: GMLuaPanelRect(
                        x: values[4], y: values[5],
                        width: values[6] - values[4], height: values[7] - values[5]
                    )
                )
                return []
            },
            debugName: "surface.DrawTexturedRectUV"
        )
        let drawLine = LuaNativeFunctionBox({ [commandState] args in
            let xy = try finiteNumbers(args,count:4,function:"DrawLine").map { Float($0.rounded(.towardZero)) }
            commandState.appendShape([.init(xy[0],xy[1],0,0),.init(xy[2],xy[3],1,1)],lines:true)
            return []
        },debugName:"surface.DrawLine")
        let drawCircle = LuaNativeFunctionBox({ [commandState,unowned state] args in
            let a = try finiteNumbers(args,count:3,function:"DrawCircle").map { Float($0.rounded(.towardZero)) }
            guard a[2] > 0 && a[2] < 1e8 else { return [] }
            let tint = try surfaceColor(Array(args.dropFirst(3)),state:state,function:"DrawCircle")
            // CMatSystemSurface::DrawOutlinedCircle submits a list of
            // individually clipped lines, never closing across a clipped arc.
            let count = min(512,max(12,Int(ceil(2*Float.pi*a[2]))))
            var vertices = [SIMD4<Float>]()
            var start = SIMD4<Float>(a[0]+a[2],a[1],1,0.5)
            for i in 1...count {
                let angle = Float(i)*(2*Float.pi/Float(count))
                let c = cos(angle), s = sin(angle)
                let end = SIMD4<Float>(a[0]+a[2]*c,a[1]+a[2]*s,(c+1)*0.5,(s+1)*0.5)
                vertices.append(start); vertices.append(end)
                start = end
            }
            commandState.appendShape(vertices,lines:true,tint:tint)
            return []
        },debugName:"surface.DrawCircle")
        let drawPoly = LuaNativeFunctionBox({ [commandState,unowned state] args in
            guard let first = args.first, case let .table(list) = first else {
                throw LuaError.runtime("surface.DrawPoly expects a vertex table")
            }
            var points = [SIMD4<Float>]()
            for i in 1...4097 {
                let value = try state.rawTableValue(for:.number(Double(i)),in:list)
                if case .nilValue = value { break }
                guard i <= 4096, case let .table(vertex) = value else {
                    throw LuaError.runtime("invalid surface.DrawPoly vertex \(i)")
                }
                func component(_ name: String, optional: Bool = false) throws -> Float {
                    let field = try rawField(name,data:vertex,state:state)
                    if optional, case .nilValue = field { return 0 }
                    guard case let .number(n) = field, Float(n).isFinite else {
                        throw LuaError.runtime("invalid surface.DrawPoly \(name) at vertex \(i)")
                    }
                    return Float(n)
                }
                points.append(try .init(component("x"),component("y"),component("u",optional:true),
                                        component("v",optional:true)))
            }
            commandState.appendShape(points)
            return []
        },debugName:"surface.DrawPoly")
        let drawTexturedRectRotated = LuaNativeFunctionBox(
            { [commandState] arguments in
                let values = try finiteNumbers(arguments, count: 5, function: "DrawTexturedRectRotated")
                let angle = values[4].truncatingRemainder(dividingBy: 360)
                if angle != 0 && abs(angle) != 180 {
                    guard values[2] > 0 && values[3] > 0 else { return [] }
                    let rad = angle * .pi / 180
                    let c = cos(rad), s = sin(rad)
                    func corner(_ u: Double, _ v: Double) -> SIMD4<Float> {
                        let x = (u-0.5)*values[2], y = (v-0.5)*values[3]
                        return .init(Float(values[0]+x*c+y*s),Float(values[1]-x*s+y*c),Float(u),Float(v))
                    }
                    commandState.appendShape([corner(0,0),corner(1,0),corner(1,1),corner(0,1)],requiresTexture:true)
                    return []
                }
                let flipped = abs(angle) == 180
                try commandState.appendTexturedRectangle(
                    x: values[0] - values[2] / 2,
                    y: values[1] - values[3] / 2,
                    width: values[2], height: values[3],
                    uv: GMLuaPanelRect(
                        x: flipped ? 1 : 0, y: flipped ? 1 : 0,
                        width: flipped ? -1 : 1, height: flipped ? -1 : 1
                    )
                )
                return []
            },
            debugName: "surface.DrawTexturedRectRotated"
        )
        let setMaterial = LuaNativeFunctionBox(
            { [commandState] arguments in
                guard let first = arguments.first,
                      let descriptor = GMLuaTypeSystem.typedObject(from: first)?.payload
                        as? GMLuaMaterialDescriptor else {
                    throw LuaError.runtime("bad argument #1 to 'SetMaterial' (IMaterial expected)")
                }
                try commandState.selectTexture(named: descriptor.surfaceTexturePath ?? descriptor.path)
                return []
            },
            debugName: "surface.SetMaterial"
        )
        let disableClipping = LuaNativeFunctionBox(
            { [commandState] arguments in
                guard let first = arguments.first, case let .boolean(disabled) = first else {
                    throw LuaError.runtime("bad argument #1 to 'DisableClipping' (boolean expected)")
                }
                return [.boolean(commandState.setClippingDisabled(disabled))]
            },
            debugName: "DisableClipping"
        )
        let getScissorRect = LuaNativeFunctionBox(
            { [commandState] _ in
                guard let rect = commandState.panelScissorRect() else {
                    return [.boolean(false), .number(0), .number(0), .number(0), .number(0)]
                }
                return [
                    .boolean(true), .number(rect.x), .number(rect.y),
                    .number(rect.x + rect.width), .number(rect.y + rect.height)
                ]
            },
            debugName: "surface.GetScissorRect"
        )
        func colorGetter(_ name: String, text: Bool) -> LuaNativeFunctionBox {
            LuaNativeFunctionBox({ [unowned state, weak typeSystem, commandState] _ in
                let color = text ? commandState.currentTextColor : commandState.currentDrawColor
                let table = LuaTable()
                table.metatable = typeSystem?.metatable(named: "Color")
                for (key, value) in [("r", color.red), ("g", color.green),
                                     ("b", color.blue), ("a", color.alpha)] {
                    try state.setRawTableValue(.number(value), for: .string(LuaString(key)), in: table)
                }
                return [.table(table)]
            }, debugName: "surface.\(name)")
        }
        let getAlphaMultiplier = LuaNativeFunctionBox(
            { [commandState] _ in [.number(commandState.currentAlphaMultiplier)] },
            debugName: "surface.GetAlphaMultiplier"
        )
        let setAlphaMultiplier = LuaNativeFunctionBox(
            { [commandState] arguments in
                let values = try finiteNumbers(arguments, count: 1, function: "SetAlphaMultiplier")
                commandState.setAlphaMultiplier(values[0])
                return []
            },
            debugName: "surface.SetAlphaMultiplier"
        )
        for (name, function) in [
            ("GetScissorRect", getScissorRect), ("SetAlphaMultiplier", setAlphaMultiplier),
            ("GetDrawColor", colorGetter("GetDrawColor", text: false)),
            ("GetTextColor", colorGetter("GetTextColor", text: true)),
            ("GetAlphaMultiplier", getAlphaMultiplier),
            ("SetDrawColor", setDrawColor), ("SetTextColor", setTextColor),
            ("DrawRect", drawRect), ("DrawOutlinedRect", drawOutlinedRect),
            ("SetTextPos", setTextPos),
            ("DrawText", drawText), ("DrawTexturedRect", drawTexturedRect),
            ("DrawTexturedRectUV", drawTexturedRectUV), ("SetMaterial", setMaterial),
            ("DrawLine",drawLine), ("DrawPoly",drawPoly), ("DrawCircle",drawCircle),
            ("DrawTexturedRectRotated", drawTexturedRectRotated),
            ("DisableClipping", disableClipping)
        ] {
            try state.setRawTableValue(
                .nativeFunction(function),
                for: .string(LuaString(name)),
                in: surfaceTable
            )
        }

        // DisableClipping is a global engine function in GMod. Keep the
        // surface alias as a compatibility convenience, but do not require
        // shipped Derma Lua to call a non-existent namespaced API.
        state.setGlobal("DisableClipping", value: .nativeFunction(disableClipping))
        state.setGlobal("surface", value: .table(surfaceTable))
        state.setGlobal("FrameNumber", value: .nativeFunction(LuaNativeFunctionBox(
            { [commandState] _ in [.number(Double(commandState.frameNumber))] },
            debugName: "FrameNumber"
        )))

        let textureFilters = LuaTable()
        for (name, rawValue) in [
            ("NONE", GMLuaTextureFilter.none.rawValue),
            ("POINT", GMLuaTextureFilter.point.rawValue),
            ("LINEAR", GMLuaTextureFilter.linear.rawValue),
            ("ANISOTROPIC", GMLuaTextureFilter.anisotropic.rawValue)
        ] {
            try state.setRawTableValue(
                .number(Double(rawValue)),
                for: .string(LuaString(name)),
                in: textureFilters
            )
        }
        state.setGlobal("TEXFILTER", value: .table(textureFilters))

        let renderTable: LuaTable
        if case let .table(existing) = state.getGlobal("render") {
            renderTable = existing
        } else {
            renderTable = LuaTable()
        }
        let pushFilterMin = LuaNativeFunctionBox(
            { [commandState] arguments in
                commandState.pushTextureFilter(
                    try textureFilter(arguments, function: "PushFilterMin"),
                    minification: true
                )
                return []
            },
            debugName: "render.PushFilterMin"
        )
        let pushFilterMag = LuaNativeFunctionBox(
            { [commandState] arguments in
                commandState.pushTextureFilter(
                    try textureFilter(arguments, function: "PushFilterMag"),
                    minification: false
                )
                return []
            },
            debugName: "render.PushFilterMag"
        )
        let popFilterMin = LuaNativeFunctionBox(
            { [commandState] _ in
                try commandState.popTextureFilter(minification: true)
                return []
            },
            debugName: "render.PopFilterMin"
        )
        let popFilterMag = LuaNativeFunctionBox(
            { [commandState] _ in
                try commandState.popTextureFilter(minification: false)
                return []
            },
            debugName: "render.PopFilterMag"
        )
        let setScissorRect = LuaNativeFunctionBox(
            { [commandState] arguments in
                let values = try finiteNumbers(
                    arguments,
                    count: 4,
                    function: "SetScissorRect"
                )
                guard arguments.indices.contains(4),
                      case let .boolean(enabled) = arguments[4] else {
                    throw LuaError.runtime(
                        "bad argument #5 to 'SetScissorRect' (boolean expected)"
                    )
                }
                commandState.setScissorRect(
                    startX: values[0],
                    startY: values[1],
                    endX: values[2],
                    endY: values[3],
                    enabled: enabled
                )
                return []
            },
            debugName: "render.SetScissorRect"
        )
        for (name, function) in [
            ("PushFilterMin", pushFilterMin), ("PushFilterMag", pushFilterMag),
            ("PopFilterMin", popFilterMin), ("PopFilterMag", popFilterMag),
            ("SetScissorRect", setScissorRect)
        ] {
            try state.setRawTableValue(
                .nativeFunction(function),
                for: .string(LuaString(name)),
                in: renderTable
            )
        }
        state.setGlobal("render", value: .table(renderTable))
        return commandState
    }

    private static func textureFilter(
        _ arguments: [LuaValue],
        function: String
    ) throws -> GMLuaTextureFilter {
        let value = try finiteNumbers(arguments, count: 1, function: function)[0]
        guard value.rounded(.towardZero) == value,
              value >= Double(GMLuaTextureFilter.none.rawValue),
              value <= Double(GMLuaTextureFilter.anisotropic.rawValue),
              let filter = GMLuaTextureFilter(rawValue: Int(value)) else {
            throw LuaError.runtime(
                "bad argument #1 to '\(function)' (valid TEXFILTER expected)"
            )
        }
        return filter
    }

    private static func safeLogicalSoundPath(
        _ arguments: [LuaValue],
        function: String
    ) throws -> LuaString {
        guard let first = arguments.first, case let .string(path) = first else {
            throw LuaError.runtime(
                "bad argument #1 to '\(function)' (string expected)"
            )
        }
        let bytes = path.bytes
        guard !bytes.isEmpty, bytes.count <= 259,
              bytes.first != 47, bytes.first != 92,
              !bytes.contains(0), !bytes.contains(58) else {
            throw LuaError.runtime(
                "bad argument #1 to '\(function)' (safe relative sound path expected)"
            )
        }

        var component: [UInt8] = []
        func componentIsTraversal() -> Bool {
            component == [46] || component == [46, 46]
        }
        for byte in bytes {
            if byte == 47 || byte == 92 {
                guard !componentIsTraversal() else {
                    throw LuaError.runtime(
                        "bad argument #1 to '\(function)' " +
                            "(safe relative sound path expected)"
                    )
                }
                component.removeAll(keepingCapacity: true)
            } else {
                component.append(byte)
            }
        }
        guard !componentIsTraversal() else {
            throw LuaError.runtime(
                "bad argument #1 to '\(function)' (safe relative sound path expected)"
            )
        }
        return path
    }

    private static func finiteNumbers(
        _ arguments: [LuaValue],
        count: Int,
        function: String
    ) throws -> [Double] {
        guard arguments.count >= count else {
            throw LuaError.runtime("bad argument count to '\(function)'")
        }
        return try (0..<count).map { index in
            guard case let .number(value) = arguments[index], value.isFinite else {
                throw LuaError.runtime(
                    "bad argument #\(index + 1) to '\(function)' (finite number expected)"
                )
            }
            return value
        }
    }

    private static func surfaceColor(
        _ arguments: [LuaValue],
        state: LuaState,
        function: String
    ) throws -> GMLuaSurfaceColor {
        if let first = arguments.first, case let .table(table) = first {
            func component(_ name: String) throws -> Double {
                guard case let .number(value) = try state.rawTableValue(
                    for: .string(LuaString(name)), in: table
                ), value.isFinite else {
                    throw LuaError.runtime("bad Color.\(name) passed to '\(function)'")
                }
                return value
            }
            return try GMLuaSurfaceColor(
                red: component("r"), green: component("g"),
                blue: component("b"), alpha: component("a")
            )
        }
        let values = try finiteNumbers(arguments, count: 3, function: function)
        let alpha: Double
        if arguments.indices.contains(3) {
            guard case let .number(value) = arguments[3], value.isFinite else {
                throw LuaError.runtime(
                    "bad argument #4 to '\(function)' (finite number expected)"
                )
            }
            alpha = value
        } else {
            alpha = 255
        }
        return GMLuaSurfaceColor(
            red: values[0], green: values[1], blue: values[2], alpha: alpha
        )
    }

    private static func fontDescriptor(
        name: LuaString,
        data: LuaTable,
        state: LuaState
    ) throws -> GMLuaFontDescriptor {
        GMLuaFontDescriptor(
            name: name,
            font: try stringField("font", default: "Arial", data: data, state: state),
            extended: try booleanField("extended", default: false, data: data, state: state),
            size: try integerField(
                "size", default: 13, range: 4...255, data: data, state: state
            ),
            weight: try integerField(
                "weight", default: 500, range: Int(Int32.min)...Int(Int32.max),
                data: data, state: state
            ),
            blurSize: try integerField(
                "blursize", default: 0, range: 0...80, data: data, state: state
            ),
            scanlines: try integerField(
                "scanlines", default: 0, range: Int(Int32.min)...Int(Int32.max),
                data: data, state: state
            ),
            antialias: try booleanField("antialias", default: true, data: data, state: state),
            underline: try booleanField("underline", default: false, data: data, state: state),
            italic: try booleanField("italic", default: false, data: data, state: state),
            strikeout: try booleanField("strikeout", default: false, data: data, state: state),
            symbol: try booleanField("symbol", default: false, data: data, state: state),
            rotary: try booleanField("rotary", default: false, data: data, state: state),
            shadow: try booleanField("shadow", default: false, data: data, state: state),
            additive: try booleanField("additive", default: false, data: data, state: state),
            outline: try booleanField("outline", default: false, data: data, state: state),
            origin: .customUnresolved,
            hasPlatformFontBacking: false
        )
    }

    private static func rawField(
        _ name: String,
        data: LuaTable,
        state: LuaState
    ) throws -> LuaValue {
        try state.rawTableValue(for: .string(LuaString(name)), in: data)
    }

    private static func stringField(
        _ name: String,
        default defaultValue: LuaString,
        data: LuaTable,
        state: LuaState
    ) throws -> LuaString {
        switch try rawField(name, data: data, state: state) {
        case .nilValue:
            return defaultValue
        case let .string(value):
            guard value.count <= 31 else {
                throw LuaError.runtime("FontData.\(name) exceeds the 31-byte engine limit")
            }
            return value
        default:
            throw LuaError.runtime("FontData.\(name) must be a string")
        }
    }

    private static func booleanField(
        _ name: String,
        default defaultValue: Bool,
        data: LuaTable,
        state: LuaState
    ) throws -> Bool {
        switch try rawField(name, data: data, state: state) {
        case .nilValue:
            return defaultValue
        case let .boolean(value):
            return value
        default:
            throw LuaError.runtime("FontData.\(name) must be a boolean")
        }
    }

    private static func integerField(
        _ name: String,
        default defaultValue: Int,
        range: ClosedRange<Int>,
        data: LuaTable,
        state: LuaState
    ) throws -> Int {
        switch try rawField(name, data: data, state: state) {
        case .nilValue:
            return defaultValue
        case let .number(value):
            let truncated = value.rounded(.towardZero)
            guard truncated.isFinite else {
                throw LuaError.runtime("FontData.\(name) must be a finite integer")
            }
            // Clamp in Double space before converting so very large finite
            // Lua numbers cannot overflow Swift's fixed-width Int.
            let clamped = min(
                max(truncated, Double(range.lowerBound)),
                Double(range.upperBound)
            )
            return Int(clamped)
        default:
            throw LuaError.runtime("FontData.\(name) must be a number")
        }
    }
}
