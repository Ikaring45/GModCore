import Foundation
import Dispatch
import GModLua

/// Opt-in CPU diagnostics, not GPU timing. No clock reads occur when the
/// observer is absent. Values cover successful frame stages only.
public struct GMLuaVGUIFrameProfile: Equatable, Sendable {
    public let layoutNanoseconds: UInt64
    public let callbackNanoseconds: UInt64
    public let treeNanoseconds: UInt64
    public let paintNanoseconds: UInt64
}

/// Value-only foreground color retained by the logical VGUI host.
///
/// Components intentionally remain Lua numbers. The public GLua contract does
/// not define out-of-range conversion, so this layer does not invent an 8-bit
/// clamp that could disagree with the native engine.
public struct GMLuaPanelColorSnapshot: Equatable, Sendable {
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

/// Value-only copy of `Panel:SetExpensiveShadow` state for Label controls.
/// A distance of zero retains the supplied color but disables shadow drawing;
/// that disable meaning is inferred from the stock DCategoryHeader closed-state
/// call site rather than from a separately documented getter contract.
public struct GMLuaTextShadowSnapshot: Equatable, Sendable {
    public let distance: Double
    public let color: GMLuaPanelColorSnapshot

    public init(distance: Double, color: GMLuaPanelColorSnapshot) {
        self.distance = distance
        self.color = color
    }
}

/// Inspectable logical state for an engine text panel.
///
/// This is not a renderer object. Font names are kept independently from the
/// current `surface` font, matching VGUI's per-panel font selection.
public struct GMLuaTextPanelStateSnapshot: Equatable, Sendable {
    public let panelIdentifier: Int
    public let engineClassName: String
    public let requestedClassName: String
    public let text: LuaString
    public let fontName: LuaString
    public let foregroundColor: GMLuaPanelColorSnapshot?
    public let contentAlignment: Int
    public let allowsNonASCIICharacters: Bool
    /// Native TextEntry caret offset in decoded text characters. Non-TextEntry
    /// controls expose `nil` because they do not share this editing state.
    public let caretPosition: Int?
    public let textInsetX: Int
    public let textInsetY: Int
    public let wrapsText: Bool
    public let expensiveShadow: GMLuaTextShadowSnapshot?

    public init(
        panelIdentifier: Int,
        engineClassName: String,
        requestedClassName: String,
        text: LuaString,
        fontName: LuaString,
        foregroundColor: GMLuaPanelColorSnapshot?,
        contentAlignment: Int,
        allowsNonASCIICharacters: Bool,
        caretPosition: Int? = nil,
        textInsetX: Int = 0,
        textInsetY: Int = 0,
        wrapsText: Bool = false,
        expensiveShadow: GMLuaTextShadowSnapshot? = nil
    ) {
        self.panelIdentifier = panelIdentifier
        self.engineClassName = engineClassName
        self.requestedClassName = requestedClassName
        self.text = text
        self.fontName = fontName
        self.foregroundColor = foregroundColor
        self.contentAlignment = contentAlignment
        self.allowsNonASCIICharacters = allowsNonASCIICharacters
        self.caretPosition = caretPosition
        self.textInsetX = textInsetX
        self.textInsetY = textInsetY
        self.wrapsText = wrapsText
        self.expensiveShadow = expensiveShadow
    }
}

/// Renderer-neutral lifecycle for a native HTML panel's root document.
///
/// `loading` begins at `OpenURL`/`SetHTML`. A platform HTML renderer must
/// resolve that exact request through `resolveHTMLDocumentLoad`; the logical
/// Engine layer does not invent an immediate successful page load.
public enum GMLuaHTMLDocumentLoadState: Equatable, Sendable {
    case idle
    case loading
    case ready
    case failed
}

public enum GMLuaHTMLDocumentLoadResult: Equatable, Sendable {
    case succeeded
    case failed(message: String)
}

/// One native JavaScript callback endpoint registered by stock `DHTML`.
/// Invocation and DOM execution remain owned by the platform HTML renderer;
/// this value preserves the stock registration boundary without fabricating it.
public struct GMLuaHTMLJavaScriptCallbackSnapshot: Equatable, Sendable {
    public let objectName: LuaString
    public let callbackName: LuaString

    public init(objectName: LuaString, callbackName: LuaString) {
        self.objectName = objectName
        self.callbackName = callbackName
    }
}

public struct GMLuaHTMLPanelStateSnapshot: Equatable, Sendable {
    public let panelIdentifier: Int
    public let requestedClassName: String
    public let state: GMLuaHTMLDocumentLoadState
    public let requestIdentifier: UInt64
    public let url: LuaString?
    public let html: LuaString?
    public let failureMessage: String?
    public let javascriptObjects: [LuaString]
    public let javascriptCallbacks: [GMLuaHTMLJavaScriptCallbackSnapshot]

    public init(
        panelIdentifier: Int,
        requestedClassName: String,
        state: GMLuaHTMLDocumentLoadState,
        requestIdentifier: UInt64,
        url: LuaString?,
        html: LuaString?,
        failureMessage: String?,
        javascriptObjects: [LuaString],
        javascriptCallbacks: [GMLuaHTMLJavaScriptCallbackSnapshot]
    ) {
        self.panelIdentifier = panelIdentifier
        self.requestedClassName = requestedClassName
        self.state = state
        self.requestIdentifier = requestIdentifier
        self.url = url
        self.html = html
        self.failureMessage = failureMessage
        self.javascriptObjects = javascriptObjects
        self.javascriptCallbacks = javascriptCallbacks
    }
}

/// Renderer-neutral state retained by native `ModelImage` panels.
///
/// The Engine target can preserve the exact model/skin/bodygroup request used
/// by stock `SpawnIcon`, but it has no 3D thumbnail renderer. Consumers must
/// treat `previewState == .unavailable` as an explicit compatibility boundary,
/// not as evidence that a preview bitmap was generated.
public enum GMLuaModelImagePreviewState: Equatable, Sendable {
    case unavailable
    /// Mounted PNG selected by native paint. GPU upload happens later.
    case mountedPNG(LuaString)
}

public struct GMLuaModelImageStateSnapshot: Equatable, Sendable {
    public let panelIdentifier: Int
    public let requestedClassName: String
    public let modelPath: LuaString?
    public let skin: Int
    public let bodyGroups: LuaString?
    public let spawnIconName: LuaString?
    public let previewState: GMLuaModelImagePreviewState

    public init(
        panelIdentifier: Int,
        requestedClassName: String,
        modelPath: LuaString?,
        skin: Int,
        bodyGroups: LuaString?,
        spawnIconName: LuaString?,
        previewState: GMLuaModelImagePreviewState
    ) {
        self.panelIdentifier = panelIdentifier
        self.requestedClassName = requestedClassName
        self.modelPath = modelPath
        self.skin = skin
        self.bodyGroups = bodyGroups
        self.spawnIconName = spawnIconName
        self.previewState = previewState
    }
}

/// One unknown VGUI method invocation observed by the native Panel boundary.
/// Merely reading a missing member does not append a diagnostic. The source
/// and line identify the Lua caller when the interpreter exposes both values.
public struct GMLuaVGUIMissingMethodDiagnostic: Equatable, Sendable {
    public let panelIdentifier: Int
    public let engineClassName: String
    public let requestedClassName: String
    public let methodName: String
    public let source: String
    public let line: Int?

    public var sourceLocation: String {
        guard let line else { return source }
        return "\(source):\(line)"
    }

    public var logLine: String {
        "[VGUI][MISSING] class=\(requestedClassName) method=\(methodName) " +
            "source=\(sourceLocation)"
    }
}

public struct GMLuaPanelRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func contains(x: Double, y: Double) -> Bool {
        x >= self.x && y >= self.y && x < self.x + width && y < self.y + height
    }

    public func intersection(_ other: GMLuaPanelRect) -> GMLuaPanelRect? {
        let minimumX = max(x, other.x)
        let minimumY = max(y, other.y)
        let maximumX = min(x + width, other.x + other.width)
        let maximumY = min(y + height, other.y + other.height)
        guard maximumX > minimumX, maximumY > minimumY else { return nil }
        return GMLuaPanelRect(
            x: minimumX,
            y: minimumY,
            width: maximumX - minimumX,
            height: maximumY - minimumY
        )
    }
}

public enum GMLuaPanelDock: Int, Sendable, Equatable {
    case none = 0
    case fill = 1
    case left = 2
    case right = 3
    case top = 4
    case bottom = 5
}

/// Selects the renderer-owned portion of the live CLIENT VGUI tree.
/// `overlay` is the engine `GetOverlayPanel` subtree used by stock notices;
/// it deliberately excludes unrelated WorldPanel roots while no Q/C menu owns
/// the foreground Surface scene.
public enum GMLuaVGUIRenderScope: Sendable, Equatable {
    case all
    case overlay
}

/// Immutable renderer-facing state. A snapshot proves logical geometry exists;
/// it does not by itself claim that a drawable was submitted.
public struct GMLuaPanelRenderSnapshot: Equatable, Sendable {
    public let identifier: Int
    public let parentIdentifier: Int?
    public let engineClassName: String
    public let requestedClassName: String
    public let frame: GMLuaPanelRect
    /// Normal panel/ancestor intersection used by default native drawing and
    /// hit-testing. `Panel:NoClipping` deliberately does not widen this.
    public let clipRect: GMLuaPanelRect
    /// Clip used only while invoking this panel's Lua `Paint`/`PaintOver`.
    /// Garry's Mod's `Panel:NoClipping(true)` disables the parent-bound clip
    /// for those hooks without unclipping native Label text or pointer input.
    public let paintClipRect: GMLuaPanelRect
    public let paintClippingDisabled: Bool
    public let zPosition: Double
    public let alpha: Double
    public let mouseInputEnabled: Bool
    public let keyboardInputEnabled: Bool
    /// Raw `Panel:IsPopup` state. Popup tier ordering is applied by the
    /// registry before this value-only snapshot is emitted.
    public let isPopup: Bool
    /// Whether this panel permits the host to pass the same pointer through
    /// to the world. This value alone never synthesizes a world attack.
    public let worldClicker: Bool
    public let cursorName: String
    public let drawOnTop: Bool
    public let drawOnTopOrder: UInt64?
    public let text: LuaString
    public let fontName: LuaString
    public let foregroundColor: GMLuaPanelColorSnapshot?
    public let contentAlignment: Int
    public let textInsetX: Int
    public let textInsetY: Int
    public let wrapsText: Bool
    public let expensiveShadow: GMLuaTextShadowSnapshot?
    public let imageName: LuaString?
}

public enum GMLuaPointerButton: Int, Sendable, Equatable {
    case primary = 107
    case secondary = 108
}

public enum GMLuaPointerPhase: Sendable, Equatable {
    case moved
    case began
    case ended
    case cancelled
    case scroll(delta: Double)
}

public struct GMLuaPointerDispatchResult: Sendable, Equatable {
    public let hitPanelIdentifier: Int?
    /// Effective WorldClicker state from the hit panel through its ancestor
    /// chain. Hosts can use it with `hitPanelIdentifier` to decide pass-through;
    /// dispatch itself does not create a world command or attack. Panel render
    /// snapshots and `Panel:IsWorldClicker` continue to expose raw local state.
    public let worldClicker: Bool
    public let callbackNames: [String]
    public let clicked: Bool
    public let doubleClicked: Bool
}

// One immutable observation, shared by paint and hit testing. This holds
// no panel references or Lua values and is accessed under the registry lock.
private final class GMLuaPanelTreeCache {
    struct Entry {
        enum Visit {
            case paint(Int)
            case paintOver(Int)
        }

        let width: Int
        let height: Int
        let scope: GMLuaVGUIRenderScope
        let input: [GMLuaPanelRenderSnapshot]
        let paint: [GMLuaPanelRenderSnapshot]
        let visits: [Visit]
        private let inputIndices: [Int: Int]

        init(width: Int, height: Int, scope: GMLuaVGUIRenderScope,
             input: [GMLuaPanelRenderSnapshot], paint: [GMLuaPanelRenderSnapshot]) {
            self.width = width
            self.height = height
            self.scope = scope
            self.input = input
            self.paint = paint
            var indices: [Int: Int] = [:]
            indices.reserveCapacity(input.count)
            for index in input.indices { indices[input[index].identifier] = index }
            inputIndices = indices

            // Each paint layer is already in preorder. Close ancestors when
            // leaving their subtree. A popup or independently raised child
            // starts a new root, even if its owner was the preceding panel.
            var visits: [Visit] = []
            visits.reserveCapacity(paint.count * 2)
            var ancestors: [Int] = []
            for (index, panel) in paint.enumerated() {
                while let parent = ancestors.last {
                    if !panel.isPopup, panel.parentIdentifier == paint[parent].identifier,
                       panel.drawOnTopOrder == paint[parent].drawOnTopOrder { break }
                    visits.append(.paintOver(ancestors.removeLast()))
                }
                visits.append(.paint(index))
                ancestors.append(index)
            }
            for parent in ancestors.reversed() { visits.append(.paintOver(parent)) }
            self.visits = visits
        }

        subscript(identifier: Int) -> GMLuaPanelRenderSnapshot? {
            guard let index = inputIndices[identifier] else { return nil }
            return input[index]
        }
    }

    var entry: Entry?
    var builds: UInt64 = 0
    func invalidate() { entry = nil }

    func lookup(width: Int, height: Int, scope: GMLuaVGUIRenderScope) -> Entry? {
        guard let entry, entry.width == width, entry.height == height, entry.scope == scope else { return nil }
        return entry
    }
}

private final class GMLuaPanelValue: @unchecked Sendable {
    let identifier: Int
    let engineClassName: String
    let instanceTable = LuaTable()
    // Watch the fields consumed by docking, clipping, ordering and snapshots.
    // Paint, Think and animation callbacks still run on every requested frame.
    var treeCache: GMLuaPanelTreeCache?
    var requestedClassName: String { didSet { if oldValue != requestedClassName { treeCache?.invalidate() } } }
    var name: String
    var parentIdentifier: Int? { didSet { if oldValue != parentIdentifier { treeCache?.invalidate() } } }
    var isParentedToHUD = false { didSet { if oldValue != isParentedToHUD { treeCache?.invalidate() } } }
    var x = 0.0 { didSet { if oldValue != x { treeCache?.invalidate() } } }
    var y = 0.0 { didSet { if oldValue != y { treeCache?.invalidate() } } }
    // Valve Panel::Init constructs the native control at 64x24 before any
    // scripted Init callback runs. Stock containers use this baseline while
    // their first deferred layout pass is still converging.
    var width = 64.0 { didSet { if oldValue != width { treeCache?.invalidate() } } }
    var height = 24.0 { didSet { if oldValue != height { treeCache?.invalidate() } } }
    var alpha = 255.0 { didSet { if oldValue != alpha { treeCache?.invalidate() } } }
    var isVisible = true { didSet { if oldValue != isVisible { treeCache?.invalidate() } } }
    var isEnabled = true { didSet { if oldValue != isEnabled { treeCache?.invalidate() } } }
    var mouseInputEnabled = true { didSet { if oldValue != mouseInputEnabled { treeCache?.invalidate() } } }
    var keyboardInputEnabled = true { didSet { if oldValue != keyboardInputEnabled { treeCache?.invalidate() } } }
    var isPopup = false { didSet { if oldValue != isPopup { treeCache?.invalidate() } } }
    var popupStackOrder: UInt64 = 0 { didSet { if oldValue != popupStackOrder { treeCache?.invalidate() } } }
    var isWorldClicker = false { didSet { if oldValue != isWorldClicker { treeCache?.invalidate() } } }
    var isFocusTopLevel = false
    // Panel:Remove invalidates the typed object immediately, but native VGUI
    // retains the panel until the following frame. This flag represents that
    // observable interval without pretending the panel is still valid.
    var isMarkedForDeletion = false { didSet { if oldValue != isMarkedForDeletion { treeCache?.invalidate() } } }
    var cursorName = "none" { didSet { if oldValue != cursorName { treeCache?.invalidate() } } }
    var drawOnTopOrder: UInt64? { didSet { if oldValue != drawOnTopOrder { treeCache?.invalidate() } } }
    var paintBackgroundEnabled = true
    var paintBorderEnabled = true
    var zPosition = 0.0 { didSet { if oldValue != zPosition { treeCache?.invalidate() } } }
    var siblingOrder: Int { didSet { if oldValue != siblingOrder { treeCache?.invalidate() } } }
    var isLayoutInvalidated = false
    var isPerformingLayout = false
    var receivedLayoutResize = false
    var text = LuaString(bytes: []) { didSet { if oldValue != text { treeCache?.invalidate() } } }
    var fontName = LuaString("Default") { didSet { if oldValue != fontName { treeCache?.invalidate() } } }
    var textInsetX = 0 { didSet { if oldValue != textInsetX { treeCache?.invalidate() } } }
    var textInsetY = 0 { didSet { if oldValue != textInsetY { treeCache?.invalidate() } } }
    var wrapsText = false { didSet { if oldValue != wrapsText { treeCache?.invalidate() } } }
    var textImageWidth = 0
    var textImageHeight = 0
    var sizeChangeDispatchDepth = 0
    var parentChangeDispatchDepth = 0
    var foregroundColor: GMLuaPanelColorSnapshot? { didSet { if oldValue != foregroundColor { treeCache?.invalidate() } } }
    var contentAlignment = 5 { didSet { if oldValue != contentAlignment { treeCache?.invalidate() } } }
    var allowsNonASCIICharacters = false
    var allowsNumericInputOnly = false
    var maximumCharacterCount = -1
    var caretPosition = 0
    var expensiveShadow: GMLuaTextShadowSnapshot? { didSet { if oldValue != expensiveShadow { treeCache?.invalidate() } } }
    var dock = GMLuaPanelDock.none { didSet { if oldValue != dock { treeCache?.invalidate() } } }
    var dockMargin = (left: 0.0, top: 0.0, right: 0.0, bottom: 0.0) { didSet { if oldValue != dockMargin { treeCache?.invalidate() } } }
    var dockPadding = (left: 0.0, top: 0.0, right: 0.0, bottom: 0.0) { didSet { if oldValue != dockPadding { treeCache?.invalidate() } } }
    var sizesToChildrenWidth = false
    var sizesToChildrenHeight = false
    var clipsChildren = true { didSet { if oldValue != clipsChildren { treeCache?.invalidate() } } }
    var disablesPaintClipping = false { didSet { if oldValue != disablesPaintClipping { treeCache?.invalidate() } } }
    var imageName: LuaString? { didSet { if oldValue != imageName { treeCache?.invalidate() } } }
    var modelImagePath: LuaString?
    var modelImageSkin = 0
    var modelImageBodyGroups: LuaString?
    var modelImageSpawnIconName: LuaString?
    var modelImagePreview: GMLuaModelImagePreviewState = .unavailable
    var modelImagePreviewChecked = false
    var htmlDocumentLoadState = GMLuaHTMLDocumentLoadState.idle
    var htmlDocumentRequestIdentifier: UInt64 = 0
    var htmlDocumentURL: LuaString?
    var htmlDocumentSource: LuaString?
    var htmlDocumentFailureMessage: String?
    var htmlJavaScriptObjects: [LuaString] = []
    var htmlJavaScriptCallbacks: [GMLuaHTMLJavaScriptCallbackSnapshot] = []

    init(
        identifier: Int,
        engineClassName: String,
        requestedClassName: String,
        name: String,
        parentIdentifier: Int?
    ) {
        self.identifier = identifier
        self.engineClassName = engineClassName
        self.requestedClassName = requestedClassName
        self.name = name
        self.parentIdentifier = parentIdentifier
        siblingOrder = identifier
    }
}

private struct GMLuaPendingMissingMemberLookup {
    let panelIdentifier: Int
    let engineClassName: String
    let requestedClassName: String
    let methodName: String
    let source: String
    let line: Int?

    // Match LuaError.runtimeAt only when a call actually failed. Ordinary
    // optional member reads need no source-string allocation.
    var diagnosticSource: String {
        source.hasPrefix("@") || source.hasPrefix("=") ? String(source.dropFirst()) : source
    }
}

private struct GMLuaPendingPanelSizeChange {
    let width: Double
    let height: Double
}

/// Sibling ordering shared by drawing, hit testing and edge docking.
/// `SetDrawOnTop` remains a separate paint-only final pass.
private func panelComesBefore(
    _ first: GMLuaPanelValue,
    _ second: GMLuaPanelValue
) -> Bool {
    if first.isPopup != second.isPopup { return !first.isPopup }
    if first.zPosition != second.zPosition {
        return first.zPosition < second.zPosition
    }
    if first.siblingOrder != second.siblingOrder {
        return first.siblingOrder < second.siblingOrder
    }
    return first.identifier < second.identifier
}

/// State-local registry for native Panel identity and the Lua VGUI factory.
///
/// This is deliberately a logical VGUI layer. It creates real `Panel` typed
/// userdata and preserves the scripted-panel inheritance contract, but does
/// not claim that a platform view or a Metal drawable already exists.
public final class GMLuaVGUIRegistry: @unchecked Sendable {
    public let guiController = GMLuaGUIController()

    /// MakePopup can take over pointer input independently of the explicit
    /// screen clicker. Respect panel visibility, including all owning panels.
    public var isCursorVisible: Bool {
        guiController.isCursorVisible || hasMouseEnabledPopup
    }

    public var hasMouseEnabledPopup: Bool {
        lock.lock()
        defer { lock.unlock() }
        return popupIdentifiers.contains { identifier in
            guard let value = panels[identifier], let panel = panelDescriptor(from: value),
                  panel.mouseInputEnabled, panel.isEnabled, panel.alpha > 0,
                  !panel.isMarkedForDeletion else { return false }
            return isVisibleInHierarchyLocked(panel)
        }
    }

    fileprivate static let overlayPanelIdentifier = -1
    fileprivate static let worldPanelIdentifier = 0
    private static let engineClassNames: Set<String> = [
        "AchievementIcon", "AvatarImage", "CheckButton", "EditablePanel",
        "Frame", "HTML", "Label", "ModelImage", "Panel", "RadioButton",
        "RichText", "TGAImage", "TextEntry"
    ]

    private let state: LuaState
    private weak var luaRegistry: LuaTable?
    private var resolvedLuaRegistry = false
    private let typeSystem: GMLuaTypeSystem
    private let panelMetatable: LuaTable
    private let overlayPanelValue: LuaValue
    private let overlayPanelDescriptor: GMLuaPanelValue
    private let worldPanelValue: LuaValue
    private let worldPanelDescriptor: GMLuaPanelValue
    fileprivate let screenMetrics: GMLuaScreenMetrics?
    private let surfaceCommandState: GMLuaSurfaceCommandState?
    private let languageRegistry: GMLuaLanguageRegistry?
    // Native accessors can call other locked registry helpers. The game
    // session lane owns Lua execution. Never keep the descriptor lock while
    // invoking a script, which may resume a coroutine on another thread.
    private let lock = NSRecursiveLock()
    private let treeCache = GMLuaPanelTreeCache()

    fileprivate func withPanelState<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    var renderTreeBuildCount: UInt64 { withPanelState { treeCache.builds } }

    private var controls: [String: LuaTable] = [:]
    private var panels: [Int: LuaValue] = [:]
    // Native ID order matches GetChildren's previous globally sorted scan.
    // Cache IDs, not Lua values: this must not introduce additional GC roots.
    private var directChildrenIndex: [Int?: [Int]]?
    // Indexed GetChild(i) observes only live, non-HUD siblings. Share the
    // filtered bucket until that parent changes, even across many lookups.
    private var indexedLiveChildren: [Int: [Int]] = [:]
    private var directChildrenIndexRebuilds: UInt64 = 0
    private var directChildrenCandidatesVisited: UInt64 = 0
    private var directChildrenIndexUpdates: UInt64 = 0
    private var pendingPanelRemovalIdentifiers = GMLuaVGUILayoutWorklist()
    private var removalCandidatesVisited: UInt64 = 0

    var deferredRemovalCandidatesVisited: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return removalCandidatesVisited
    }

    var hierarchyLookupStatistics: (rebuilds: UInt64, candidates: UInt64, updates: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (directChildrenIndexRebuilds, directChildrenCandidatesVisited, directChildrenIndexUpdates)
    }
    private var nextPanelIdentifier = 1
    private var nextPopupStackOrder: UInt64 = 0
    // Cursor queries run each host frame. Keep only IDs and avoid walking
    // the entire populated Sandbox list to find the few popup windows.
    private var popupIdentifiers: Set<Int> = []
    private var semanticIndex: LuaValue = .nilValue

    /// Number of live script-created panels attached directly to WorldPanel.
    /// Unlike renderTree this includes hidden utility windows, matching
    /// vgui.GetAll/root ownership rather than the current draw list.
    public var rootPanelCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return liveChildIdentifiersLocked(of: Self.worldPanelIdentifier).count
    }
    private var completedLayoutPasses: UInt64 = 0
    private var renderBridgeAttached = false
    private var textBridgeAttached = false
    private var hoveredPanelIdentifier: Int?
    private var pressedPanelIdentifier: Int?
    private var pressedButton: GMLuaPointerButton?
    private var mouseCapturePanelIdentifier: Int?
    private var touchSizingFrameIdentifier: Int?
    private var touchDraggingFrameIdentifier: Int?
    private var focusedPanelIdentifier: Int?
    private var modalPanelIdentifier: Int?

    fileprivate func activeModalPanel() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard let identifier = modalPanelIdentifier,
              let value = panels[identifier],
              let panel = panelDescriptor(from: value),
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true,
              isVisibleInHierarchyLocked(panel) else {
            modalPanelIdentifier = nil
            return nil
        }
        return identifier
    }

    fileprivate func makeModal(identifier: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard let value = panels[identifier], let panel = panelDescriptor(from: value),
              panel.engineClassName == "EditablePanel", panel.isPopup,
              isVisibleInHierarchyLocked(panel) else { return }
        modalPanelIdentifier = identifier
        focusedPanelIdentifier = identifier
    }
    private var logicalPointerPosition: (x: Double, y: Double)?
    private var latestDrawOnTopOrder: UInt64 = 0
    private var pendingDockSizeChanges: [Int: GMLuaPendingPanelSizeChange] = [:]
    private var pendingDependentLayoutIdentifiers = GMLuaVGUILayoutWorklist()
    private var missingMethodDiagnosticsStorage: [GMLuaVGUIMissingMethodDiagnostic] = []
    private var pendingMissingMemberLookups: [GMLuaPendingMissingMemberLookup] = []
    private var oldestMissingMemberLookup = 0

    fileprivate init(
        state: LuaState,
        typeSystem: GMLuaTypeSystem,
        panelMetatable: LuaTable,
        screenMetrics: GMLuaScreenMetrics?,
        surfaceCommandState: GMLuaSurfaceCommandState?,
        languageRegistry: GMLuaLanguageRegistry?
    ) throws {
        let overlayPanelDescriptor = GMLuaPanelValue(
            identifier: Self.overlayPanelIdentifier,
            engineClassName: "Panel",
            requestedClassName: "Panel",
            name: "OverlayPanel",
            parentIdentifier: nil
        )
        overlayPanelDescriptor.isParentedToHUD = true
        overlayPanelDescriptor.paintBackgroundEnabled = false
        overlayPanelDescriptor.paintBorderEnabled = false
        overlayPanelDescriptor.mouseInputEnabled = false
        overlayPanelDescriptor.keyboardInputEnabled = false
        let worldPanelDescriptor = GMLuaPanelValue(
            identifier: Self.worldPanelIdentifier,
            engineClassName: "Panel",
            requestedClassName: "Panel",
            name: "WorldPanel",
            parentIdentifier: nil
        )
        if let viewport = screenMetrics?.viewport {
            overlayPanelDescriptor.width = Double(viewport.width)
            overlayPanelDescriptor.height = Double(viewport.height)
            worldPanelDescriptor.width = Double(viewport.width)
            worldPanelDescriptor.height = Double(viewport.height)
        }
        let overlayPanelValue = try typeSystem.makeObject(
            metaName: "Panel",
            payload: overlayPanelDescriptor
        )
        let worldPanelValue = try typeSystem.makeObject(
            metaName: "Panel",
            payload: worldPanelDescriptor
        )
        self.state = state
        self.typeSystem = typeSystem
        self.panelMetatable = panelMetatable
        self.overlayPanelValue = overlayPanelValue
        self.overlayPanelDescriptor = overlayPanelDescriptor
        self.worldPanelValue = worldPanelValue
        self.worldPanelDescriptor = worldPanelDescriptor
        self.screenMetrics = screenMetrics
        self.surfaceCommandState = surfaceCommandState
        self.languageRegistry = languageRegistry
        overlayPanelDescriptor.treeCache = treeCache
        worldPanelDescriptor.treeCache = treeCache
        try state.setRawTableValue(
            .number(0),
            for: .string("x"),
            in: overlayPanelDescriptor.instanceTable
        )
        try state.setRawTableValue(
            .number(0),
            for: .string("y"),
            in: overlayPanelDescriptor.instanceTable
        )
        try state.setRawTableValue(
            .string("Panel"),
            for: .string("ClassName"),
            in: overlayPanelDescriptor.instanceTable
        )
        try state.setRawTableValue(
            .number(0),
            for: .string("x"),
            in: worldPanelDescriptor.instanceTable
        )
        try state.setRawTableValue(
            .number(0),
            for: .string("y"),
            in: worldPanelDescriptor.instanceTable
        )
        try state.setRawTableValue(
            .string("Panel"),
            for: .string("ClassName"),
            in: worldPanelDescriptor.instanceTable
        )
    }

    /// Native Label keeps the supplied token as its logical value and only
    /// resolves localized names for layout and paint. This preserves
    /// `GetText()` identity while making `SizeToContents` and the renderer use
    /// the same localized glyph string.
    private func displayedLabelText(_ rawText: LuaString) -> LuaString {
        languageRegistry?.displayText(rawText) ?? rawText
    }

    /// A live language switch changes label widths as well as glyphs.
    /// Invalidate once on the CLIENT lane, preserving focus and panel identity.
    public func invalidateLocalizedLayout() {
        lock.lock()
        defer { lock.unlock() }
        for value in panels.values {
            panelDescriptor(from: value)?.isLayoutInvalidated = true
        }
    }

    fileprivate func labelTextSize(
        _ panel: GMLuaPanelValue
    ) throws -> GMLuaTextMeasurement {
        guard let surfaceCommandState else {
            throw LuaError.runtime(
                "Panel:GetTextSize requires the shared surface text measurement boundary"
            )
        }
        return try surfaceCommandState.measureText(
            displayedLabelText(panel.text),
            usingFontNamed: panel.fontName,
            fallbackFontNamed: LuaString("Default")
        )
    }

    fileprivate func drawTextEntryText(
        _ panel: GMLuaPanelValue,
        textColor: GMLuaPanelColorSnapshot,
        highlightColor: GMLuaPanelColorSnapshot,
        cursorColor: GMLuaPanelColorSnapshot
    ) throws {
        guard let surfaceCommandState else {
            throw LuaError.runtime(
                "Panel:DrawTextEntryText requires the shared surface command boundary"
            )
        }
        let caretPrefix: LuaString?
        if isFocused(identifier: panel.identifier) {
            let boundaries = utf8CharacterBoundaries(in: panel.text.bytes)
            let caret = min(max(0, panel.caretPosition), boundaries.count - 1)
            caretPrefix = LuaString(bytes: Array(panel.text.bytes[..<boundaries[caret]]))
        } else {
            caretPrefix = nil
        }
        // No selection-producing input path exists yet, so the exact current
        // selection is empty and highlightColor has no primitive to emit.
        _ = highlightColor
        try surfaceCommandState.appendTextEntryText(
            value: panel.text,
            fontName: panel.fontName,
            color: textColor,
            insetX: panel.textInsetX,
            insetY: panel.textInsetY,
            panelHeight: panel.height,
            caretPrefix: caretPrefix,
            cursorColor: cursorColor
        )
    }

    fileprivate func drawFilledRect(_ panel: GMLuaPanelValue) throws {
        guard let surfaceCommandState else {
            throw LuaError.runtime(
                "Panel:DrawFilledRect requires the shared surface command boundary"
            )
        }
        surfaceCommandState.appendPanelFilledRectangle(
            width: panel.width,
            height: panel.height
        )
    }

    fileprivate func drawOutlinedRect(_ panel: GMLuaPanelValue) throws {
        guard let surfaceCommandState else {
            throw LuaError.runtime(
                "Panel:DrawOutlinedRect requires the shared surface command boundary"
            )
        }
        surfaceCommandState.appendPanelOutlinedRectangle(
            width: panel.width,
            height: panel.height
        )
    }

    fileprivate func labelContentSize(
        _ panel: GMLuaPanelValue
    ) throws -> GMLuaTextMeasurement {
        guard panel.imageName == nil else {
            throw LuaError.runtime(
                "Panel:GetContentSize cannot measure a Label image without a platform image boundary"
            )
        }

        let fullContentSize = try measuredLabelContent(panel)
        // Label.cpp replaces the current TextImage width with its full content
        // width. Keep the last native TextImage layout size separate because
        // wrapping and width truncation make it differ from full content.
        let currentTextImageSize = GMLuaTextMeasurement(
            width: panel.textImageWidth,
            height: panel.textImageHeight
        )
        // Native Label.cpp uses max(current aligned TextImage height + the
        // vertical inset, full content height). Original DLabel overrides the
        // native PerformLayout without sizing that TextImage, so the current
        // image height is zero throughout the bootstrap path. Do not add the
        // inset to the full glyph height: the Windows oracle returns 14, not
        // 27, for a 13px line with a 14px vertical inset.
        let alignedContentHeight = currentTextImageSize.height
        return GMLuaTextMeasurement(
            width: saturatingAdd(fullContentSize.width, panel.textInsetX),
            height: max(
                saturatingAdd(alignedContentHeight, panel.textInsetY),
                fullContentSize.height
            )
        )
    }

    /// Mirrors TextImage's width-constrained, whitespace-first wrapping while
    /// continuing to delegate every glyph measurement to the shared surface
    /// measurer. Explicit newlines always start another line; an individual
    /// word wider than the Label is split at Character boundaries.
    private func measuredLabelContent(
        _ panel: GMLuaPanelValue
    ) throws -> GMLuaTextMeasurement {
        guard panel.wrapsText else { return try labelTextSize(panel) }
        let maximumWidth = availableLabelTextWidth(panel)
        guard maximumWidth > 0 else {
            let characters = String(
                decoding: displayedLabelText(panel.text).bytes,
                as: UTF8.self
            )
            let lineCount = max(1, characters.reduce(into: 1) { count, character in
                if character == "\n" { count += 1 }
            })
            let empty = try measureLabelString("", panel: panel)
            return GMLuaTextMeasurement(
                width: 0,
                height: saturatingMultiply(lineCount, max(1, empty.height))
            )
        }

        let decoded = String(
            decoding: displayedLabelText(panel.text).bytes,
            as: UTF8.self
        )
        var lines: [String] = []
        var current = ""
        var token = ""
        var tokenIsWhitespace: Bool?

        func appendCurrentLine() {
            lines.append(current)
            current = ""
        }

        func appendToken() throws {
            guard !token.isEmpty else { return }
            let candidate = current + token
            if try measureLabelString(candidate, panel: panel).width <= maximumWidth {
                current = candidate
                token = ""
                return
            }

            if tokenIsWhitespace == true {
                if !current.isEmpty { appendCurrentLine() }
                token = ""
                return
            }

            let tokenWidth = try measureLabelString(token, panel: panel).width
            if tokenWidth <= maximumWidth {
                if !current.isEmpty { appendCurrentLine() }
                current = token
                token = ""
                return
            }

            // A single word wider than the available width has to be split.
            // Fill the remainder of the current line first; otherwise a short
            // prefix followed by whitespace manufactures an extra blank span
            // compared with TextImage's character fallback.
            for character in token {
                let characterCandidate = current + String(character)
                if !current.isEmpty,
                   try measureLabelString(characterCandidate, panel: panel).width > maximumWidth {
                    appendCurrentLine()
                }
                current.append(character)
            }
            token = ""
        }

        for character in decoded {
            if character == "\n" {
                try appendToken()
                appendCurrentLine()
                tokenIsWhitespace = nil
                continue
            }
            let whitespace = character.isWhitespace
            if let existingKind = tokenIsWhitespace, existingKind != whitespace {
                try appendToken()
            }
            tokenIsWhitespace = whitespace
            token.append(character)
        }
        try appendToken()
        lines.append(current)

        var widest = 0
        for line in lines {
            widest = max(widest, try measureLabelString(line, panel: panel).width)
        }
        let lineHeight = max(1, try measureLabelString("", panel: panel).height)
        return GMLuaTextMeasurement(
            width: min(maximumWidth, widest),
            height: saturatingMultiply(max(1, lines.count), lineHeight)
        )
    }

    private func measureLabelString(
        _ string: String,
        panel: GMLuaPanelValue
    ) throws -> GMLuaTextMeasurement {
        guard let surfaceCommandState else {
            throw LuaError.runtime(
                "Panel:GetContentSize requires the shared surface text measurement boundary"
            )
        }
        return try surfaceCommandState.measureText(
            LuaString(string),
            usingFontNamed: panel.fontName,
            fallbackFontNamed: LuaString("Default")
        )
    }

    fileprivate func performNativeLayout(_ panel: GMLuaPanelValue) throws {
        guard panel.engineClassName == "Label" else { return }
        let content = try measuredLabelContent(panel)
        let availableWidth = availableLabelTextWidth(panel)
        panel.textImageWidth = panel.wrapsText
            ? content.width
            : min(availableWidth, content.width)
        panel.textImageHeight = content.height
    }

    private func availableLabelTextWidth(_ panel: GMLuaPanelValue) -> Int {
        let availableWidth = floor(panel.width) - Double(panel.textInsetX)
        guard availableWidth.isFinite, availableWidth > 0 else { return 0 }
        guard availableWidth < Double(Int.max) else { return Int.max }
        return Int(availableWidth)
    }

    private func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let sum = lhs.addingReportingOverflow(rhs)
        guard sum.overflow else { return sum.partialValue }
        return rhs >= 0 ? Int.max : Int.min
    }

    private func saturatingMultiply(_ lhs: Int, _ rhs: Int) -> Int {
        let product = lhs.multipliedReportingOverflow(by: rhs)
        return product.overflow ? Int.max : product.partialValue
    }

    public var registeredControlCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return controls.count
    }

    public var livePanelCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return panels.values.reduce(into: 0) { count, value in
            if GMLuaTypeSystem.typedObject(from: value)?.isValid == true { count += 1 }
        }
    }

    /// Number of live logical panels waiting for the host's next VGUI frame
    /// boundary. This does not imply that UIKit or renderer layout exists.
    public var pendingLayoutCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return panels.values.reduce(into: 0) { count, value in
            guard let descriptor = panelDescriptor(from: value),
                  descriptor.isLayoutInvalidated,
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return }
            count += 1
        }
    }

    /// Successful logical `PerformLayout` passes dispatched by this registry.
    /// Platform view layout remains outside this pure Swift compatibility layer.
    public var completedLayoutPassCount: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return completedLayoutPasses
    }

    /// Stable value snapshots for live Label/TextEntry/RichText controls.
    public var textPanelStateSnapshots: [GMLuaTextPanelStateSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return panels.compactMap { _, value -> GMLuaTextPanelStateSnapshot? in
            guard let descriptor = panelDescriptor(from: value),
                  isTextEngineClass(descriptor.engineClassName),
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
            return GMLuaTextPanelStateSnapshot(
                panelIdentifier: descriptor.identifier,
                engineClassName: descriptor.engineClassName,
                requestedClassName: descriptor.requestedClassName,
                text: descriptor.text,
                fontName: descriptor.fontName,
                foregroundColor: descriptor.foregroundColor,
                contentAlignment: descriptor.contentAlignment,
                allowsNonASCIICharacters: descriptor.allowsNonASCIICharacters,
                caretPosition: descriptor.engineClassName == "TextEntry"
                    ? descriptor.caretPosition
                    : nil,
                textInsetX: descriptor.textInsetX,
                textInsetY: descriptor.textInsetY,
                wrapsText: descriptor.wrapsText,
                expensiveShadow: descriptor.expensiveShadow
            )
        }.sorted { $0.panelIdentifier < $1.panelIdentifier }
    }

    /// Stable load-state snapshots for live native HTML controls. Page pixels,
    /// networking, JavaScript and DOM execution remain the responsibility of
    /// the platform HTML renderer.
    public var htmlPanelStateSnapshots: [GMLuaHTMLPanelStateSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return panels.compactMap { _, value -> GMLuaHTMLPanelStateSnapshot? in
            guard let descriptor = panelDescriptor(from: value),
                  descriptor.engineClassName == "HTML",
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
            return GMLuaHTMLPanelStateSnapshot(
                panelIdentifier: descriptor.identifier,
                requestedClassName: descriptor.requestedClassName,
                state: descriptor.htmlDocumentLoadState,
                requestIdentifier: descriptor.htmlDocumentRequestIdentifier,
                url: descriptor.htmlDocumentURL,
                html: descriptor.htmlDocumentSource,
                failureMessage: descriptor.htmlDocumentFailureMessage,
                javascriptObjects: descriptor.htmlJavaScriptObjects,
                javascriptCallbacks: descriptor.htmlJavaScriptCallbacks
            )
        }.sorted { $0.panelIdentifier < $1.panelIdentifier }
    }

    /// Stable requests for live native ModelImage controls. No preview image
    /// is fabricated at this renderer-neutral boundary.
    public var modelImageStateSnapshots: [GMLuaModelImageStateSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return panels.compactMap { _, value -> GMLuaModelImageStateSnapshot? in
            guard let descriptor = panelDescriptor(from: value),
                  descriptor.engineClassName == "ModelImage",
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
            return GMLuaModelImageStateSnapshot(
                panelIdentifier: descriptor.identifier,
                requestedClassName: descriptor.requestedClassName,
                modelPath: descriptor.modelImagePath,
                skin: descriptor.modelImageSkin,
                bodyGroups: descriptor.modelImageBodyGroups,
                spawnIconName: descriptor.modelImageSpawnIconName,
                previewState: descriptor.modelImagePreview
            )
        }.sorted { $0.panelIdentifier < $1.panelIdentifier }
    }

    /// Completes the renderer side of the exact HTML request represented by a
    /// snapshot. A stale completion is ignored, while type and callback errors
    /// remain explicit. On success the native callbacks observe the ready state
    /// before `OnDocumentReady`, followed by `OnFinishLoadingDocument` if that
    /// callback did not start a newer navigation.
    @discardableResult
    public func resolveHTMLDocumentLoad(
        panelIdentifier: Int,
        requestIdentifier: UInt64,
        result: GMLuaHTMLDocumentLoadResult
    ) throws -> Bool {
        let callbackURL: LuaString
        lock.lock()
        guard let value = panels[panelIdentifier],
              let descriptor = panelDescriptor(from: value),
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true else {
            lock.unlock()
            return false
        }
        guard descriptor.engineClassName == "HTML" else {
            lock.unlock()
            throw unsupportedPanelMethod(descriptor, "resolveHTMLDocumentLoad")
        }
        guard descriptor.htmlDocumentLoadState == .loading,
              descriptor.htmlDocumentRequestIdentifier == requestIdentifier else {
            lock.unlock()
            return false
        }
        callbackURL = descriptor.htmlDocumentURL ?? LuaString("about:blank")
        switch result {
        case .succeeded:
            descriptor.htmlDocumentLoadState = .ready
            descriptor.htmlDocumentFailureMessage = nil
        case let .failed(message):
            descriptor.htmlDocumentLoadState = .failed
            descriptor.htmlDocumentFailureMessage = message
        }
        lock.unlock()

        guard case .succeeded = result else { return true }
        _ = try callPanelMethod(
            identifier: panelIdentifier,
            name: "OnDocumentReady",
            arguments: [.string(callbackURL)]
        )

        lock.lock()
        let requestIsStillCurrent = panels[panelIdentifier].flatMap {
            panelDescriptor(from: $0)
        }.map {
            $0.htmlDocumentRequestIdentifier == requestIdentifier &&
                $0.htmlDocumentLoadState == .ready
        } ?? false
        lock.unlock()
        if requestIsStillCurrent {
            _ = try callPanelMethod(
                identifier: panelIdentifier,
                name: "OnFinishLoadingDocument",
                arguments: [.string(callbackURL)]
            )
        }
        return true
    }

    /// Bounded, invocation-only diagnostics for unknown Panel methods. A
    /// scripted method found through the control-table inheritance chain never
    /// reaches this storage.
    public var missingMethodDiagnostics: [GMLuaVGUIMissingMethodDiagnostic] {
        lock.lock()
        defer { lock.unlock() }
        return missingMethodDiagnosticsStorage
    }

    /// `false` until the iPad view/renderer bridge is connected. The registry
    /// is still useful for loading and executing the original Derma Lua graph.
    public var hasPlatformViewBacking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return renderBridgeAttached
    }

    /// Text state is logical only until a UIKit/CoreText/Metal bridge consumes
    /// the snapshots above.
    public var hasPlatformTextBacking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return textBridgeAttached
    }

    /// Whether the real engine OverlayPanel currently owns at least one
    /// drawable descendant. This is queried by the app before scheduling a
    /// gameplay HUD capture, so ordinary hidden WorldPanel utility roots do
    /// not keep a stale top-left Surface scene alive.
    public var hasVisibleOverlayPanels: Bool {
        lock.lock()
        defer { lock.unlock() }
        let descriptors = livePanelDescriptorsLocked(scope: .overlay)
        var drawableByIdentifier: [Int: Bool] = [:]
        var visiting: Set<Int> = []

        func isDrawable(_ identifier: Int) -> Bool {
            if let cached = drawableByIdentifier[identifier] { return cached }
            guard !visiting.contains(identifier),
                  let panel = descriptors[identifier],
                  panel.isVisible,
                  panel.alpha > 0,
                  panel.width > 0,
                  panel.height > 0 else {
                drawableByIdentifier[identifier] = false
                return false
            }
            visiting.insert(identifier)
            let result: Bool
            if panel.parentIdentifier == Self.overlayPanelIdentifier {
                result = overlayPanelDescriptor.isVisible
            } else if let parentIdentifier = panel.parentIdentifier {
                result = isDrawable(parentIdentifier)
            } else {
                result = false
            }
            visiting.remove(identifier)
            drawableByIdentifier[identifier] = result
            return result
        }

        return descriptors.keys.contains(where: isDrawable)
    }

    /// Called by the Apple renderer when it starts consuming panel snapshots.
    /// Keeping this explicit prevents logical panels from being reported as
    /// rendered merely because they were created successfully.
    public func connectPlatformBridge(textBacking: Bool) {
        lock.lock()
        renderBridgeAttached = true
        textBridgeAttached = textBacking
        lock.unlock()
    }

    public func disconnectPlatformBridge() {
        lock.lock()
        renderBridgeAttached = false
        textBridgeAttached = false
        lock.unlock()
    }

    fileprivate func setDrawOnTop(identifier: Int, enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let value = panels[identifier], let descriptor = panelDescriptor(from: value) else {
            return
        }
        guard enabled else {
            descriptor.drawOnTopOrder = nil
            return
        }
        latestDrawOnTopOrder &+= 1
        descriptor.drawOnTopOrder = latestDrawOnTopOrder
    }

    fileprivate func moveToStackEdge(identifier: Int, front: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let value = panels[identifier],
              let target = panelDescriptor(from: value),
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true else {
            return
        }
        moveToStackEdgeLocked(target, front: front)
    }

    fileprivate func makePopup(identifier: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard let value = panels[identifier],
              let panel = panelDescriptor(from: value),
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true else {
            return
        }
        panel.mouseInputEnabled = true
        panel.keyboardInputEnabled = true
        panel.isPopup = true
        popupIdentifiers.insert(identifier)
        nextPopupStackOrder &+= 1
        panel.popupStackOrder = nextPopupStackOrder
        moveToStackEdgeLocked(panel, front: true)
        focusedPanelIdentifier = identifier
    }

    /// Moves within one parent and one popup tier. The target adopts the
    /// tier's boundary ZPos, then siblingOrder breaks that boundary tie. This
    /// preserves `GetZPos`, paint order and dock order as one coherent state.
    private func moveToStackEdgeLocked(
        _ target: GMLuaPanelValue,
        front: Bool
    ) {
        if target.isPopup {
            let popups = popupIdentifiers.compactMap { id -> GMLuaPanelValue? in
                guard let value = panels[id], let panel = panelDescriptor(from: value), panel.isPopup,
                      GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
                return panel
            }.sorted { $0.popupStackOrder < $1.popupStackOrder }
            let others = popups.filter { $0.identifier != target.identifier }
            let reordered = front ? others + [target] : [target] + others
            for (index, popup) in reordered.enumerated() { popup.popupStackOrder = UInt64(index + 1) }
            nextPopupStackOrder = UInt64(reordered.count)
        }
        let siblings = directChildIdentifiersLocked(parent: target.parentIdentifier)
        let peers = siblings.compactMap { id -> GMLuaPanelValue? in
            guard let value = panels[id], let panel = panelDescriptor(from: value),
                  panel.parentIdentifier == target.parentIdentifier,
                  panel.isPopup == target.isPopup,
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else {
                return nil
            }
            return panel
        }
        guard peers.count > 1 else { return }

        let orderedPeers = peers.sorted(by: panelComesBefore)
        let remaining = orderedPeers.filter { $0.identifier != target.identifier }
        guard let boundary = front
                ? remaining.map(\.zPosition).max()
                : remaining.map(\.zPosition).min() else {
            return
        }
        target.zPosition = boundary
        let reordered = front ? remaining + [target] : [target] + remaining
        for (order, panel) in reordered.enumerated() {
            panel.siblingOrder = order
        }
    }

    /// Returns the live scripted panels reachable from the selected engine
    /// root. Gameplay HUD captures must not relayout the retained WorldPanel
    /// tree (including the hidden stock spawn menu) merely because one Hint
    /// is attached to OverlayPanel. Building the parent index is one bounded
    /// pass over live handles; traversal and all later docking/layout work are
    /// proportional only to the selected subtree.
    ///
    /// The registry lock must be held by the caller.
    private func livePanelDescriptorsLocked(
        scope: GMLuaVGUIRenderScope
    ) -> [Int: GMLuaPanelValue] {
        guard scope == .overlay else {
            return Dictionary(uniqueKeysWithValues: panels.compactMap {
                identifier, value -> (Int, GMLuaPanelValue)? in
                guard let descriptor = panelDescriptor(from: value),
                      GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
                return (identifier, descriptor)
            })
        }

        var selected: [Int: GMLuaPanelValue] = [:]
        var pending = directChildIdentifiersLocked(parent: Self.overlayPanelIdentifier)
        selected.reserveCapacity(pending.count)
        while let identifier = pending.popLast() {
            guard selected[identifier] == nil,
                  let value = panels[identifier],
                  let descriptor = panelDescriptor(from: value),
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { continue }
            selected[identifier] = descriptor
            pending.append(contentsOf: directChildIdentifiersLocked(parent: identifier))
        }
        return selected
    }

    /// Tests the current live ancestry without allocating a complete render
    /// tree. The registry lock must be held by the caller.
    private func panelIdentifierLocked(
        _ identifier: Int,
        isIn scope: GMLuaVGUIRenderScope
    ) -> Bool {
        guard scope == .overlay else { return panels[identifier] != nil }
        var current: Int? = identifier
        var visited: Set<Int> = []
        while let candidate = current, visited.insert(candidate).inserted {
            if candidate == Self.overlayPanelIdentifier { return true }
            guard let value = panels[candidate],
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true,
                  let descriptor = panelDescriptor(from: value) else {
                return false
            }
            current = descriptor.parentIdentifier
        }
        return false
    }

    /// Resolves the native dock graph without executing Lua. Top-level panels
    /// dock against VGUI's world panel. The native graph uses the live
    /// viewport as that root while Lua observes the persistent WorldPanel
    /// userdata projected by ``worldPanel()``.
    private func resolveNativeDocking(
        viewportWidth: Int,
        viewportHeight: Int,
        scope: GMLuaVGUIRenderScope = .all
    ) {
        guard viewportWidth > 0, viewportHeight > 0 else { return }
        lock.lock()
        defer { lock.unlock() }

        // A snapshot is published only after resolving docking. Pending Lua
        // size changes and layout callbacks are still dispatched by the caller.
        if treeCache.lookup(width: viewportWidth, height: viewportHeight, scope: scope) != nil { return }
        applyNativeDockingLocked(
            descriptors: livePanelDescriptorsLocked(scope: scope),
            viewport: GMLuaPanelRect(
                x: 0,
                y: 0,
                width: Double(viewportWidth),
                height: Double(viewportHeight)
            )
        )
    }

    /// Delivers final dock dimensions only after the complete graph is
    /// observable. A callback that changes docking is deferred to a later
    /// layout phase rather than recursively restarting the solver.
    private func dispatchPendingDockSizeChanges(
        scope: GMLuaVGUIRenderScope = .all
    ) throws {
        lock.lock()
        guard !pendingDockSizeChanges.isEmpty else {
            lock.unlock()
            return
        }
        // Only changed controls need scope checks. Constructing the entire
        // descriptor tree here made even an idle frame walk every Q/C panel.
        let changes = pendingDockSizeChanges
            .filter { identifier, _ in
                guard let value = panels[identifier],
                      GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return false }
                return panelIdentifierLocked(identifier, isIn: scope)
            }
            .sorted { $0.key < $1.key }
        for (identifier, _) in changes {
            pendingDockSizeChanges.removeValue(forKey: identifier)
        }
        lock.unlock()

        for (identifier, change) in changes {
            let panel: GMLuaPanelValue?
            lock.lock()
            if let value = panels[identifier],
               GMLuaTypeSystem.typedObject(from: value)?.isValid == true,
               let descriptor = panelDescriptor(from: value),
               descriptor.width == change.width,
               descriptor.height == change.height {
                panel = descriptor
            } else {
                panel = nil
            }
            lock.unlock()
            guard let panel else { continue }
            try dispatchPanelSizeChanged(
                panel,
                width: change.width,
                height: change.height
            )
        }
    }

    /// Must be called while `lock` is held. Hidden panels do not consume dock
    /// space, while alpha-zero panels do, matching the child docking contract.
    private func applyNativeDockingLocked(
        descriptors: [Int: GMLuaPanelValue],
        viewport: GMLuaPanelRect
    ) {
        // Absolute-positioned VGUI trees need no docking workspace at all.
        // Do not allocate bounds snapshots and parent buckets for that case.
        guard descriptors.values.contains(where: { $0.dock != .none && $0.isVisible }) else { return }
        let originalBounds = Dictionary(uniqueKeysWithValues: descriptors.map {
            ($0.key, (
                x: $0.value.x,
                y: $0.value.y,
                width: $0.value.width,
                height: $0.value.height
            ))
        })

        var childrenByParent: [Int?: [GMLuaPanelValue]] = [:]
        childrenByParent.reserveCapacity(descriptors.count)
        for descriptor in descriptors.values where descriptor.isVisible {
            childrenByParent[descriptor.parentIdentifier, default: []]
                .append(descriptor)
        }
        for parent in Array(childrenByParent.keys) {
            childrenByParent[parent]!.sort(by: panelComesBefore)
        }

        func childrenForDocking(of parent: Int?) -> [GMLuaPanelValue] {
            childrenByParent[parent] ?? []
        }

        func dock(_ panel: GMLuaPanelValue, into available: inout GMLuaPanelRect) {
            let margin = panel.dockMargin
            switch panel.dock {
            case .none:
                break
            case .top:
                panel.x = available.x + margin.left
                panel.y = available.y + margin.top
                panel.width = max(0, available.width - margin.left - margin.right)
                available = GMLuaPanelRect(
                    x: available.x,
                    y: panel.y + panel.height + margin.bottom,
                    width: available.width,
                    height: max(0, available.height - panel.height - margin.top - margin.bottom)
                )
            case .bottom:
                panel.x = available.x + margin.left
                panel.y = available.y + available.height - panel.height - margin.bottom
                panel.width = max(0, available.width - margin.left - margin.right)
                available = GMLuaPanelRect(
                    x: available.x,
                    y: available.y,
                    width: available.width,
                    height: max(0, available.height - panel.height - margin.top - margin.bottom)
                )
            case .left:
                panel.x = available.x + margin.left
                panel.y = available.y + margin.top
                panel.height = max(0, available.height - margin.top - margin.bottom)
                available = GMLuaPanelRect(
                    x: panel.x + panel.width + margin.right,
                    y: available.y,
                    width: max(0, available.width - panel.width - margin.left - margin.right),
                    height: available.height
                )
            case .right:
                panel.x = available.x + available.width - panel.width - margin.right
                panel.y = available.y + margin.top
                panel.height = max(0, available.height - margin.top - margin.bottom)
                available = GMLuaPanelRect(
                    x: available.x,
                    y: available.y,
                    width: max(0, available.width - panel.width - margin.left - margin.right),
                    height: available.height
                )
            case .fill:
                panel.x = available.x + margin.left
                panel.y = available.y + margin.top
                panel.width = max(0, available.width - margin.left - margin.right)
                panel.height = max(0, available.height - margin.top - margin.bottom)
            }
        }

        func applyChildDocking(to parent: GMLuaPanelValue) {
            var available = GMLuaPanelRect(
                x: parent.dockPadding.left,
                y: parent.dockPadding.top,
                width: max(0, parent.width - parent.dockPadding.left - parent.dockPadding.right),
                height: max(0, parent.height - parent.dockPadding.top - parent.dockPadding.bottom)
            )
            applySiblings(childrenForDocking(of: parent.identifier), into: &available)
        }

        func applySiblings(_ siblings: [GMLuaPanelValue], into available: inout GMLuaPanelRect) {
            // FILL uses the space left by edge-docked siblings, even when
            // created first (stock DNumSlider creates FILL before its label).
            // Preserve Z/sibling order within each pass and for painting.
            // https://wiki.facepunch.com/gmod/Panel:Dock (second example)
            for child in siblings where child.dock != .fill {
                dock(child, into: &available)
                applyChildDocking(to: child)
            }
            for child in siblings where child.dock == .fill {
                dock(child, into: &available)
                applyChildDocking(to: child)
            }
        }

        var worldPanelAvailable = viewport
        applySiblings(childrenForDocking(of: nil), into: &worldPanelAvailable)
        var overlayPanelAvailable = viewport
        applySiblings(childrenForDocking(of: Self.overlayPanelIdentifier), into: &overlayPanelAvailable)

        // IPanel docking ultimately uses SetSize. Coalesce the completed dock
        // graph before queuing Lua callbacks so every OnSizeChanged observer
        // sees the final geometry of parents, siblings, and descendants.
        for (identifier, panel) in descriptors {
            guard let original = originalBounds[identifier] else { continue }
            let current = (x: panel.x, y: panel.y, width: panel.width, height: panel.height)
            invalidateSizeDependentParentLocked(
                for: panel,
                oldBounds: original,
                newBounds: current
            )
            if original.width != panel.width || original.height != panel.height {
                pendingDockSizeChanges[identifier] = GMLuaPendingPanelSizeChange(
                    width: panel.width,
                    height: panel.height
                )
                pendingDependentLayoutIdentifiers.insert(identifier)
            }
        }
    }

    /// Applies native docking and returns a stable back-to-front draw tree.
    /// Coordinates are logical host points, matching the ScrW/ScrH values
    /// supplied by the app independently from Retina drawable scale.
    public func renderTree(
        viewportWidth: Int,
        viewportHeight: Int,
        scope: GMLuaVGUIRenderScope = .all
    ) -> [GMLuaPanelRenderSnapshot] {
        renderObservation(viewportWidth: viewportWidth, viewportHeight: viewportHeight, scope: scope).paint
    }

    private func renderObservation(
        viewportWidth: Int,
        viewportHeight: Int,
        scope: GMLuaVGUIRenderScope
    ) -> GMLuaPanelTreeCache.Entry {
        guard viewportWidth > 0, viewportHeight > 0 else {
            return .init(width: viewportWidth, height: viewportHeight, scope: scope, input: [], paint: [])
        }
        lock.lock()
        defer { lock.unlock() }

        if let cached = treeCache.lookup(width: viewportWidth, height: viewportHeight, scope: scope) {
            return cached
        }
        let descriptors = livePanelDescriptorsLocked(scope: scope)

        let viewport = GMLuaPanelRect(
            x: 0,
            y: 0,
            width: Double(viewportWidth),
            height: Double(viewportHeight)
        )
        applyNativeDockingLocked(descriptors: descriptors, viewport: viewport)

        var drawableChildrenByParent: [Int?: [GMLuaPanelValue]] = [:]
        drawableChildrenByParent.reserveCapacity(descriptors.count)
        for descriptor in descriptors.values
        where descriptor.isVisible && descriptor.alpha > 0 && !descriptor.isPopup {
            drawableChildrenByParent[
                descriptor.parentIdentifier,
                default: []
            ].append(descriptor)
        }
        for parent in Array(drawableChildrenByParent.keys) {
            drawableChildrenByParent[parent]!.sort(by: panelComesBefore)
        }

        func childrenForDrawing(of parent: Int?) -> [GMLuaPanelValue] {
            drawableChildrenByParent[parent] ?? []
        }
        var result: [GMLuaPanelRenderSnapshot] = []
        func append(
            _ panel: GMLuaPanelValue,
            originX: Double,
            originY: Double,
            ancestorClip: GMLuaPanelRect,
            ancestorAlpha: Double,
            inheritedDrawOnTopOrder: UInt64?
        ) {
            let frame = GMLuaPanelRect(
                x: originX + panel.x,
                y: originY + panel.y,
                width: panel.width,
                height: panel.height
            )
            guard let ownClip = ancestorClip.intersection(frame) else { return }
            let effectiveAlpha = ancestorAlpha * panel.alpha / 255
            guard effectiveAlpha > 0 else { return }
            let effectiveDrawOnTopOrder = panel.drawOnTopOrder ?? inheritedDrawOnTopOrder
            result.append(GMLuaPanelRenderSnapshot(
                identifier: panel.identifier,
                parentIdentifier: panel.parentIdentifier,
                engineClassName: panel.engineClassName,
                requestedClassName: panel.requestedClassName,
                frame: frame,
                clipRect: ownClip,
                paintClipRect: panel.disablesPaintClipping ? viewport : ownClip,
                paintClippingDisabled: panel.disablesPaintClipping,
                zPosition: panel.zPosition,
                alpha: effectiveAlpha,
                mouseInputEnabled: panel.mouseInputEnabled,
                keyboardInputEnabled: panel.keyboardInputEnabled,
                isPopup: panel.isPopup,
                worldClicker: panel.isWorldClicker,
                cursorName: panel.cursorName,
                drawOnTop: effectiveDrawOnTopOrder != nil,
                drawOnTopOrder: effectiveDrawOnTopOrder,
                text: panel.text,
                fontName: panel.fontName,
                foregroundColor: panel.foregroundColor,
                contentAlignment: panel.contentAlignment,
                textInsetX: panel.textInsetX,
                textInsetY: panel.textInsetY,
                wrapsText: panel.wrapsText,
                expensiveShadow: panel.expensiveShadow,
                imageName: panel.imageName
            ))
            let childClip = panel.clipsChildren ? ownClip : ancestorClip
            for child in childrenForDrawing(of: panel.identifier) {
                append(
                    child,
                    originX: frame.x,
                    originY: frame.y,
                    ancestorClip: childClip,
                    ancestorAlpha: effectiveAlpha,
                    inheritedDrawOnTopOrder: effectiveDrawOnTopOrder
                )
            }
        }
        let rootParents: [Int?]
        switch scope {
        case .all:
            rootParents = [nil, Self.overlayPanelIdentifier]
        case .overlay:
            rootParents = [Self.overlayPanelIdentifier]
        }
        for rootParent in rootParents {
            for root in childrenForDrawing(of: rootParent) {
                append(
                    root,
                    originX: 0,
                    originY: 0,
                    ancestorClip: viewport,
                    ancestorAlpha: 255,
                    inheritedDrawOnTopOrder: nil
                )
            }
        }
        // Popup ownership is retained in parentIdentifier for GetParent,
        // removal and modal ancestry, but its surface is screen-space and
        // must not inherit its owner's small clipping rectangle.
        func popupOwnerIsVisible(_ popup: GMLuaPanelValue) -> Bool {
            var parent = popup.parentIdentifier
            var visited: Set<Int> = [popup.identifier]
            while let identifier = parent {
                guard visited.insert(identifier).inserted else { return false }
                if identifier == Self.worldPanelIdentifier { return worldPanelDescriptor.isVisible }
                if identifier == Self.overlayPanelIdentifier { return overlayPanelDescriptor.isVisible }
                guard let owner = descriptors[identifier], owner.isVisible else { return false }
                parent = owner.parentIdentifier
            }
            return true
        }
        let popups = descriptors.values.filter {
            $0.isPopup && $0.isVisible && $0.alpha > 0 && popupOwnerIsVisible($0)
        }.sorted { $0.popupStackOrder < $1.popupStackOrder }
        for popup in popups {
            append(popup, originX: 0, originY: 0, ancestorClip: viewport,
                ancestorAlpha: 255, inheritedDrawOnTopOrder: nil)
        }
        let entry = GMLuaPanelTreeCache.Entry(width: viewportWidth, height: viewportHeight, scope: scope,
                                             input: result, paint: paintOrder(result))
        treeCache.entry = entry
        treeCache.builds &+= 1
        return entry
    }

    private func paintOrder(_ result: [GMLuaPanelRenderSnapshot]) -> [GMLuaPanelRenderSnapshot] {
        guard result.contains(where: \.drawOnTop) else { return result }
        let normal = result.filter { !$0.drawOnTop }
        let onTop = result.enumerated()
            .filter { $0.element.drawOnTop }
            .sorted {
                let firstOrder = $0.element.drawOnTopOrder ?? 0
                let secondOrder = $1.element.drawOnTopOrder ?? 0
                if firstOrder != secondOrder { return firstOrder < secondOrder }
                return $0.offset < $1.offset
            }
            .map(\.element)
        return normal + onTop
    }

    /// Routes a UIKit touch through VGUI's existing Lua callbacks. The return
    /// value records exactly which callbacks existed and ran; absence is not
    /// converted into a successful no-op.
    public func dispatchPointerEvent(
        x: Double,
        y: Double,
        phase: GMLuaPointerPhase,
        timestamp: TimeInterval,
        viewportWidth: Int,
        viewportHeight: Int,
        button: GMLuaPointerButton = .primary,
        beforePress: ((LuaValue, GMLuaPointerButton) throws -> Void)? = nil
    ) throws -> GMLuaPointerDispatchResult {
        lock.lock()
        if phase == .cancelled {
            logicalPointerPosition = nil
        } else {
            logicalPointerPosition = (x: x, y: y)
        }
        lock.unlock()

        // A captured DFrame drag/resize already has an unambiguous target. Avoid
        // rebuilding the complete Q-menu hit-test tree for every high-rate
        // UIKit move sample; the host's one immediate surface refresh builds
        // the authoritative post-callback tree once. Began/ended/cancelled and
        // ordinary captured controls still take the full hit/hover path below.
        if phase == .moved,
           let frameMove = try dispatchCapturedTouchFrameMove(x: x, y: y) {
            return frameMove
        }

        // Source Panel::IsWithinTraverse consults mouse input and visibility.
        // SetEnabled is a control policy: DLabel handles disabled clicks and
        // native TextEntry gates text input. Do not click through either.
        // SetDrawOnTop changes paint order only. Native VGUI keeps ordinary
        // input stacking, so a visually raised panel can still be covered for
        // hit-testing by a panel that would otherwise be in front of it.
        let treeByIdentifier = renderObservation(
            viewportWidth: viewportWidth, viewportHeight: viewportHeight, scope: .all
        )
        let modal = activeModalPanel()
        let hit = treeByIdentifier.input.reversed().first {
            $0.mouseInputEnabled && $0.clipRect.contains(x: x, y: y) &&
                (modal == nil || $0.identifier == modal ||
                    hasParent(identifier: $0.identifier, ancestorIdentifier: modal!))
        }
        let ordinaryHitIdentifier = hit?.identifier
        let touchResizeIdentifier: Int?
        if phase == .began && button == .primary {
            touchResizeIdentifier = try touchSizableFrameAncestor(
                from: ordinaryHitIdentifier,
                x: x,
                y: y,
                treeByIdentifier: treeByIdentifier
            )
        } else {
            touchResizeIdentifier = nil
        }
        // Stock DFrame owns its bottom-right sizing grip. On iPad the visible
        // 20px grip receives a transparent 44-point touch target, and it must
        // win over content children inside that same frame corner.
        let hitIdentifier = touchResizeIdentifier ?? ordinaryHitIdentifier
        var effectiveWorldClicker = false
        var worldClickerCandidate = hitIdentifier
        var visitedWorldClickerPanels: Set<Int> = []
        while let identifier = worldClickerCandidate,
              visitedWorldClickerPanels.insert(identifier).inserted,
              let panel = treeByIdentifier[identifier] {
            if panel.worldClicker {
                effectiveWorldClicker = true
                break
            }
            worldClickerCandidate = panel.parentIdentifier
        }
        var callbacks: [String] = []

        let previousHover: Int?
        let nextHover = phase == .cancelled ? nil : hitIdentifier
        lock.lock()
        previousHover = hoveredPanelIdentifier
        hoveredPanelIdentifier = nextHover
        lock.unlock()

        // `Hovered` is an engine-maintained field read directly by the stock
        // DLabel/DButton release path. Update the Lua sidecars before cursor
        // callbacks and before OnMouseReleased, including the cancellation
        // transition which must never be interpreted as a click.
        if previousHover != nextHover, let previousHover {
            try setPanelHovered(identifier: previousHover, hovered: false)
        }
        if let nextHover {
            try setPanelHovered(identifier: nextHover, hovered: true)
        }
        if previousHover != nextHover {
            if let previousHover,
               try callPanelMethod(identifier: previousHover, name: "OnCursorExited") {
                callbacks.append("OnCursorExited")
            }
            if let nextHover,
               try callPanelMethod(identifier: nextHover, name: "OnCursorEntered") {
                callbacks.append("OnCursorEntered")
            }
        }

        switch phase {
        case .moved:
            lock.lock()
            let captured = mouseCapturePanelIdentifier
            lock.unlock()
            let targetIdentifier = captured ?? hitIdentifier
            let targetFrame = targetIdentifier.flatMap { treeByIdentifier[$0]?.frame }
            if let targetIdentifier,
               try callPanelMethod(identifier: targetIdentifier, name: "OnCursorMoved", arguments: [
                    .number(x - (targetFrame?.x ?? 0)),
                    .number(y - (targetFrame?.y ?? 0))
               ]) {
                callbacks.append("OnCursorMoved")
            }
            let sizingFrame: Int?
            let draggingFrame: Int?
            lock.lock()
            sizingFrame = touchSizingFrameIdentifier
            draggingFrame = touchDraggingFrameIdentifier
            lock.unlock()
            if let targetIdentifier,
               targetIdentifier == sizingFrame || targetIdentifier == draggingFrame {
                // DFrame performs the Source drag/resize math in Think. UIKit move
                // samples are already a complete host input cycle, so run that
                // exact stock callback now instead of waiting for a fixed tick.
                _ = try callPanelMethod(identifier: targetIdentifier, name: "Think")
            }
        case .began:
            lock.lock()
            pressedPanelIdentifier = hitIdentifier
            pressedButton = button
            lock.unlock()
            // Close unrelated Derma menus before the pressed panel creates
            // a new one. The Lua hook knows which descendants belong to it.
            try beforePress?(panel(identifier: hitIdentifier) ?? .nilValue, button)
            if let hitIdentifier { focus(identifier: hitIdentifier) }
            if let hitIdentifier,
               try callPanelMethod(
                    identifier: hitIdentifier,
                    name: "OnMousePressed",
                    arguments: [.number(Double(button.rawValue))]
               ) {
                callbacks.append("OnMousePressed")
            }
            if let touchResizeIdentifier {
                try beginTouchFrameResize(
                    identifier: touchResizeIdentifier,
                    pointerX: x,
                    pointerY: y
                )
            } else if button == .primary, let hitIdentifier {
                try trackTouchFrameDragIfActive(identifier: hitIdentifier)
            }
        case .ended:
            let releaseTarget: Int?
            let sizingFrame: Int?
            let draggingFrame: Int?
            lock.lock()
            releaseTarget = mouseCapturePanelIdentifier ?? pressedPanelIdentifier
            let releasedButton = pressedButton ?? button
            pressedButton = nil
            sizingFrame = touchSizingFrameIdentifier
            draggingFrame = touchDraggingFrameIdentifier
            pressedPanelIdentifier = nil
            lock.unlock()
            do {
                defer {
                    endTouchFrameResize(identifier: sizingFrame)
                    endTouchFrameDrag(identifier: draggingFrame)
                }
                if let releaseTarget,
                   try callPanelMethod(
                        identifier: releaseTarget,
                        name: "OnMouseReleased",
                        arguments: [.number(Double(releasedButton.rawValue))]
                   ) {
                    callbacks.append("OnMouseReleased")
                }
            }
        case .cancelled:
            let releaseTarget: Int?
            let sizingFrame: Int?
            let draggingFrame: Int?
            lock.lock()
            releaseTarget = mouseCapturePanelIdentifier ?? pressedPanelIdentifier
            let releasedButton = pressedButton ?? button
            pressedButton = nil
            sizingFrame = touchSizingFrameIdentifier
            draggingFrame = touchDraggingFrameIdentifier
            pressedPanelIdentifier = nil
            mouseCapturePanelIdentifier = nil
            lock.unlock()
            do {
                defer {
                    endTouchFrameResize(identifier: sizingFrame)
                    endTouchFrameDrag(identifier: draggingFrame)
                }
                if let releaseTarget {
                    // Lua may transfer capture to a panel other than the last hit.
                    // Keep cancellation non-clicking for that sidecar as well.
                    try setPanelHovered(identifier: releaseTarget, hovered: false)
                }
                if let releaseTarget,
                   try callPanelMethod(
                        identifier: releaseTarget,
                        name: "OnMouseReleased",
                        arguments: [.number(Double(releasedButton.rawValue))]
                   ) {
                    callbacks.append("OnMouseReleased")
                }
            }
        case let .scroll(delta):
            // DVScrollBar returns false at a limit so an enclosing scroll
            // panel can consume the same wheel notch. Keep hover on the
            // original hit, and never scroll a window behind a popup.
            var target = hitIdentifier
            var visited: Set<Int> = []
            while let id = target, visited.insert(id).inserted, let panel = treeByIdentifier[id] {
                if panel.mouseInputEnabled, let values = try callPanelMethodReturningValues(
                    identifier: id, name: "OnMouseWheeled", arguments: [.number(delta)]
                ) {
                    callbacks.append("OnMouseWheeled")
                    if values.first?.isTruthy == true { break }
                }
                guard !panel.isPopup, id != modal, let parent = panel.parentIdentifier else { break }
                // Lua can hide, remove, or reparent the hit. Do not carry the
                // current event onto a new hierarchy or a stale ancestor.
                lock.lock()
                let stillAttached = panels[id].flatMap { panelDescriptor(from: $0) }.map {
                    !$0.isMarkedForDeletion && $0.parentIdentifier == parent && isVisibleInHierarchyLocked($0)
                } ?? false
                lock.unlock()
                guard stillAttached else { break }
                target = parent
            }
        }
        return GMLuaPointerDispatchResult(
            hitPanelIdentifier: hitIdentifier,
            worldClicker: effectiveWorldClicker,
            callbackNames: callbacks,
            // The host only delivers raw pointer callbacks. Scripted controls
            // decide whether a release is a click/double-click; synthesizing
            // DoClick here would run it twice for shipped DLabel controls.
            clicked: false,
            doubleClicked: false
        )
    }

    private func dispatchCapturedTouchFrameMove(
        x: Double,
        y: Double
    ) throws -> GMLuaPointerDispatchResult? {
        let identifier: Int?
        lock.lock()
        identifier = touchSizingFrameIdentifier ?? touchDraggingFrameIdentifier
        lock.unlock()
        guard let identifier else { return nil }

        let origin = try screenOrigin(identifier: identifier)
        var callbacks: [String] = []
        if try callPanelMethod(
            identifier: identifier,
            name: "OnCursorMoved",
            arguments: [.number(x - origin.x), .number(y - origin.y)]
        ) {
            callbacks.append("OnCursorMoved")
        }
        // Keep the exact shipped DFrame drag/resize algorithm authoritative while
        // applying it in the same host input cycle as this UIKit move.
        _ = try callPanelMethod(identifier: identifier, name: "Think")
        return GMLuaPointerDispatchResult(
            hitPanelIdentifier: identifier,
            worldClicker: isWorldClickerInAncestry(identifier: identifier),
            callbackNames: callbacks,
            clicked: false,
            doubleClicked: false
        )
    }

    private func isWorldClickerInAncestry(identifier: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var candidate: Int? = identifier
        var visited: Set<Int> = []
        while let current = candidate,
              visited.insert(current).inserted,
              let value = panels[current],
              let descriptor = panelDescriptor(from: value),
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true {
            if descriptor.isWorldClicker { return true }
            candidate = descriptor.parentIdentifier
        }
        return false
    }

    /// Returns only a live, sizable DFrame ancestor whose stock bottom-right
    /// grip contains the touch. The expanded target remains inside the frame;
    /// it does not invent left/top/all-edge resizing.
    private func touchSizableFrameAncestor(
        from hitIdentifier: Int?,
        x: Double,
        y: Double,
        treeByIdentifier: GMLuaPanelTreeCache.Entry
    ) throws -> Int? {
        var candidate = hitIdentifier
        var visited: Set<Int> = []
        while let identifier = candidate,
              visited.insert(identifier).inserted,
              let snapshot = treeByIdentifier[identifier] {
            let derives = try className(
                snapshot.requestedClassName,
                derivesFrom: "DFrame"
            )
            if derives,
               x > snapshot.frame.x + max(0, snapshot.frame.width - 44),
               y > snapshot.frame.y + max(0, snapshot.frame.height - 44),
               let value = panel(identifier: identifier),
               let descriptor = panelDescriptor(from: value),
               case .boolean(true) = try state.rawTableValue(
                    for: .string("m_bSizable"),
                    in: descriptor.instanceTable
               ) {
                return identifier
            }
            candidate = snapshot.parentIdentifier
        }
        return nil
    }

    private func beginTouchFrameResize(
        identifier: Int,
        pointerX: Double,
        pointerY: Double
    ) throws {
        guard let value = panel(identifier: identifier),
              let descriptor = panelDescriptor(from: value) else { return }
        let sizing = LuaTable()
        try state.setRawTableValue(
            .number(pointerX - descriptor.width),
            for: .number(1),
            in: sizing
        )
        try state.setRawTableValue(
            .number(pointerY - descriptor.height),
            for: .number(2),
            in: sizing
        )
        try state.setRawTableValue(
            .table(sizing),
            for: .string("Sizing"),
            in: descriptor.instanceTable
        )
        lock.lock()
        touchSizingFrameIdentifier = identifier
        touchDraggingFrameIdentifier = nil
        mouseCapturePanelIdentifier = identifier
        lock.unlock()
    }

    /// Stock DFrame establishes title-bar dragging in OnMousePressed. Track
    /// only that real Lua state and its native capture; derived panels that do
    /// not enter the shipped path are not promoted to a successful drag.
    private func trackTouchFrameDragIfActive(identifier: Int) throws {
        guard let value = panel(identifier: identifier),
              let descriptor = panelDescriptor(from: value),
              try className(
                  descriptor.requestedClassName,
                  derivesFrom: "DFrame"
              ),
              case .table = try state.rawTableValue(
                  for: .string("Dragging"),
                  in: descriptor.instanceTable
              ) else {
            return
        }
        lock.lock()
        if mouseCapturePanelIdentifier == identifier {
            touchDraggingFrameIdentifier = identifier
            touchSizingFrameIdentifier = nil
        }
        lock.unlock()
    }

    private func endTouchFrameResize(identifier: Int?) {
        guard let identifier else { return }
        if let value = panel(identifier: identifier),
           let descriptor = panelDescriptor(from: value) {
            try? state.setRawTableValue(
                .nilValue,
                for: .string("Sizing"),
                in: descriptor.instanceTable
            )
        }
        lock.lock()
        if touchSizingFrameIdentifier == identifier {
            touchSizingFrameIdentifier = nil
        }
        if mouseCapturePanelIdentifier == identifier {
            mouseCapturePanelIdentifier = nil
        }
        lock.unlock()
    }

    private func endTouchFrameDrag(identifier: Int?) {
        guard let identifier else { return }
        if let value = panel(identifier: identifier),
           let descriptor = panelDescriptor(from: value) {
            try? state.setRawTableValue(
                .nilValue,
                for: .string("Dragging"),
                in: descriptor.instanceTable
            )
        }
        lock.lock()
        if touchDraggingFrameIdentifier == identifier {
            touchDraggingFrameIdentifier = nil
        }
        if mouseCapturePanelIdentifier == identifier {
            mouseCapturePanelIdentifier = nil
        }
        lock.unlock()
    }

    private func setPanelHovered(identifier: Int, hovered: Bool) throws {
        let descriptor: GMLuaPanelValue?
        lock.lock()
        if let value = panels[identifier],
           GMLuaTypeSystem.typedObject(from: value)?.isValid == true {
            descriptor = panelDescriptor(from: value)
        } else {
            descriptor = nil
        }
        lock.unlock()
        guard let descriptor else { return }
        try state.setRawTableValue(
            .boolean(hovered),
            for: .string("Hovered"),
            in: descriptor.instanceTable
        )
    }

    /// Match the mounted SpawnIcon convention, including the requested skin
    /// and body groups. Never substitute an unrelated default appearance.
    private static func spawnIconPath(_ panel: GMLuaPanelValue) -> String? {
        guard let raw = panel.modelImageSpawnIconName ?? panel.modelImagePath,
              raw.count <= 512, LuaString(raw.utf8String) == raw else { return nil }
        var path = raw.utf8String.replacingOccurrences(of: "\\", with: "/").lowercased()
        guard !path.contains(":"), !path.unicodeScalars.contains(where: { $0.value < 32 }),
              path.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        if panel.modelImageSpawnIconName != nil {
            if path.hasPrefix("materials/") { path.removeFirst("materials/".count) }
            guard path.hasPrefix("spawnicons/"), path.hasSuffix(".png") else { return nil }
            return path
        }
        guard path.hasPrefix("models/"), path.hasSuffix(".mdl"), panel.modelImageSkin >= 0 else { return nil }
        path = "spawnicons/" + String(path.dropLast(4))
        if panel.modelImageSkin != 0 { path += "_skin\(panel.modelImageSkin)" }
        if let groups = panel.modelImageBodyGroups, !groups.isEmpty {
            guard groups.count == 9, groups.utf8String.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            if groups.utf8String != "000000000" { path += "_\(groups.utf8String)" }
        }
        return path + ".png"
    }

    /// Cache only names or misses over one live panel request. The surface
    /// material resolver owns PNG decoding, epochs and bitmap budgets.
    private func visibleSpawnIcon(_ identifier: Int, remaining: inout Int) -> LuaString? {
        guard let files = state.virtualFileSystem else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let value = panels[identifier], let panel = panelDescriptor(from: value),
              panel.engineClassName == "ModelImage", !panel.isMarkedForDeletion else { return nil }
        if !panel.modelImagePreviewChecked {
            guard remaining > 0 else { return nil }
            remaining -= 1
            panel.modelImagePreviewChecked = true
            if let path = Self.spawnIconPath(panel), files.fileExists(at: "materials/" + path) {
                panel.modelImagePreview = .mountedPNG(LuaString(path))
            }
        }
        if case let .mountedPNG(path) = panel.modelImagePreview { return path }
        return nil
    }

    /// Executes Paint/PaintOver on the original Lua panels while the surface
    /// library records renderer-neutral draw commands for Metal.
    @discardableResult
    public func renderFrame(
        surface: GMLuaSurfaceCommandState,
        viewportWidth: Int,
        viewportHeight: Int,
        scope: GMLuaVGUIRenderScope = .all,
        onSurfaceHook: ((String) throws -> Void)? = nil,
        onCallbackFailure: ((Int, String, Error) -> Void)? = nil,
        onFrameProfile: ((GMLuaVGUIFrameProfile) -> Void)? = nil
    ) throws -> GMLuaSurfaceFrameSnapshot {
        let layoutStart = onFrameProfile.map { _ in DispatchTime.now().uptimeNanoseconds }
        // Native VGUI resolves Dock against the implicit world panel before
        // Lua PerformLayout. A second resolution after Lua layout captures any
        // size/dock changes the callbacks made before the final tree is built.
        resolveNativeDocking(
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight,
            scope: scope
        )
        try dispatchPendingDockSizeChanges(scope: scope)
        _ = try performPendingLayouts(scope: scope)
        for _ in 0..<64 {
            _ = try performDependentLayoutsToFixedPoint(scope: scope)
            resolveNativeDocking(
                viewportWidth: viewportWidth,
                viewportHeight: viewportHeight,
                scope: scope
            )
            try dispatchPendingDockSizeChanges(scope: scope)
            if !hasPendingDependentLayouts(scope: scope) { break }
        }
        guard !hasPendingDependentLayouts(scope: scope) else {
            throw LuaError.runtime(
                "VGUI dependent layout/docking fixed-point exceeded 64 iterations"
            )
        }
        // Native VGUI invokes both callbacks once per visible panel per frame.
        // The bundled Panel animation extension installs AnimationThink only
        // while SetTerm/NewAnimation work is active; executing that live Lua
        // callback is what makes DNotify expiry, AlphaTo and LerpPositions
        // real state transitions instead of inert compatibility methods.
        let callbackStart = layoutStart.map { _ in DispatchTime.now().uptimeNanoseconds }
        try dispatchVisiblePanelFrameCallbacks(
            scope: scope,
            onCallbackFailure: onCallbackFailure
        )
        let treeStart = layoutStart.map { _ in DispatchTime.now().uptimeNanoseconds }
        let tree = renderObservation(
            viewportWidth: viewportWidth, viewportHeight: viewportHeight, scope: scope
        )
        let paintStart = layoutStart.map { _ in DispatchTime.now().uptimeNanoseconds }
        surface.beginFrame(viewportWidth: viewportWidth, viewportHeight: viewportHeight)
        func dispatch(_ events: [String]) throws {
            guard let onSurfaceHook else { return }
            let bounds = GMLuaPanelRect(x:0,y:0,width:Double(viewportWidth),height:Double(viewportHeight))
            surface.pushPanelContext(frame:bounds,clip:bounds,alpha:255)
            defer { surface.popPanelContext() }
            for event in events {
                do { try onSurfaceHook(event) }
                catch {
                    guard let onCallbackFailure else { throw error }
                    onCallbackFailure(0,event,error)
                }
            }
        }
        try dispatch(GMLuaRuntime.beforePanelEvents)

        func withinPanelContext<T>(
            _ panel: GMLuaPanelRenderSnapshot,
            clip: GMLuaPanelRect,
            _ operation: () throws -> T
        ) rethrows -> T {
            surface.pushPanelContext(frame: panel.frame, clip: clip, alpha: panel.alpha)
            defer { surface.popPanelContext() }
            return try operation()
        }

        var remainingSpawnIconLookups = 128
        func paint(_ panel: GMLuaPanelRenderSnapshot) throws {
            let paintResult = try withinPanelContext(panel, clip: panel.paintClipRect) {
                do {
                    return try callPanelMethodReturningValues(
                        identifier: panel.identifier,
                        name: "Paint",
                        arguments: [.number(panel.frame.width), .number(panel.frame.height)]
                    )
                } catch {
                    guard let onCallbackFailure else { throw error }
                    onCallbackFailure(panel.identifier, "Paint", error)
                    return nil
                }
            }
            let suppressesDefaultPaint: Bool
            if let first = paintResult?.first, case .boolean(true) = first {
                suppressesDefaultPaint = true
            } else {
                suppressesDefaultPaint = false
            }
            if !suppressesDefaultPaint {
                try withinPanelContext(panel, clip: panel.clipRect) {
                    if panel.engineClassName == "ModelImage", panel.imageName == nil,
                       let icon = visibleSpawnIcon(panel.identifier, remaining: &remainingSpawnIconLookups) {
                        surface.appendModelImage(panel, texture: icon)
                    } else {
                        try surface.appendPanelImage(panel)
                    }
                    if panel.engineClassName == "Label" {
                        surface.appendPanelText(
                            panel,
                            displayedText: displayedLabelText(panel.text)
                        )
                    }
                }
            }
        }

        func paintOver(_ panel: GMLuaPanelRenderSnapshot) throws {
            _ = try withinPanelContext(panel, clip: panel.paintClipRect) {
                do {
                    return try callPanelMethod(
                        identifier: panel.identifier,
                        name: "PaintOver",
                        arguments: [.number(panel.frame.width), .number(panel.frame.height)]
                    )
                } catch {
                    guard let onCallbackFailure else { throw error }
                    onCallbackFailure(panel.identifier, "PaintOver", error)
                    return false
                }
            }
        }
        // Keep this frame's immutable plan even if Lua changes the hierarchy
        // while painting. Clipped parents can have independently visible children.
        for visit in tree.visits {
            switch visit {
            case .paint(let index):
                let panel = tree.paint[index]
                if panel.paintClipRect.width > 0 && panel.paintClipRect.height > 0 { try paint(panel) }
            case .paintOver(let index):
                let panel = tree.paint[index]
                if panel.paintClipRect.width > 0 && panel.paintClipRect.height > 0 { try paintOver(panel) }
            }
        }
        try dispatch(GMLuaRuntime.afterPanelEvents)
        let snapshot = surface.frameSnapshot
        if let onFrameProfile, let layoutStart, let callbackStart, let treeStart, let paintStart {
            let end = DispatchTime.now().uptimeNanoseconds
            onFrameProfile(GMLuaVGUIFrameProfile(layoutNanoseconds: callbackStart - layoutStart,
                callbackNanoseconds: treeStart - callbackStart, treeNanoseconds: paintStart - treeStart,
                paintNanoseconds: end - paintStart))
        }
        return snapshot
    }

    /// Runs a stable start-of-boundary set. Panels created by a callback begin
    /// thinking on the following VGUI frame, while a panel removed by
    /// AnimationThink is invalid before its ordinary Think callback. This also
    /// retains Panel:Remove's deferred-storage interval until the next frame's
    /// existing deletion pass.
    private func dispatchVisiblePanelFrameCallbacks(
        scope: GMLuaVGUIRenderScope,
        onCallbackFailure: ((Int, String, Error) -> Void)?
    ) throws {
        lock.lock()
        let descriptors = livePanelDescriptorsLocked(scope: scope)
        var visibility: [Int: Bool] = [:]
        var visiting: Set<Int> = []
        func isVisibleInLiveHierarchy(_ identifier: Int) -> Bool {
            if let cached = visibility[identifier] { return cached }
            guard !visiting.contains(identifier),
                  let descriptor = descriptors[identifier],
                  descriptor.isVisible else {
                visibility[identifier] = false
                return false
            }
            visiting.insert(identifier)
            let result: Bool
            if let parentIdentifier = descriptor.parentIdentifier {
                if parentIdentifier == Self.overlayPanelIdentifier {
                    result = overlayPanelDescriptor.isVisible
                } else if parentIdentifier == Self.worldPanelIdentifier {
                    result = worldPanelDescriptor.isVisible
                } else {
                    result = isVisibleInLiveHierarchy(parentIdentifier)
                }
            } else {
                result = true
            }
            visiting.remove(identifier)
            visibility[identifier] = result
            return result
        }
        let identifiers = descriptors.keys.filter {
            isVisibleInLiveHierarchy($0)
        }.sorted()
        lock.unlock()

        for identifier in identifiers {
            for name in ["AnimationThink", "Think"] {
                do {
                    _ = try callPanelMethod(identifier: identifier, name: name)
                } catch {
                    guard let onCallbackFailure else { throw error }
                    onCallbackFailure(identifier, name, error)
                }
            }
        }
    }

    /// Minimal UITextInput boundary for engine TextEntry. It updates the same
    /// logical value returned by GetText/GetValue and then invokes the original
    /// scripted callbacks when present.
    @discardableResult
    public func insertText(_ text: String) throws -> Int? {
        let identifier: Int?
        let value: LuaValue?
        let descriptor: GMLuaPanelValue?
        var changed = false
        var acceptsInput = false
        lock.lock()
        identifier = focusedPanelIdentifier
        value = identifier.flatMap { panels[$0] }
        descriptor = value.flatMap { panelDescriptor(from: $0) }
        if let descriptor,
           descriptor.engineClassName == "TextEntry",
           descriptor.isEnabled, descriptor.keyboardInputEnabled,
           isVisibleInHierarchyLocked(descriptor) {
            acceptsInput = true
            let supplied = Array(text.utf8)
            // Host UITextInput batching policy: when the native TextEntry is
            // restricted, preserve the US-ASCII subsequence of a mixed Swift
            // String. The public API documents the character restriction but
            // does not specify native mixed-paste aggregation behavior.
            let asciiAccepted = descriptor.allowsNonASCIICharacters
                ? text
                : String(decoding: supplied.filter { $0 <= 0x7f }, as: UTF8.self)
            let filtered = descriptor.allowsNumericInputOnly
                ? String(String.UnicodeScalarView(asciiAccepted.unicodeScalars.filter {
                    CharacterSet.decimalDigits.contains($0) || $0 == "."
                })) : asciiAccepted
            var accepted = Array(filtered.utf8)
            if descriptor.maximumCharacterCount >= 0 {
                let available = max(0, descriptor.maximumCharacterCount - utf8CharacterCount(in: descriptor.text.bytes))
                let boundaries = utf8CharacterBoundaries(in: accepted)
                accepted = Array(accepted.prefix(boundaries[min(available, boundaries.count - 1)]))
            }
            if !accepted.isEmpty {
                let boundaries = utf8CharacterBoundaries(in: descriptor.text.bytes)
                let clampedCaret = min(
                    max(0, descriptor.caretPosition),
                    boundaries.count - 1
                )
                let insertionOffset = boundaries[clampedCaret]
                descriptor.text = LuaString(
                    bytes: Array(descriptor.text.bytes[..<insertionOffset]) +
                        accepted +
                        Array(descriptor.text.bytes[insertionOffset...])
                )
                descriptor.caretPosition = clampedCaret +
                    utf8CharacterCount(in: accepted)
                changed = true
            }
        }
        lock.unlock()
        guard let identifier, acceptsInput else { return nil }
        if changed {
            _ = try callPanelMethod(identifier: identifier, name: "OnTextChanged")
        }
        return identifier
    }

    /// Deletes the decoded character immediately before the caret in the
    /// focused native TextEntry. Invalid UTF-8 bytes remain one addressable
    /// unit, matching the insertion/caret boundary above without normalizing
    /// arbitrary Lua strings at the UIKit handoff.
    @discardableResult
    public func deleteTextBackward() throws -> Int? {
        let identifier: Int?
        let descriptor: GMLuaPanelValue?
        var changed = false
        var acceptsInput = false
        lock.lock()
        identifier = focusedPanelIdentifier
        descriptor = identifier
            .flatMap { panels[$0] }
            .flatMap { panelDescriptor(from: $0) }
        if let descriptor,
           descriptor.engineClassName == "TextEntry",
           descriptor.isEnabled, descriptor.keyboardInputEnabled,
           isVisibleInHierarchyLocked(descriptor) {
            acceptsInput = true
            let boundaries = utf8CharacterBoundaries(in: descriptor.text.bytes)
            let clampedCaret = min(
                max(0, descriptor.caretPosition),
                boundaries.count - 1
            )
            if clampedCaret > 0 {
                let lower = boundaries[clampedCaret - 1]
                let upper = boundaries[clampedCaret]
                descriptor.text = LuaString(
                    bytes: Array(descriptor.text.bytes[..<lower]) +
                        Array(descriptor.text.bytes[upper...])
                )
                descriptor.caretPosition = clampedCaret - 1
                changed = true
            }
        }
        lock.unlock()
        guard let identifier, acceptsInput else { return nil }
        if changed {
            _ = try callPanelMethod(identifier: identifier, name: "OnTextChanged")
        }
        return identifier
    }

    /// Submits the currently focused single-line TextEntry through its real
    /// scripted `OnEnter` callback. The iPad MENU host uses this for the soft
    /// keyboard Return key; the callback remains owned by original Derma Lua,
    /// receives Panel self and the current text, as DTextEntry's original
    /// OnKeyCodeTyped passes to OnEnter. No console action is
    /// synthesized in Swift.
    @discardableResult
    public func submitFocusedTextEntry() throws -> Int? {
        let identifier: Int?
        let descriptor: GMLuaPanelValue?
        let acceptsInput: Bool
        lock.lock()
        identifier = focusedPanelIdentifier
        descriptor = identifier
            .flatMap { panels[$0] }
            .flatMap { panelDescriptor(from: $0) }
        acceptsInput = descriptor.map {
            $0.engineClassName == "TextEntry" &&
                $0.isEnabled && $0.keyboardInputEnabled &&
                isVisibleInHierarchyLocked($0)
        } ?? false
        let submittedText = descriptor?.text
        lock.unlock()
        guard let identifier, acceptsInput, let submittedText else { return nil }
        _ = try callPanelMethod(
            identifier: identifier, name: "OnEnter",
            arguments: [.string(submittedText)]
        )
        return identifier
    }

    /// Native keyboard focus does not make a hidden TextEntry eligible for
    /// UIKit input. This mirrors VGUI visibility through the full live parent
    /// chain and avoids routing text into a utility window after it closes.
    /// The caller must hold `lock`.
    private func isVisibleInHierarchyLocked(
        _ descriptor: GMLuaPanelValue
    ) -> Bool {
        var current = descriptor
        var visited: Set<Int> = [descriptor.identifier]
        while true {
            guard current.isVisible,
                  let currentValue = panels[current.identifier],
                  GMLuaTypeSystem.typedObject(from: currentValue)?.isValid == true else {
                return false
            }
            guard let parentIdentifier = current.parentIdentifier else {
                return true
            }
            if parentIdentifier == Self.overlayPanelIdentifier {
                return overlayPanelDescriptor.isVisible
            }
            guard visited.insert(parentIdentifier).inserted,
                  let parentValue = panels[parentIdentifier],
                  GMLuaTypeSystem.typedObject(from: parentValue)?.isValid == true,
                  let parent = panelDescriptor(from: parentValue) else {
                return false
            }
            current = parent
        }
    }

    private func callPanelMethod(
        identifier: Int,
        name: String,
        arguments: [LuaValue] = []
    ) throws -> Bool {
        try callPanelMethodReturningValues(
            identifier: identifier,
            name: name,
            arguments: arguments
        ) != nil
    }

    private func callPanelMethodReturningValues(
        identifier: Int,
        name: String,
        arguments: [LuaValue] = []
    ) throws -> [LuaValue]? {
        let value: LuaValue
        let descriptor: GMLuaPanelValue
        lock.lock()
        guard let stored = panels[identifier],
              let storedDescriptor = panelDescriptor(from: stored),
              GMLuaTypeSystem.typedObject(from: stored)?.isValid == true else {
            lock.unlock()
            return nil
        }
        value = stored
        descriptor = storedDescriptor
        lock.unlock()
        let callback = try indexedPanelTableValue(.string(LuaString(name)), in: descriptor.instanceTable)
        switch callback {
        case .luaFunction, .nativeFunction:
            return try callVGUIFunction(callback, arguments: [value] + arguments)
        default:
            return nil
        }
    }

    /// Lua table indexing checks raw storage before consulting __index. Most
    /// original scripted-panel methods are merged into the instance sidecar;
    /// avoid an artificial Lua helper call for these hits. Misses still use
    /// the original semantic path, including arbitrary live __index functions.
    /// No method cache: replacement, false shadows and removal remain live.
    fileprivate func indexedPanelTableValue(_ key: LuaValue, in table: LuaTable) throws -> LuaValue {
        let raw = try state.rawTableValue(for: key, in: table)
        if !isNil(raw) { return raw }
        guard table.metatable != nil else { return .nilValue }
        return try state.call(semanticIndex, arguments: [.table(table), key]).first ?? .nilValue
    }

    fileprivate func beginHTMLDocumentLoad(
        _ panel: GMLuaPanelValue,
        url: LuaString?,
        html: LuaString?
    ) throws {
        guard panel.engineClassName == "HTML" else {
            throw unsupportedPanelMethod(panel, url == nil ? "SetHTML" : "OpenURL")
        }
        lock.lock()
        panel.htmlDocumentRequestIdentifier &+= 1
        panel.htmlDocumentLoadState = .loading
        panel.htmlDocumentURL = url
        panel.htmlDocumentSource = html
        panel.htmlDocumentFailureMessage = nil
        lock.unlock()

        // Native HTML events are delivered after its load state changes. The
        // renderer-neutral host mirrors that observable ordering and leaves
        // completion to resolveHTMLDocumentLoad rather than claiming that it
        // parsed a document.
        _ = try callPanelMethod(
            identifier: panel.identifier,
            name: "OnBeginLoadingDocument",
            arguments: [.string(url ?? LuaString("about:blank"))]
        )
    }

    /// Mirrors `IPanel::SetSize` delivering `Panel::OnSizeChanged` after the
    /// new integer dimensions are observable. Identical sizes are a no-op.
    /// A finite guard turns a pathological scripted resize cycle into an
    /// explicit Lua error instead of exhausting the host stack.
    fileprivate func setPanelSize(
        _ panel: GMLuaPanelValue,
        width: Double,
        height: Double
    ) throws {
        let newWidth = floor(width)
        let newHeight = floor(height)
        lock.lock()
        guard panel.width != newWidth || panel.height != newHeight else {
            lock.unlock()
            return
        }
        let oldBounds = (x: panel.x, y: panel.y, width: panel.width, height: panel.height)
        pendingDockSizeChanges.removeValue(forKey: panel.identifier)
        panel.width = newWidth
        panel.height = newHeight
        invalidateSizeDependentParentLocked(
            for: panel,
            oldBounds: oldBounds,
            newBounds: (x: panel.x, y: panel.y, width: newWidth, height: newHeight)
        )
        lock.unlock()
        try dispatchPanelSizeChanged(panel, width: newWidth, height: newHeight)
    }

    fileprivate func setPanelPosition(
        _ panel: GMLuaPanelValue,
        x: Double,
        y: Double
    ) {
        lock.lock()
        guard panel.x != x || panel.y != y else {
            lock.unlock()
            return
        }
        let oldBounds = (x: panel.x, y: panel.y, width: panel.width, height: panel.height)
        panel.x = x
        panel.y = y
        invalidateSizeDependentParentLocked(
            for: panel,
            oldBounds: oldBounds,
            newBounds: (x: x, y: y, width: panel.width, height: panel.height)
        )
        lock.unlock()
    }

    private func dispatchPanelSizeChanged(
        _ panel: GMLuaPanelValue,
        width: Double,
        height: Double
    ) throws {
        guard panel.sizeChangeDispatchDepth < 64 else {
            throw LuaError.runtime(
                "Panel:OnSizeChanged recursion limit exceeded for '\(panel.requestedClassName)'"
            )
        }
        panel.sizeChangeDispatchDepth += 1
        defer { panel.sizeChangeDispatchDepth -= 1 }
        _ = try callPanelMethod(
            identifier: panel.identifier,
            name: "OnSizeChanged",
            arguments: [.number(width), .number(height)]
        )
    }

    fileprivate func noteMissingMemberLookup(
        panel: GMLuaPanelValue,
        methodName: String
    ) {
        // __index is the current native frame. Inspect its Lua caller
        // directly: a normal nil field read must never execute an addon's
        // debug.getinfo override or allocate a debug table in the VM.
        let location = state.luaCallerSourceLocation(level: 2)
        let lookup = GMLuaPendingMissingMemberLookup(
            panelIdentifier: panel.identifier,
            engineClassName: panel.engineClassName,
            requestedClassName: panel.requestedClassName,
            methodName: methodName,
            source: location?.source ?? "[unknown]",
            line: location?.line
        )
        lock.lock()
        if pendingMissingMemberLookups.count == 1_024 {
            pendingMissingMemberLookups[oldestMissingMemberLookup] = lookup
            oldestMissingMemberLookup = (oldestMissingMemberLookup + 1) % 1_024
        } else {
            pendingMissingMemberLookups.append(lookup)
        }
        lock.unlock()
    }

    private func callVGUIFunction(
        _ callable: LuaValue,
        arguments: [LuaValue]
    ) throws -> [LuaValue] {
        do {
            return try state.call(callable, arguments: arguments)
        } catch {
            throw classifyMissingMethodCall(error)
        }
    }

    private func classifyMissingMethodCall(_ error: Error) -> Error {
        let source: String
        let line: Int?
        let message: String
        switch error {
        case let LuaError.runtimeAt(errorSource, errorLine, errorMessage):
            source = errorSource
            line = errorLine > 0 ? errorLine : nil
            message = errorMessage
        case let LuaError.runtime(errorMessage):
            source = "[unknown]"
            line = nil
            message = errorMessage
        default:
            return error
        }

        let prefix = "attempt to call method '"
        let suffix = "' (a nil value)"
        guard message.hasPrefix(prefix), message.hasSuffix(suffix) else { return error }
        let start = message.index(message.startIndex, offsetBy: prefix.count)
        let end = message.index(message.endIndex, offsetBy: -suffix.count)
        let methodName = String(message[start..<end])

        let lookup: GMLuaPendingMissingMemberLookup?
        lock.lock()
        // Rotate only on the diagnostic path so lastIndex selects the most
        // recent matching source and line, even after the history wrapped.
        if oldestMissingMemberLookup != 0 {
            let split = oldestMissingMemberLookup
            pendingMissingMemberLookups = Array(pendingMissingMemberLookups[split...]) +
                pendingMissingMemberLookups[..<split]
            oldestMissingMemberLookup = 0
        }
        if let index = pendingMissingMemberLookups.lastIndex(where: { candidate in
            candidate.methodName == methodName &&
                (source == "[unknown]" || candidate.diagnosticSource == source) &&
                (line == nil || candidate.line == nil || candidate.line == line)
        }) {
            lookup = pendingMissingMemberLookups.remove(at: index)
        } else {
            lookup = nil
        }
        lock.unlock()
        guard let lookup else { return error }

        let diagnostic = GMLuaVGUIMissingMethodDiagnostic(
            panelIdentifier: lookup.panelIdentifier,
            engineClassName: lookup.engineClassName,
            requestedClassName: lookup.requestedClassName,
            methodName: methodName,
            source: source == "[unknown]" ? lookup.diagnosticSource : source,
            line: line ?? lookup.line
        )
        lock.lock()
        if missingMethodDiagnosticsStorage.count == 1_024 {
            missingMethodDiagnosticsStorage.removeFirst()
        }
        missingMethodDiagnosticsStorage.append(diagnostic)
        lock.unlock()
        if let line = diagnostic.line {
            return LuaError.runtimeAt(
                source: diagnostic.source,
                line: line,
                message: diagnostic.logLine
            )
        }
        return LuaError.runtime(diagnostic.logLine)
    }

    fileprivate var references: [LuaValue] {
        lock.lock()
        defer { lock.unlock() }
        let panelValues = Array(panels.values)
        // Panel userdata only exposes its Lua sidecar through the Swift payload,
        // which the collector cannot traverse. Original scriptedpanels.lua
        // merges accessors into GetTable() before Init, so keep every live
        // sidecar rooted even when child creation collects during that Init.
        let instanceTables = panelValues.compactMap { value -> LuaValue? in
            guard let descriptor = panelDescriptor(from: value) else { return nil }
            return .table(descriptor.instanceTable)
        }
        return controls.values.map(LuaValue.table)
            + panelValues
            + instanceTables
            + [worldPanelValue, .table(worldPanelDescriptor.instanceTable)]
            // The overlay is an engine-owned root, not an entry in `panels`.
            // Stock notifications create children here after timer/GC activity.
            + [overlayPanelValue, .table(overlayPanelDescriptor.instanceTable)]
            + [.table(panelMetatable), semanticIndex]
    }

    fileprivate func registerControl(
        name: String,
        table: LuaTable,
        baseName: String
    ) throws {
        try state.setRawTableValue(
            .string(LuaString(baseName)),
            for: .string("Base"),
            in: table
        )
        if case .nilValue = try state.rawTableValue(for: .string("Init"), in: table) {
            try state.setRawTableValue(
                .nativeFunction(LuaNativeFunctionBox({ _ in [] }, debugName: "Panel:Init")),
                for: .string("Init"),
                in: table
            )
        }

        let inheritance = LuaTable()
        let baseTable: LuaTable?
        lock.lock()
        baseTable = controls[baseName]
        lock.unlock()
        try state.setRawTableValue(
            .table(baseTable ?? panelMetatable),
            for: .string("__index"),
            in: inheritance
        )
        table.metatable = inheritance

        lock.lock()
        controls[name] = table
        lock.unlock()
    }

    fileprivate func control(named name: String) -> LuaTable? {
        lock.lock()
        defer { lock.unlock() }
        return controls[name]
    }

    // includes/util.lua replaces debug.getregistry with a GLua table after
    // VGUI installation. Resolve it at first use, without holding the panel
    // lock or calling back into Lua on every Create. The realm owns the table.
    private func resolveLuaRegistryIfNeeded() {
        guard !resolvedLuaRegistry else { return }
        resolvedLuaRegistry = true
        guard case let .table(debug) = state.getGlobal("debug"),
              let getter = try? state.rawTableValue(for: .string("getregistry"), in: debug)
        else { return }
        switch getter {
        case .nativeFunction, .luaFunction:
            if case let .table(table)? = try? state.call(getter).first { luaRegistry = table }
        default: break
        }
    }

    fileprivate func create(
        className: String,
        parent: LuaValue?,
        name: String?
    ) throws -> LuaValue {
        let parentIdentifier: Int?
        if let parent, !isNil(parent) {
            guard let descriptor = panelDescriptor(from: parent),
                  GMLuaTypeSystem.typedObject(from: parent)?.isValid == true else {
                throw LuaError.runtime("bad argument #2 to 'Create' (Panel expected)")
            }
            parentIdentifier = descriptor.identifier == Self.worldPanelIdentifier
                ? nil
                : descriptor.identifier
        } else {
            parentIdentifier = nil
        }

        let resolution = try resolveClassChain(className)
        guard let resolution else { return .nilValue }

        resolveLuaRegistryIfNeeded()
        lock.lock()
        let identifier = nextPanelIdentifier
        nextPanelIdentifier += 1
        lock.unlock()

        let descriptor = GMLuaPanelValue(
            identifier: identifier,
            engineClassName: resolution.engineClassName,
            requestedClassName: className,
            name: name ?? className,
            parentIdentifier: parentIdentifier
        )
        let value = try typeSystem.makeObject(metaName: "Panel", payload: descriptor)
        lock.lock()
        descriptor.treeCache = treeCache
        treeCache.invalidate()
        panels[identifier] = value
        insertIndexedChildLocked(identifier, parent: descriptor.parentIdentifier)
        lock.unlock()

        do {
            if let luaRegistry {
                // Negative slots leave package metadata and the numeric
                // sequence alone. Never overwrite a script's own entry.
                let key = LuaValue.number(-Double(identifier))
                if isNil(try state.rawTableValue(for: key, in: luaRegistry)) {
                    try state.setRawTableValue(value, for: key, in: luaRegistry)
                }
            }
            try state.setRawTableValue(.number(0), for: .string("x"), in: descriptor.instanceTable)
            try state.setRawTableValue(.number(0), for: .string("y"), in: descriptor.instanceTable)
            try state.setRawTableValue(
                .string(LuaString(className)),
                for: .string("ClassName"),
                in: descriptor.instanceTable
            )
            for control in resolution.controlsBaseFirst {
                try prepare(descriptor, using: control)
                let initializer = try indexedPanelTableValue(.string("Init"), in: descriptor.instanceTable)
                if case .luaFunction = initializer {
                    _ = try callVGUIFunction(initializer, arguments: [value])
                } else if case .nativeFunction = initializer {
                    _ = try callVGUIFunction(initializer, arguments: [value])
                }
            }
            return value
        } catch {
            destroy(identifier: identifier)
            throw error
        }
    }

    /// Marks exactly this panel for native VGUI's deferred deletion pass.
    /// Descendants remain valid for the rest of the current frame, matching
    /// Panel:Remove, but the marked panel itself immediately fails IsValid.
    fileprivate func markForDeletion(identifier: Int) {
        let value: LuaValue
        lock.lock()
        guard let storedValue = panels[identifier],
              let descriptor = panelDescriptor(from: storedValue),
              GMLuaTypeSystem.typedObject(from: storedValue)?.isValid == true else {
            lock.unlock()
            return
        }
        descriptor.isMarkedForDeletion = true
        indexedLiveChildren.removeValue(forKey: descriptor.parentIdentifier ?? Self.worldPanelIdentifier)
        pendingPanelRemovalIdentifiers.insert(identifier)
        value = storedValue

        let affectedIdentifiers = Set(descendantIdentifiers(of: identifier))
        for affectedIdentifier in affectedIdentifiers {
            pendingDockSizeChanges.removeValue(forKey: affectedIdentifier)
        }
        if let hoveredPanelIdentifier,
           affectedIdentifiers.contains(hoveredPanelIdentifier) {
            self.hoveredPanelIdentifier = nil
        }
        if let pressedPanelIdentifier,
           affectedIdentifiers.contains(pressedPanelIdentifier) {
            self.pressedPanelIdentifier = nil
        }
        if let mouseCapturePanelIdentifier,
           affectedIdentifiers.contains(mouseCapturePanelIdentifier) {
            self.mouseCapturePanelIdentifier = nil
        }
        if let touchSizingFrameIdentifier,
           affectedIdentifiers.contains(touchSizingFrameIdentifier) {
            self.touchSizingFrameIdentifier = nil
        }
        if let touchDraggingFrameIdentifier,
           affectedIdentifiers.contains(touchDraggingFrameIdentifier) {
            self.touchDraggingFrameIdentifier = nil
        }
        if let focusedPanelIdentifier,
           affectedIdentifiers.contains(focusedPanelIdentifier) {
            self.focusedPanelIdentifier = nil
        }
        GMLuaTypeSystem.typedObject(from: value)?.isValid = false
        lock.unlock()
    }

    /// Completes deletion after the deferred frame interval. This remains a
    /// separate operation from markForDeletion so construction failures can
    /// discard incomplete panels without exposing a fictitious live frame.
    private func destroy(identifier: Int) {
        lock.lock()
        let identifiers = descendantIdentifiers(of: identifier)
        let removed = identifiers.compactMap { panels.removeValue(forKey: $0) }
        let removedIdentifiers = Set(identifiers)
        if directChildrenIndex != nil {
            for value in removed {
                guard let panel = panelDescriptor(from: value) else { continue }
                // Drop removed subtrees as whole buckets. Only edges entering
                // from a surviving parent need per-child removal.
                if panel.parentIdentifier.map({ !removedIdentifiers.contains($0) }) ?? true {
                    removeIndexedChildLocked(panel.identifier, parent: panel.parentIdentifier)
                }
                directChildrenIndex?.removeValue(forKey: panel.identifier)
            }
        }
        for removedIdentifier in removedIdentifiers {
            indexedLiveChildren.removeValue(forKey: removedIdentifier)
            popupIdentifiers.remove(removedIdentifier)
            pendingPanelRemovalIdentifiers.remove(removedIdentifier)
            pendingDockSizeChanges.removeValue(forKey: removedIdentifier)
        }
        if let hoveredPanelIdentifier,
           removedIdentifiers.contains(hoveredPanelIdentifier) {
            self.hoveredPanelIdentifier = nil
        }
        if let pressedPanelIdentifier,
           removedIdentifiers.contains(pressedPanelIdentifier) {
            self.pressedPanelIdentifier = nil
        }
        if let mouseCapturePanelIdentifier,
           removedIdentifiers.contains(mouseCapturePanelIdentifier) {
            self.mouseCapturePanelIdentifier = nil
        }
        if let touchSizingFrameIdentifier,
           removedIdentifiers.contains(touchSizingFrameIdentifier) {
            self.touchSizingFrameIdentifier = nil
        }
        if let touchDraggingFrameIdentifier,
           removedIdentifiers.contains(touchDraggingFrameIdentifier) {
            self.touchDraggingFrameIdentifier = nil
        }
        if let focusedPanelIdentifier,
           removedIdentifiers.contains(focusedPanelIdentifier) {
            self.focusedPanelIdentifier = nil
        }
        treeCache.invalidate()
        for value in removed {
            panelDescriptor(from: value)?.treeCache = nil
            panelDescriptor(from: value)?.isMarkedForDeletion = false
            GMLuaTypeSystem.typedObject(from: value)?.isValid = false
        }
        lock.unlock()
        if let luaRegistry {
            for value in removed {
                guard let descriptor = panelDescriptor(from: value) else { continue }
                let key = LuaValue.number(-Double(descriptor.identifier))
                if let current = try? state.rawTableValue(for: key, in: luaRegistry),
                   panelDescriptor(from: current) === descriptor {
                    try? state.setRawTableValue(.nilValue, for: key, in: luaRegistry)
                }
            }
        }
    }

    private func finalizeMarkedPanelRemovals() throws {
        var notified: Set<Int> = []
        // OnRemove may mark an owner for deletion (stock ProblemsFrame does
        // exactly this). Drain those removals before painting the next frame.
        while true {
            guard notified.count < 16_384 else {
                throw LuaError.runtime("VGUI OnRemove cascade exceeded 16384 panels")
            }
            lock.lock()
            let identifier = pendingPanelRemovalIdentifiers.minimum()
            if identifier != nil { removalCandidatesVisited &+= 1 }
            let callbacks = identifier.map { root in
                descendantIdentifiers(of: root).compactMap { id -> (Int, LuaValue, LuaTable)? in
                    guard let value = panels[id], let panel = panelDescriptor(from: value) else { return nil }
                    return (id, value, panel.instanceTable)
                }
            } ?? []
            lock.unlock()
            guard let identifier else { return }
            defer { destroy(identifier: identifier) }
            for (id, value, table) in callbacks where notified.insert(id).inserted {
                let callback = try indexedPanelTableValue(.string("OnRemove"), in: table)
                switch callback {
                case .luaFunction, .nativeFunction:
                    _ = try callVGUIFunction(callback, arguments: [value])
                default: break
                }
            }
        }
    }

    fileprivate func panel(identifier: Int?) -> LuaValue? {
        guard let identifier else { return nil }
        if identifier == Self.overlayPanelIdentifier {
            return overlayPanel()
        }
        if identifier == Self.worldPanelIdentifier {
            return worldPanel()
        }
        lock.lock()
        let value = panels[identifier]
        lock.unlock()
        guard let value,
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
        return value
    }

    /// GetParent must preserve the marked-but-not-yet-deleted userdata so the
    /// stock controlpanel module can inspect IsMarkedForDeletion on an invalid
    /// ancestor during the documented one-frame removal interval.
    fileprivate func retainedPanel(identifier: Int?) -> LuaValue? {
        guard let identifier else { return nil }
        if identifier == Self.overlayPanelIdentifier {
            return overlayPanel()
        }
        if identifier == Self.worldPanelIdentifier {
            return worldPanel()
        }
        lock.lock()
        let value = panels[identifier]
        lock.unlock()
        guard let value,
              let descriptor = panelDescriptor(from: value),
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true ||
                descriptor.isMarkedForDeletion else { return nil }
        return value
    }

    /// Source VGUI exposes one persistent WorldPanel userdata as the Lua
    /// parent of every top-level panel. Native layout still stores top-level
    /// parent identifiers as nil so the viewport remains the docking root;
    /// this projection restores the stock Lua identity and live dimensions.
    fileprivate func worldPanel() -> LuaValue {
        synchronizeWorldPanelSize()
        return worldPanelValue
    }

    /// Source exposes this persistent root through global `GetOverlayPanel`.
    /// Stock notification.lua parents NoticePanel instances here, giving the
    /// host an engine-owned HUD subtree instead of relying on class-name or
    /// screen-position guesses.
    fileprivate func overlayPanel() -> LuaValue {
        synchronizeOverlayPanelSize()
        return overlayPanelValue
    }

    fileprivate func synchronizeWorldPanelSizeIfNeeded(
        _ panel: GMLuaPanelValue
    ) {
        switch panel.identifier {
        case Self.worldPanelIdentifier:
            synchronizeWorldPanelSize()
        case Self.overlayPanelIdentifier:
            synchronizeOverlayPanelSize()
        default:
            break
        }
    }

    private func synchronizeOverlayPanelSize() {
        guard let viewport = screenMetrics?.viewport else { return }
        lock.lock()
        overlayPanelDescriptor.x = 0
        overlayPanelDescriptor.y = 0
        overlayPanelDescriptor.width = Double(viewport.width)
        overlayPanelDescriptor.height = Double(viewport.height)
        lock.unlock()
    }

    private func synchronizeWorldPanelSize() {
        guard let viewport = screenMetrics?.viewport else { return }
        lock.lock()
        worldPanelDescriptor.x = 0
        worldPanelDescriptor.y = 0
        worldPanelDescriptor.width = Double(viewport.width)
        worldPanelDescriptor.height = Double(viewport.height)
        lock.unlock()
    }

    fileprivate func hoveredPanel() -> LuaValue? {
        lock.lock()
        let identifier = hoveredPanelIdentifier
        lock.unlock()
        return panel(identifier: identifier)
    }

    fileprivate func keyboardFocusPanel() -> LuaValue? {
        lock.lock()
        let identifier = focusedPanelIdentifier
        lock.unlock()
        return panel(identifier: identifier)
    }

    /// Screen-space coordinates of the latest pointer sent through this same
    /// registry's hit tester. A missing/cancelled pointer uses GMod's hidden
    /// cursor sentinel of zero for both gui.MouseX and gui.MouseY.
    fileprivate func logicalPointerCoordinates() -> (x: Double, y: Double) {
        lock.lock()
        defer { lock.unlock() }
        return logicalPointerPosition ?? (x: 0, y: 0)
    }

    fileprivate func setParent(identifier: Int, parentIdentifier: Int?) throws {
        let parentIdentifier = parentIdentifier == Self.worldPanelIdentifier
            ? nil
            : parentIdentifier
        lock.lock()
        guard let value = panels[identifier],
              let descriptor = panelDescriptor(from: value),
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true else {
            lock.unlock()
            throw LuaError.runtime("invalid Panel")
        }
        let previousParentIdentifier = descriptor.parentIdentifier
        // ParentToHUD also uses a nil native parent. SetParent(nil) and
        // SetParent(WorldPanel) must nevertheless leave that special HUD root
        // and restore the ordinary WorldPanel relationship.
        guard previousParentIdentifier != parentIdentifier || descriptor.isParentedToHUD else {
            lock.unlock()
            return
        }
        if let parentIdentifier {
            if parentIdentifier != Self.overlayPanelIdentifier {
                guard let parentValue = panels[parentIdentifier],
                      GMLuaTypeSystem.typedObject(from: parentValue)?.isValid == true else {
                    lock.unlock()
                    throw LuaError.runtime("invalid parent Panel")
                }
            }

            var current: Int? = parentIdentifier
            var visited: Set<Int> = []
            while let candidate = current {
                guard visited.insert(candidate).inserted else {
                    lock.unlock()
                    throw LuaError.runtime("cycle in Panel parent hierarchy")
                }
                guard candidate != identifier else {
                    lock.unlock()
                    throw LuaError.runtime("a Panel cannot be parented to its descendant")
                }
                current = candidate == Self.overlayPanelIdentifier
                    ? nil
                    : panels[candidate]
                        .flatMap { panelDescriptor(from: $0) }?.parentIdentifier
            }
        }
        guard descriptor.parentChangeDispatchDepth < 64 else {
            lock.unlock()
            throw LuaError.runtime(
                "Panel parent-change callback recursion limit exceeded for " +
                    "'\(descriptor.requestedClassName)'"
            )
        }
        descriptor.parentIdentifier = parentIdentifier
        if descriptor.isParentedToHUD {
            indexedLiveChildren.removeValue(forKey: Self.worldPanelIdentifier)
        }
        descriptor.isParentedToHUD = false
        if previousParentIdentifier != parentIdentifier {
            removeIndexedChildLocked(identifier, parent: previousParentIdentifier)
            insertIndexedChildLocked(identifier, parent: parentIdentifier)
        }
        descriptor.parentChangeDispatchDepth += 1
        lock.unlock()

        defer {
            lock.lock()
            descriptor.parentChangeDispatchDepth -= 1
            lock.unlock()
        }
        if let previousParentIdentifier {
            _ = try callPanelMethod(
                identifier: previousParentIdentifier,
                name: "OnChildRemoved",
                arguments: [value]
            )
        }

        // A removal callback is allowed to reparent or remove the child. Only
        // notify the requested new parent if that relationship still exists.
        lock.lock()
        let shouldNotifyAdded = descriptor.parentIdentifier == parentIdentifier &&
            panels[identifier] != nil &&
            GMLuaTypeSystem.typedObject(from: value)?.isValid == true
        lock.unlock()
        if shouldNotifyAdded, let parentIdentifier {
            _ = try callPanelMethod(
                identifier: parentIdentifier,
                name: "OnChildAdded",
                arguments: [value]
            )
        }
    }

    fileprivate func parentToHUD(identifier: Int) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let value = panels[identifier],
              let descriptor = panelDescriptor(from: value),
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true else {
            throw LuaError.runtime("invalid Panel")
        }
        let previousParentIdentifier = descriptor.parentIdentifier
        descriptor.parentIdentifier = nil
        descriptor.isParentedToHUD = true
        indexedLiveChildren.removeValue(forKey: Self.worldPanelIdentifier)
        if previousParentIdentifier != nil {
            removeIndexedChildLocked(identifier, parent: previousParentIdentifier)
            insertIndexedChildLocked(identifier, parent: nil)
        }
    }

    private func liveChildIdentifiersLocked(of identifier: Int) -> [Int] {
        if let ids = indexedLiveChildren[identifier] { return ids }
        let parent = identifier == Self.worldPanelIdentifier ? nil : identifier
        let ids = directChildIdentifiersLocked(parent: parent).filter { id in
            guard let value = panels[id], let child = panelDescriptor(from: value) else { return false }
            return child.parentIdentifier == parent &&
                (parent != nil || !child.isParentedToHUD) &&
                GMLuaTypeSystem.typedObject(from: value)?.isValid == true
        }
        indexedLiveChildren[identifier] = ids
        return ids
    }

    fileprivate func childCount(of identifier: Int) -> Int {
        withPanelState { liveChildIdentifiersLocked(of: identifier).count }
    }

    fileprivate func child(of identifier: Int, at index: Int) -> LuaValue? {
        withPanelState {
            let ids = liveChildIdentifiersLocked(of: identifier)
            guard ids.indices.contains(index) else { return nil }
            return panels[ids[index]]
        }
    }

    fileprivate func children(of identifier: Int) -> [LuaValue] {
        lock.lock()
        defer { lock.unlock() }
        let nativeParentIdentifier = identifier == Self.worldPanelIdentifier
            ? nil
            : identifier
        return directChildIdentifiersLocked(parent: nativeParentIdentifier).compactMap { childIdentifier in
            guard let value = panels[childIdentifier],
                  let child = panelDescriptor(from: value),
                  child.parentIdentifier == nativeParentIdentifier,
                  identifier != Self.worldPanelIdentifier || !child.isParentedToHUD,
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
            return value
        }
    }

    /// Returns the documented VGUI child extent: the farthest direct child's
    /// lower-right corner measured from the parent's upper-left corner.
    /// Docking and margins affect this only after layout has updated the
    /// child's stored position and size; they are not extra extent here.
    fileprivate func childrenSize(of identifier: Int) -> (width: Double, height: Double) {
        lock.lock()
        defer { lock.unlock() }
        var width = 0.0
        var height = 0.0
        for childIdentifier in directChildIdentifiersLocked(parent: identifier) {
            guard let value = panels[childIdentifier] else { continue }
            guard let child = panelDescriptor(from: value),
                  child.parentIdentifier == identifier,
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { continue }
            width = max(width, child.x + child.width)
            height = max(height, child.y + child.height)
        }
        return (width, height)
    }

    /// Called under the registry lock. Build once on first use, then maintain
    /// affected parent buckets incrementally before exposing native callbacks.
    private func directChildIdentifiersLocked(parent: Int?) -> [Int] {
        if directChildrenIndex == nil {
            var index: [Int?: [Int]] = [:]
            for identifier in panels.keys.sorted() {
                guard let value = panels[identifier], let descriptor = panelDescriptor(from: value) else { continue }
                index[descriptor.parentIdentifier, default: []].append(identifier)
            }
            directChildrenIndex = index
            directChildrenIndexRebuilds &+= 1
        }
        let identifiers = directChildrenIndex?[parent] ?? []
        directChildrenCandidatesVisited &+= UInt64(identifiers.count)
        return identifiers
    }

    private func insertIndexedChildLocked(_ identifier: Int, parent: Int?) {
        indexedLiveChildren.removeValue(forKey: parent ?? Self.worldPanelIdentifier)
        guard directChildrenIndex != nil else { return }
        // New IDs are monotonic. Keep bulk panel construction on the append
        // path without retaining a second copy of the parent's COW array.
        if let last = directChildrenIndex?[parent]?.last, identifier > last {
            directChildrenIndex?[parent]?.append(identifier)
            directChildrenIndexUpdates &+= 1
            return
        }
        guard let children = directChildrenIndex?[parent] else {
            directChildrenIndex?[parent] = [identifier]
            directChildrenIndexUpdates &+= 1
            return
        }
        var lower = 0
        var upper = children.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if children[middle] < identifier { lower = middle + 1 } else { upper = middle }
        }
        guard lower == children.count || children[lower] != identifier else { return }
        directChildrenIndex?[parent]?.insert(identifier, at: lower)
        directChildrenIndexUpdates &+= 1
    }

    private func removeIndexedChildLocked(_ identifier: Int, parent: Int?) {
        indexedLiveChildren.removeValue(forKey: parent ?? Self.worldPanelIdentifier)
        guard directChildrenIndex != nil else { return }
        directChildrenIndex?[parent]?.removeAll { $0 == identifier }
        if directChildrenIndex?[parent]?.isEmpty == true {
            directChildrenIndex?.removeValue(forKey: parent)
        }
        directChildrenIndexUpdates &+= 1
    }

    fileprivate func noteSizeToChildrenDependency(
        for panel: GMLuaPanelValue,
        width: Bool,
        height: Bool
    ) {
        lock.lock()
        if width { panel.sizesToChildrenWidth = true }
        if height { panel.sizesToChildrenHeight = true }
        lock.unlock()
    }

    /// Must be called while `lock` is held. `SizeToChildren` makes a panel's
    /// next layout dependent on the lower-right extent of its direct children.
    /// If a child changes that measured extent after its parent has already run
    /// in the current frame, queue only that dependency chain for a bounded
    /// fixed-point pass.
    private func invalidateSizeDependentParentLocked(
        for child: GMLuaPanelValue,
        oldBounds: (x: Double, y: Double, width: Double, height: Double),
        newBounds: (x: Double, y: Double, width: Double, height: Double)
    ) {
        guard let parentIdentifier = child.parentIdentifier,
              let parentValue = panels[parentIdentifier],
              let parent = panelDescriptor(from: parentValue),
              GMLuaTypeSystem.typedObject(from: parentValue)?.isValid == true else {
            return
        }
        let widthChanged = oldBounds.x + oldBounds.width != newBounds.x + newBounds.width
        let heightChanged = oldBounds.y + oldBounds.height != newBounds.y + newBounds.height
        guard (parent.sizesToChildrenWidth && widthChanged) ||
                (parent.sizesToChildrenHeight && heightChanged) else {
            return
        }
        parent.isLayoutInvalidated = true
        pendingDependentLayoutIdentifiers.insert(parentIdentifier)
    }

    fileprivate func hasParent(identifier: Int, ancestorIdentifier: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if identifier == Self.worldPanelIdentifier { return false }
        guard let start = panels[identifier].flatMap({ panelDescriptor(from: $0) }) else {
            return false
        }
        var reachesHUDRoot = start.isParentedToHUD
        var current = start.parentIdentifier
        var visited: Set<Int> = []
        while let candidate = current, visited.insert(candidate).inserted {
            if candidate == ancestorIdentifier { return true }
            if candidate == Self.overlayPanelIdentifier {
                reachesHUDRoot = true
                break
            }
            guard let descriptor = panels[candidate]
                .flatMap({ panelDescriptor(from: $0) }) else { break }
            reachesHUDRoot = reachesHUDRoot || descriptor.isParentedToHUD
            current = descriptor.parentIdentifier
        }
        return ancestorIdentifier == Self.worldPanelIdentifier && !reachesHUDRoot
    }

    /// Returns the panel's upper-left corner in screen coordinates by walking
    /// the actual native parent graph. Keeping this in the registry makes
    /// LocalToScreen and ScreenToLocal share the same validity and cycle
    /// checks instead of relying on the most recent render snapshot.
    fileprivate func screenOrigin(identifier: Int) throws -> (x: Double, y: Double) {
        if identifier == Self.worldPanelIdentifier ||
            identifier == Self.overlayPanelIdentifier {
            return (0, 0)
        }
        lock.lock()
        defer { lock.unlock() }

        var originX = 0.0
        var originY = 0.0
        var current: Int? = identifier
        var visited: Set<Int> = []
        while let currentIdentifier = current {
            guard visited.insert(currentIdentifier).inserted else {
                throw LuaError.runtime("cycle in Panel parent hierarchy")
            }
            if currentIdentifier == Self.overlayPanelIdentifier { break }
            guard let value = panels[currentIdentifier],
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true,
                  let panel = panelDescriptor(from: value) else {
                throw LuaError.runtime("invalid Panel in parent hierarchy")
            }
            originX += panel.x
            originY += panel.y
            if panel.isPopup { break }
            current = panel.parentIdentifier
        }
        return (originX, originY)
    }

    fileprivate func setKeyboardInputEnabled(identifier: Int, enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        var pending = [identifier]
        var visited: Set<Int> = []
        while let current = pending.popLast(), visited.insert(current).inserted {
            guard let value = panels[current],
                  let descriptor = panelDescriptor(from: value),
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { continue }
            descriptor.keyboardInputEnabled = enabled
            pending.append(contentsOf: directChildIdentifiersLocked(parent: current))
        }
    }

    fileprivate func focus(identifier: Int) {
        var focusTopLevelIdentifier: Int?
        lock.lock()
        focusedPanelIdentifier = identifier
        var candidate: Int? = identifier
        var visited: Set<Int> = []
        while let current = candidate,
              visited.insert(current).inserted,
              let value = panels[current],
              let descriptor = panelDescriptor(from: value) {
            if descriptor.isFocusTopLevel {
                focusTopLevelIdentifier = current
                break
            }
            candidate = descriptor.parentIdentifier
        }
        lock.unlock()
        if let focusTopLevelIdentifier {
            moveToStackEdge(identifier: focusTopLevelIdentifier, front: true)
        }
    }

    fileprivate func isFocused(identifier: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return focusedPanelIdentifier == identifier
    }

    fileprivate func setMouseCapture(identifier: Int, captured: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard panels[identifier] != nil else { return }
        if captured {
            mouseCapturePanelIdentifier = identifier
        } else if mouseCapturePanelIdentifier == identifier {
            mouseCapturePanelIdentifier = nil
        }
    }

    fileprivate func invalidateLayout(identifier: Int, layoutNow: Bool) throws {
        if identifier == Self.worldPanelIdentifier ||
            identifier == Self.overlayPanelIdentifier {
            // WorldPanel and OverlayPanel are engine-owned viewport roots
            // rather than entries in the script-created panel map. Stock
            // Panel:GetSkin walks through either root and invalidates it while
            // caching the inherited skin; retain that real root state without
            // dispatching a Lua PerformLayout on the viewport itself.
            lock.lock()
            if identifier == Self.worldPanelIdentifier {
                worldPanelDescriptor.isLayoutInvalidated = true
            } else {
                overlayPanelDescriptor.isLayoutInvalidated = true
            }
            lock.unlock()
            return
        }
        let shouldPerformImmediately: Bool
        lock.lock()
        guard let value = panels[identifier],
              let descriptor = panelDescriptor(from: value),
              GMLuaTypeSystem.typedObject(from: value)?.isValid == true else {
            lock.unlock()
            throw LuaError.runtime("invalid Panel")
        }
        descriptor.isLayoutInvalidated = true
        shouldPerformImmediately = layoutNow && !descriptor.isPerformingLayout
        lock.unlock()

        if shouldPerformImmediately {
            _ = try performLayout(identifier: identifier, immediate: true)
        }
    }

    /// Dispatches deferred Lua `PerformLayout` hooks at a host-selected VGUI
    /// frame boundary. Each panel present at the start is visited at most once;
    /// a hook that invalidates itself remains pending for a later boundary.
    /// Like Source Panel::Think, locally hidden panels retain deferred layout
    /// until shown. InvalidateLayout(true) remains immediate even when hidden.
    ///
    /// This advances logical Lua layout only. It does not claim UIKit, docking,
    /// clipping, hit-testing, or renderer-backed geometry is implemented.
    @discardableResult
    public func performPendingLayouts(maxLayouts: Int = .max) throws -> Int {
        try performPendingLayouts(scope: .all, maxLayouts: maxLayouts)
    }

    @discardableResult
    private func performPendingLayouts(
        scope: GMLuaVGUIRenderScope,
        maxLayouts: Int = .max
    ) throws -> Int {
        try finalizeMarkedPanelRemovals()
        guard maxLayouts > 0 else { return 0 }

        lock.lock()
        let identifiers: [Int]
        if scope == .all {
            // Preserve the start-of-pass snapshot and ascending dispatch order,
            // but don't allocate a full descriptor index or sort clean panels.
            identifiers = panels.compactMap { identifier, value -> Int? in
                guard let descriptor = panelDescriptor(from: value),
                      descriptor.isVisible,
                      descriptor.isLayoutInvalidated,
                      !descriptor.isPerformingLayout,
                      GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
                return identifier
            }.sorted()
        } else {
            let descriptors = livePanelDescriptorsLocked(scope: scope)
            identifiers = descriptors.compactMap { identifier, descriptor -> Int? in
                guard descriptor.isVisible, descriptor.isLayoutInvalidated, !descriptor.isPerformingLayout,
                      let value = panels[identifier],
                      GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
                return identifier
            }.sorted()
        }
        lock.unlock()

        var performed = 0
        for identifier in identifiers {
            // A deferred panel must not consume the caller's layout budget.
            if performed == maxLayouts { break }
            if try performLayout(identifier: identifier) {
                performed += 1
            }
        }
        return performed
    }

    /// Settles only layout work introduced by an already-observed
    /// `SizeToChildren` dependency. Ordinary deferred invalidation keeps the
    /// public one-pass contract above, while a late child resize can revisit
    /// the exact ancestor chain that measured it before the frame is painted.
    /// Both total work and per-panel recursion are bounded and fail loudly.
    private func performDependentLayoutsToFixedPoint(
        scope: GMLuaVGUIRenderScope = .all,
        maxLayouts: Int = 16_384,
        maxLayoutsPerPanel: Int = 64
    ) throws -> Int {
        var performed = 0
        var visits: [Int: Int] = [:]

        while true {
            let identifier: Int?
            let diagnostic: String?
            lock.lock()
            let next: Int?
            if case .all = scope {
                next = pendingDependentLayoutIdentifiers.minimum()
            } else {
                next = pendingDependentLayoutIdentifiers.filter {
                    panelIdentifierLocked($0, isIn: scope)
                }.min()
            }
            if performed >= maxLayouts, next != nil {
                let scopedPending = pendingDependentLayoutIdentifiers.filter {
                    panelIdentifierLocked($0, isIn: scope)
                }
                diagnostic = scopedPending.sorted().prefix(8).map { pending in
                    let className = panels[pending]
                        .flatMap { panelDescriptor(from: $0) }?.requestedClassName ?? "<removed>"
                    return "\(pending):\(className)"
                }.joined(separator: ",")
                identifier = nil
            } else {
                diagnostic = nil
                identifier = next
                if let identifier {
                    pendingDependentLayoutIdentifiers.remove(identifier)
                }
            }
            lock.unlock()

            if let diagnostic {
                throw LuaError.runtime(
                    "VGUI dependent layout fixed-point exceeded \(maxLayouts) passes; " +
                        "pending=\(diagnostic)"
                )
            }
            guard let identifier else { return performed }

            lock.lock()
            let isPending = panels[identifier].flatMap { value -> Bool? in
                guard let descriptor = panelDescriptor(from: value) else { return nil }
                return descriptor.isLayoutInvalidated &&
                    !descriptor.isPerformingLayout &&
                    GMLuaTypeSystem.typedObject(from: value)?.isValid == true
            } ?? false
            lock.unlock()
            guard isPending else { continue }

            let visitCount = visits[identifier, default: 0] + 1
            guard visitCount <= maxLayoutsPerPanel else {
                lock.lock()
                let className = panels[identifier]
                    .flatMap { panelDescriptor(from: $0) }?.requestedClassName ?? "<removed>"
                let geometry = panels[identifier].flatMap { panelDescriptor(from: $0) }
                    .map { "\($0.width)x\($0.height)" } ?? "removed"
                let children = panels.values.compactMap { value -> String? in
                    guard let child = panelDescriptor(from: value), child.parentIdentifier == identifier else { return nil }
                    return "\(child.requestedClassName)=\(child.width)x\(child.height)"
                }.sorted().prefix(8).joined(separator: ",")
                lock.unlock()
                throw LuaError.runtime(
                    "VGUI dependent layout fixed-point recursion limit exceeded for " +
                        "'\(className)' (panel \(identifier), size=\(geometry), children=\(children))"
                )
            }
            visits[identifier] = visitCount

            if try performLayout(identifier: identifier) {
                performed += 1
                // Only actual child-extent/docking dependencies enqueue this
                // worklist. OnSizeChanged or scripted InvalidateLayout during
                // PerformLayout is ordinary deferred work for the next frame,
                // not permission to recursively run the same callback now.
            }
        }
    }

    private func hasPendingDependentLayouts(
        scope: GMLuaVGUIRenderScope = .all
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingDependentLayoutIdentifiers.contains {
            panelIdentifierLocked($0, isIn: scope)
        }
    }

    private func performLayout(identifier: Int, immediate: Bool = false) throws -> Bool {
        let value: LuaValue
        let descriptor: GMLuaPanelValue

        lock.lock()
        guard let storedValue = panels[identifier],
              let storedDescriptor = panelDescriptor(from: storedValue),
              storedDescriptor.isLayoutInvalidated,
              !storedDescriptor.isPerformingLayout,
              GMLuaTypeSystem.typedObject(from: storedValue)?.isValid == true else {
            lock.unlock()
            return false
        }
        // A FILL or horizontal strip has no content width until its owner
        // has allocated some space. Keep the invalidation for the next
        // sizing pass, allowing InvalidateLayout(true) to remain synchronous.
        if !immediate, storedDescriptor.width <= 0,
           storedDescriptor.dock == .fill || storedDescriptor.dock == .top || storedDescriptor.dock == .bottom {
            lock.unlock()
            return false
        }
        value = storedValue
        descriptor = storedDescriptor
        let initialSize = (descriptor.width, descriptor.height)
        descriptor.isLayoutInvalidated = false
        descriptor.isPerformingLayout = true
        descriptor.receivedLayoutResize = false
        lock.unlock()

        var succeeded = false
        defer {
            lock.lock()
            descriptor.isPerformingLayout = false
            if succeeded {
                // Menu options briefly measure their contents, add padding,
                // then restore the row size. A net resize needs another pass.
                // Explicit Lua invalidation stays pending even at the same size.
                if descriptor.receivedLayoutResize &&
                    initialSize != (descriptor.width, descriptor.height) {
                    descriptor.isLayoutInvalidated = true
                }
                completedLayoutPasses &+= 1
            } else if panels[identifier] != nil,
                      GMLuaTypeSystem.typedObject(from: value)?.isValid == true {
                descriptor.isLayoutInvalidated = true
            }
            lock.unlock()
        }

        let callback = try indexedPanelTableValue(.string("PerformLayout"), in: descriptor.instanceTable)
        if case .luaFunction = callback {
            _ = try callVGUIFunction(callback, arguments: [
                value, .number(descriptor.width), .number(descriptor.height)
            ])
        } else if case .nativeFunction = callback {
            _ = try callVGUIFunction(callback, arguments: [
                value, .number(descriptor.width), .number(descriptor.height)
            ])
        }
        succeeded = true
        return true
    }

    fileprivate func allPanels() -> [LuaValue] {
        lock.lock()
        defer { lock.unlock() }
        return panels.keys.sorted().compactMap { identifier in
            guard let value = panels[identifier],
                  GMLuaTypeSystem.typedObject(from: value)?.isValid == true else { return nil }
            return value
        }
    }

    fileprivate func prepare(_ descriptor: GMLuaPanelValue) throws {
        let classValue = try state.rawTableValue(
            for: .string("ClassName"),
            in: descriptor.instanceTable
        )
        if case let .string(className) = classValue {
            withPanelState { descriptor.requestedClassName = className.utf8String }
        }

        let table = try registeredControl(named: descriptor.requestedClassName)
        if let table { try prepare(descriptor, using: table) }
    }

    /// The shipped scripted-panels extension replaces native `vgui.Register`
    /// with a Lua `PanelFactory`. Resolve both stores so engine behaviors can
    /// inspect addon-defined ancestry without assuming which factory owns it.
    private func registeredControl(named name: String) throws -> LuaTable? {
        if let control = control(named: name) { return control }
        guard case let .table(vgui) = state.getGlobal("vgui") else { return nil }
        let getter = try state.rawTableValue(
            for: .string("GetControlTable"),
            in: vgui
        )
        switch getter {
        case .luaFunction, .nativeFunction:
            if case let .table(found) = try state.call(
                getter,
                arguments: [.string(LuaString(name))]
            ).first ?? .nilValue {
                return found
            }
            return nil
        default:
            return nil
        }
    }

    private func prepare(_ descriptor: GMLuaPanelValue, using control: LuaTable) throws {
        let proxyMetatable = LuaTable()
        try state.setRawTableValue(
            .table(control),
            for: .string("__index"),
            in: proxyMetatable
        )
        descriptor.instanceTable.metatable = proxyMetatable
    }

    private func resolveClassChain(
        _ requestedClassName: String
    ) throws -> (engineClassName: String, controlsBaseFirst: [LuaTable])? {
        if Self.engineClassNames.contains(requestedClassName) {
            return (requestedClassName, [])
        }

        var current = requestedClassName
        var visited: Set<String> = []
        var derivedFirst: [LuaTable] = []
        while !Self.engineClassNames.contains(current) {
            guard visited.insert(current).inserted else {
                throw LuaError.runtime("loop in VGUI base classes for '\(requestedClassName)'")
            }
            guard let control = control(named: current) else { return nil }
            derivedFirst.append(control)
            let base = try state.rawTableValue(for: .string("Base"), in: control)
            guard case let .string(baseName) = base else { return nil }
            current = baseName.utf8String
        }
        return (current, Array(derivedFirst.reversed()))
    }

    /// Tests the registered class-name chain without relying on the final
    /// native engine class. Lua controls derived from `DFrame` all resolve to
    /// the native `Panel` engine class, but must retain DFrame sizing behavior.
    private func className(
        _ requestedClassName: String,
        derivesFrom expectedBaseName: String
    ) throws -> Bool {
        var current = requestedClassName
        var visited: Set<String> = []
        while true {
            if current == expectedBaseName { return true }
            guard visited.insert(current).inserted else {
                throw LuaError.runtime(
                    "loop in VGUI base classes for '\(requestedClassName)'"
                )
            }
            guard !Self.engineClassNames.contains(current),
                  let control = try registeredControl(named: current) else {
                return false
            }
            let base = try state.rawTableValue(
                for: .string("Base"),
                in: control
            )
            guard case let .string(baseName) = base else { return false }
            current = baseName.utf8String
        }
    }

    private func descendantIdentifiers(of root: Int) -> [Int] {
        // Snapshot edges once in the existing dictionary iteration order.
        // OnRemove ordering must not change to the sorted GetChildren order,
        // but scanning the complete registry for every descendant is quadratic.
        var children: [Int: [Int]] = [:]
        for (identifier, value) in panels {
            guard let descriptor = panelDescriptor(from: value),
                  let parent = descriptor.parentIdentifier else { continue }
            children[parent, default: []].append(identifier)
        }
        var result: [Int] = []
        var pending = [root]
        var visited: Set<Int> = []
        while let current = pending.popLast() {
            guard visited.insert(current).inserted else { continue }
            result.append(current)
            pending.append(contentsOf: children[current] ?? [])
        }
        return result
    }

    fileprivate func setSemanticIndex(_ value: LuaValue) {
        semanticIndex = value
    }
}

public enum GMLuaVGUI {
    @discardableResult
    public static func install(
        into state: LuaState,
        typeSystem: GMLuaTypeSystem,
        screenMetrics: GMLuaScreenMetrics? = nil,
        surfaceCommandState: GMLuaSurfaceCommandState? = nil,
        languageRegistry: GMLuaLanguageRegistry? = nil
    ) throws -> GMLuaVGUIRegistry {
        guard let panelMetatable = typeSystem.metatable(named: "Panel") else {
            throw LuaError.runtime("GLua Panel metatable was not installed")
        }
        let registry = try GMLuaVGUIRegistry(
            state: state,
            typeSystem: typeSystem,
            panelMetatable: panelMetatable,
            screenMetrics: screenMetrics,
            surfaceCommandState: surfaceCommandState,
            languageRegistry: languageRegistry
        )
        let semanticIndex = try state.executeReturningValues(
            "return function(container, key) return container[key] end",
            sourceName: "=[GModLua VGUI index helper]"
        ).first ?? .nilValue
        registry.setSemanticIndex(semanticIndex)

        let panelIndex = nativeFunction(
            name: "Panel.__index",
            registry: registry
        ) { arguments in
            guard arguments.count >= 2,
                  let descriptor = panelDescriptor(from: arguments[0]) else {
                return [.nilValue]
            }
            if case let .string(key) = arguments[1], key.count == 1 {
                switch key[0] {
                case UInt8(ascii: "x"): return [.number(registry.withPanelState { descriptor.x })]
                case UInt8(ascii: "y"): return [.number(registry.withPanelState { descriptor.y })]
                default: break
                }
            }
            let value = try registry.indexedPanelTableValue(arguments[1], in: descriptor.instanceTable)
            if !isNil(value) { return [value] }
            let nativeValue = try state.rawTableValue(for: arguments[1], in: panelMetatable)
            if !isNil(nativeValue) { return [nativeValue] }
            guard case let .string(key) = arguments[1],
                  isLikelyVGUIMethodName(key) else {
                return [.nilValue]
            }
            registry.noteMissingMemberLookup(
                panel: descriptor,
                methodName: key.utf8String
            )
            return [.nilValue]
        }
        let panelNewIndex = nativeFunction(
            name: "Panel.__newindex",
            registry: registry
        ) { arguments in
            guard arguments.count >= 3,
                  let descriptor = panelDescriptor(from: arguments[0]) else {
                throw LuaError.runtime("attempt to index an invalid Panel")
            }
            if case let .string(key) = arguments[1],
               key.utf8String == "x" || key.utf8String == "y" {
                guard case let .number(coordinate) = arguments[2], coordinate.isFinite else {
                    throw LuaError.runtime(
                        "Panel.\(key.utf8String) requires a finite number"
                    )
                }
                if key.utf8String == "x" {
                    registry.withPanelState { descriptor.x = coordinate }
                } else {
                    registry.withPanelState { descriptor.y = coordinate }
                }
            }
            try state.setRawTableValue(
                arguments[2],
                for: arguments[1],
                in: descriptor.instanceTable
            )
            return []
        }
        try set(panelIndex, "__index", panelMetatable, state)
        try set(panelNewIndex, "__newindex", panelMetatable, state)

        try installPanelMethods(
            state: state,
            registry: registry,
            panelMetatable: panelMetatable
        )

        let vgui = LuaTable()
        let register = nativeFunction(name: "vgui.Register", registry: registry) { arguments in
            let className = try requiredString(arguments, 0, "Register")
            guard arguments.indices.contains(1), case let .table(control) = arguments[1] else {
                throw LuaError.runtime("bad argument #2 to 'Register' (table expected)")
            }
            let baseName = try optionalString(arguments, 2, "Panel", "Register")
            try registry.registerControl(name: className, table: control, baseName: baseName)
            state.setGlobal("PANEL", value: .nilValue)
            return [.table(control)]
        }
        let getControlTable = nativeFunction(
            name: "vgui.GetControlTable",
            registry: registry
        ) { arguments in
            let className = try requiredString(arguments, 0, "GetControlTable")
            return [registry.control(named: className).map(LuaValue.table) ?? .nilValue]
        }
        let exists = nativeFunction(name: "vgui.Exists", registry: registry) { arguments in
            let className = try requiredString(arguments, 0, "Exists")
            return [.boolean(registry.control(named: className) != nil)]
        }
        let create = nativeFunction(name: "vgui.Create", registry: registry) { arguments in
            let className = try requiredString(arguments, 0, "Create")
            let parent = arguments.indices.contains(1) ? arguments[1] : nil
            let name: String?
            if arguments.indices.contains(2), !isNil(arguments[2]) {
                name = try requiredString(arguments, 2, "Create")
            } else {
                name = nil
            }
            return [try registry.create(className: className, parent: parent, name: name)]
        }
        let getAll = nativeFunction(name: "vgui.GetAll", registry: registry) { _ in
            let table = LuaTable()
            for (offset, value) in registry.allPanels().enumerated() {
                try state.setRawTableValue(
                    value,
                    for: .number(Double(offset + 1)),
                    in: table
                )
            }
            return [.table(table)]
        }
        let getHoveredPanel = nativeFunction(
            name: "vgui.GetHoveredPanel",
            registry: registry
        ) { _ in
            [registry.hoveredPanel() ?? .nilValue]
        }
        let getKeyboardFocus = nativeFunction(
            name: "vgui.GetKeyboardFocus",
            registry: registry
        ) { _ in
            [registry.keyboardFocusPanel() ?? .nilValue]
        }
        let cursorVisible = nativeFunction(name: "vgui.CursorVisible", registry: registry) { _ in
            [.boolean(registry.isCursorVisible)]
        }
        let getWorldPanel = nativeFunction(
            name: "vgui.GetWorldPanel",
            registry: registry
        ) { _ in
            [registry.worldPanel()]
        }
        let getOverlayPanel = nativeFunction(
            name: "GetOverlayPanel",
            registry: registry
        ) { _ in
            [registry.overlayPanel()]
        }
        let focusedHasParent = nativeFunction(
            name: "vgui.FocusedHasParent",
            registry: registry
        ) { arguments in
            guard let candidate = arguments.first,
                  let ancestor = panelDescriptor(from: candidate),
                  GMLuaTypeSystem.typedObject(from: candidate)?.isValid == true,
                  let focusedValue = registry.keyboardFocusPanel(),
                  let focused = panelDescriptor(from: focusedValue) else {
                return [.boolean(false)]
            }
            return [.boolean(registry.hasParent(
                identifier: focused.identifier,
                ancestorIdentifier: ancestor.identifier
            ))]
        }

        for (name, value) in [
            ("Register", register), ("GetControlTable", getControlTable),
            ("Exists", exists), ("Create", create), ("GetAll", getAll),
            ("GetHoveredPanel", getHoveredPanel),
            ("CursorVisible", cursorVisible),
            ("GetKeyboardFocus", getKeyboardFocus),
            ("GetWorldPanel", getWorldPanel),
            ("FocusedHasParent", focusedHasParent)
        ] {
            try set(value, name, vgui, state)
        }
        state.setGlobal("vgui", value: .table(vgui))
        state.setGlobal("GetOverlayPanel", value: getOverlayPanel)

        let gui: LuaTable
        if case let .table(existing) = state.getGlobal("gui") {
            gui = existing
        } else {
            gui = LuaTable()
        }
        let mouseX = nativeFunction(name: "gui.MouseX", registry: registry) { _ in
            [.number(registry.logicalPointerCoordinates().x)]
        }
        let mouseY = nativeFunction(name: "gui.MouseY", registry: registry) { _ in
            [.number(registry.logicalPointerCoordinates().y)]
        }
        try set(mouseX, "MouseX", gui, state)
        try set(mouseY, "MouseY", gui, state)
        try registry.guiController.install(into: state, gui: gui)
        state.setGlobal("gui", value: .table(gui))

        for (name, value) in [
            ("NODOCK", GMLuaPanelDock.none.rawValue),
            ("TOP", GMLuaPanelDock.top.rawValue),
            ("LEFT", GMLuaPanelDock.left.rawValue),
            ("RIGHT", GMLuaPanelDock.right.rawValue),
            ("BOTTOM", GMLuaPanelDock.bottom.rawValue),
            ("FILL", GMLuaPanelDock.fill.rawValue),
            ("MOUSE_LEFT", 107), ("MOUSE_RIGHT", 108), ("MOUSE_MIDDLE", 109),
            // Source model-lighting BOX enum, used by stock DModelPanel.Init.
            ("BOX_FRONT", 0), ("BOX_BACK", 1), ("BOX_RIGHT", 2),
            ("BOX_LEFT", 3), ("BOX_TOP", 4), ("BOX_BOTTOM", 5),
            // Public Facepunch KEY enum; this is a button code, not IN_*.
            ("KEY_ESCAPE", 70), ("KEY_ENTER", 64), ("KEY_SPACE", 65)
        ] {
            state.setGlobal(name, value: .number(Double(value)))
        }
        return registry
    }

    private static func installPanelMethods(
        state: LuaState,
        registry: GMLuaVGUIRegistry,
        panelMetatable: LuaTable
    ) throws {
        let methods: [(String, LuaNativeFunction)] = [
            ("GetTable", { arguments in
                [.table(try requiredPanel(arguments, "GetTable").instanceTable)]
            }),
            ("GetName", { arguments in
                [.string(LuaString(try requiredPanel(arguments, "GetName").name))]
            }),
            ("SetName", { arguments in
                let panel = try requiredPanel(arguments, "SetName")
                panel.name = try requiredString(arguments, 1, "SetName")
                return []
            }),
            ("GetClassName", { arguments in
                let panel = try requiredPanel(arguments, "GetClassName")
                return [.string(LuaString(panel.requestedClassName))]
            }),
            ("IsLoading", { arguments in
                let panel = try requiredHTMLPanel(arguments, "IsLoading")
                return [.boolean(panel.htmlDocumentLoadState == .loading)]
            }),
            ("NewObject", { arguments in
                let panel = try requiredHTMLPanel(arguments, "NewObject")
                let objectName = try requiredLuaString(arguments, 1, "NewObject")
                if !panel.htmlJavaScriptObjects.contains(objectName) {
                    panel.htmlJavaScriptObjects.append(objectName)
                }
                return []
            }),
            ("NewObjectCallback", { arguments in
                let panel = try requiredHTMLPanel(arguments, "NewObjectCallback")
                let registration = GMLuaHTMLJavaScriptCallbackSnapshot(
                    objectName: try requiredLuaString(
                        arguments,
                        1,
                        "NewObjectCallback"
                    ),
                    callbackName: try requiredLuaString(
                        arguments,
                        2,
                        "NewObjectCallback"
                    )
                )
                if !panel.htmlJavaScriptCallbacks.contains(registration) {
                    panel.htmlJavaScriptCallbacks.append(registration)
                }
                return []
            }),
            ("OpenURL", { arguments in
                let panel = try requiredHTMLPanel(arguments, "OpenURL")
                try registry.beginHTMLDocumentLoad(
                    panel,
                    url: try requiredLuaString(arguments, 1, "OpenURL"),
                    html: nil
                )
                return []
            }),
            ("SetHTML", { arguments in
                let panel = try requiredHTMLPanel(arguments, "SetHTML")
                try registry.beginHTMLDocumentLoad(
                    panel,
                    url: nil,
                    html: try requiredLuaString(arguments, 1, "SetHTML")
                )
                return []
            }),
            ("GetParent", { arguments in
                let panel = try requiredPanel(arguments, "GetParent")
                if panel.identifier == GMLuaVGUIRegistry.worldPanelIdentifier {
                    return [.nilValue]
                }
                if panel.parentIdentifier == nil {
                    return [panel.isParentedToHUD
                        ? .nilValue
                        : registry.worldPanel()]
                }
                return [registry.retainedPanel(identifier: panel.parentIdentifier) ?? .nilValue]
            }),
            ("SetParent", { arguments in
                let panel = try requiredPanel(arguments, "SetParent")
                if arguments.count < 2 || isNil(arguments[1]) {
                    try registry.setParent(identifier: panel.identifier, parentIdentifier: nil)
                    return []
                }
                guard let parent = panelDescriptor(from: arguments[1]),
                      GMLuaTypeSystem.typedObject(from: arguments[1])?.isValid == true else {
                    throw LuaError.runtime("bad argument #1 to 'SetParent' (Panel expected)")
                }
                try registry.setParent(
                    identifier: panel.identifier,
                    parentIdentifier: parent.identifier
                )
                return []
            }),
            ("ParentToHUD", { arguments in
                let panel = try requiredPanel(arguments, "ParentToHUD")
                try registry.parentToHUD(identifier: panel.identifier)
                return []
            }),
            ("GetChildren", { arguments in
                let panel = try requiredPanel(arguments, "GetChildren")
                let result = LuaTable()
                for (offset, child) in registry.children(of: panel.identifier).enumerated() {
                    try state.setRawTableValue(
                        child,
                        for: .number(Double(offset + 1)),
                        in: result
                    )
                }
                return [.table(result)]
            }),
            ("ChildCount", { arguments in
                let panel = try requiredPanel(arguments, "ChildCount")
                return [.number(Double(registry.childCount(of: panel.identifier)))]
            }),
            ("HasChildren", { arguments in
                let panel = try requiredPanel(arguments, "HasChildren")
                return [.boolean(registry.childCount(of: panel.identifier) > 0)]
            }),
            ("GetChild", { arguments in
                let panel = try requiredPanel(arguments, "GetChild")
                let index = try requiredInteger(arguments, 1, "GetChild")
                return [registry.child(of: panel.identifier, at: index) ?? .nilValue]
            }),
            ("HasParent", { arguments in
                let panel = try requiredPanel(arguments, "HasParent")
                guard arguments.indices.contains(1),
                      let ancestor = panelDescriptor(from: arguments[1]),
                      GMLuaTypeSystem.typedObject(from: arguments[1])?.isValid == true else {
                    return [.boolean(false)]
                }
                return [.boolean(registry.hasParent(
                    identifier: panel.identifier,
                    ancestorIdentifier: ancestor.identifier
                ))]
            }),
            ("SetPos", { arguments in
                let panel = try requiredPanel(arguments, "SetPos")
                let x = try requiredNumber(arguments, 1, "SetPos")
                let y = try requiredNumber(arguments, 2, "SetPos")
                registry.setPanelPosition(panel, x: x, y: y)
                try state.setRawTableValue(.number(x), for: .string("x"), in: panel.instanceTable)
                try state.setRawTableValue(.number(y), for: .string("y"), in: panel.instanceTable)
                return []
            }),
            ("GetPos", { arguments in
                let panel = try requiredPanel(arguments, "GetPos")
                return [.number(panel.x), .number(panel.y)]
            }),
            ("LocalToScreen", { arguments in
                let panel = try requiredPanel(arguments, "LocalToScreen")
                let x = try requiredNumber(arguments, 1, "LocalToScreen")
                let y = try requiredNumber(arguments, 2, "LocalToScreen")
                let origin = try registry.screenOrigin(identifier: panel.identifier)
                return [.number(origin.x + x), .number(origin.y + y)]
            }),
            ("ScreenToLocal", { arguments in
                let panel = try requiredPanel(arguments, "ScreenToLocal")
                let x = try requiredNumber(arguments, 1, "ScreenToLocal")
                let y = try requiredNumber(arguments, 2, "ScreenToLocal")
                let origin = try registry.screenOrigin(identifier: panel.identifier)
                return [.number(x - origin.x), .number(y - origin.y)]
            }),
            ("CursorPos", { arguments in
                let panel = try requiredPanel(arguments, "CursorPos")
                let pointer = registry.logicalPointerCoordinates()
                let origin = try registry.screenOrigin(identifier: panel.identifier)
                return [.number(pointer.x - origin.x), .number(pointer.y - origin.y)]
            }),
            ("SetSize", { arguments in
                let panel = try requiredPanel(arguments, "SetSize")
                try registry.setPanelSize(
                    panel,
                    width: try requiredNumber(arguments, 1, "SetSize"),
                    height: try requiredNumber(arguments, 2, "SetSize")
                )
                return []
            }),
            ("SetWide", { arguments in
                let panel = try requiredPanel(arguments, "SetWide")
                try registry.setPanelSize(
                    panel,
                    width: try requiredNumber(arguments, 1, "SetWide"),
                    height: registry.withPanelState { panel.height }
                )
                return []
            }),
            ("SetTall", { arguments in
                let panel = try requiredPanel(arguments, "SetTall")
                try registry.setPanelSize(
                    panel,
                    width: registry.withPanelState { panel.width },
                    height: try requiredNumber(arguments, 1, "SetTall")
                )
                return []
            }),
            ("GetSize", { arguments in
                let panel = try requiredPanel(arguments, "GetSize")
                registry.synchronizeWorldPanelSizeIfNeeded(panel)
                return [.number(panel.width), .number(panel.height)]
            }),
            ("ChildrenSize", { arguments in
                let panel = try requiredPanel(arguments, "ChildrenSize")
                let size = registry.childrenSize(of: panel.identifier)
                return [.number(size.width), .number(size.height)]
            }),
            ("SizeToChildren", { arguments in
                let panel = try requiredPanel(arguments, "SizeToChildren")
                let sizeWidth = try optionalBoolean(
                    arguments,
                    1,
                    false,
                    "SizeToChildren"
                )
                let sizeHeight = try optionalBoolean(
                    arguments,
                    2,
                    false,
                    "SizeToChildren"
                )
                guard sizeWidth || sizeHeight else { return [] }
                registry.noteSizeToChildrenDependency(
                    for: panel,
                    width: sizeWidth,
                    height: sizeHeight
                )
                let childSize = registry.childrenSize(of: panel.identifier)
                try registry.setPanelSize(
                    panel,
                    width: sizeWidth ? childSize.width : registry.withPanelState { panel.width },
                    height: sizeHeight ? childSize.height : registry.withPanelState { panel.height }
                )
                return []
            }),
            ("GetWide", { arguments in
                let panel = try requiredPanel(arguments, "GetWide")
                registry.synchronizeWorldPanelSizeIfNeeded(panel)
                return [.number(panel.width)]
            }),
            ("GetTall", { arguments in
                let panel = try requiredPanel(arguments, "GetTall")
                registry.synchronizeWorldPanelSizeIfNeeded(panel)
                return [.number(panel.height)]
            }),
            ("GetBounds", { arguments in
                let panel = try requiredPanel(arguments, "GetBounds")
                registry.synchronizeWorldPanelSizeIfNeeded(panel)
                return [
                    .number(panel.x), .number(panel.y),
                    .number(panel.width), .number(panel.height)
                ]
            }),
            ("Dock", { arguments in
                let panel = try requiredPanel(arguments, "Dock")
                let raw = try requiredInteger(arguments, 1, "Dock")
                guard let dock = GMLuaPanelDock(rawValue: raw) else {
                    throw LuaError.runtime("bad argument #1 to 'Dock' (valid dock enum expected)")
                }
                panel.dock = dock
                return []
            }),
            ("GetDock", { arguments in
                [.number(Double(try requiredPanel(arguments, "GetDock").dock.rawValue))]
            }),
            ("DockMargin", { arguments in
                let panel = try requiredPanel(arguments, "DockMargin")
                panel.dockMargin = (
                    try requiredNumber(arguments, 1, "DockMargin"),
                    try requiredNumber(arguments, 2, "DockMargin"),
                    try requiredNumber(arguments, 3, "DockMargin"),
                    try requiredNumber(arguments, 4, "DockMargin")
                )
                return []
            }),
            ("GetDockMargin", { arguments in
                let margin = try requiredPanel(
                    arguments,
                    "GetDockMargin"
                ).dockMargin
                return [
                    .number(margin.left),
                    .number(margin.top),
                    .number(margin.right),
                    .number(margin.bottom),
                ]
            }),
            ("DockPadding", { arguments in
                let panel = try requiredPanel(arguments, "DockPadding")
                panel.dockPadding = (
                    try requiredNumber(arguments, 1, "DockPadding"),
                    try requiredNumber(arguments, 2, "DockPadding"),
                    try requiredNumber(arguments, 3, "DockPadding"),
                    try requiredNumber(arguments, 4, "DockPadding")
                )
                return []
            }),
            ("SetClipChildren", { arguments in
                let panel = try requiredPanel(arguments, "SetClipChildren")
                panel.clipsChildren = try requiredBoolean(arguments, 1, "SetClipChildren")
                return []
            }),
            ("NoClipping", { arguments in
                let panel = try requiredPanel(arguments, "NoClipping")
                panel.disablesPaintClipping = try requiredBoolean(
                    arguments,
                    1,
                    "NoClipping"
                )
                return []
            }),
            ("Center", { arguments in
                let panel = try requiredPanel(arguments, "Center")
                if let parentValue = registry.panel(identifier: panel.parentIdentifier),
                   let parent = panelDescriptor(from: parentValue) {
                    panel.x = floor((parent.width - panel.width) * 0.5)
                    panel.y = floor((parent.height - panel.height) * 0.5)
                } else if panel.parentIdentifier == nil,
                          let viewport = registry.screenMetrics?.viewport {
                    panel.x = floor((Double(viewport.width) - panel.width) * 0.5)
                    panel.y = floor((Double(viewport.height) - panel.height) * 0.5)
                } else {
                    throw LuaError.runtime(
                        "Panel:Center requires a parent or an attached live viewport"
                    )
                }
                return []
            }),
            ("InvalidateLayout", { arguments in
                let panel = try requiredPanel(arguments, "InvalidateLayout")
                let layoutNow = try optionalBoolean(
                    arguments,
                    1,
                    false,
                    "InvalidateLayout"
                )
                try registry.invalidateLayout(
                    identifier: panel.identifier,
                    layoutNow: layoutNow
                )
                return []
            }),
            ("OnSizeChanged", { arguments in
                let panel = try requiredPanel(arguments, "OnSizeChanged")
                if panel.isPerformingLayout && panel.sizeChangeDispatchDepth > 0 {
                    panel.receivedLayoutResize = true
                } else {
                    try registry.invalidateLayout(identifier: panel.identifier, layoutNow: false)
                }
                return []
            }),
            ("PerformLayout", { arguments in
                let panel = try requiredPanel(arguments, "PerformLayout")
                // Source Panel::PerformLayout is an empty base virtual. Label
                // overrides it to size its TextImage against the panel width.
                try registry.performNativeLayout(panel)
                return []
            }),
            ("SetText", { arguments in
                let panel = try requiredTextPanel(arguments, "SetText")
                let supplied = try requiredLuaString(arguments, 1, "SetText")
                if panel.engineClassName == "Label" {
                    let clipped = supplied.count <= 1023 ? supplied : LuaString(bytes: Array(supplied.bytes.prefix(1_023)))
                    guard panel.text != clipped else { return [] }
                    panel.text = clipped
                    try registry.invalidateLayout(identifier: panel.identifier, layoutNow: false)
                } else {
                    panel.text = supplied
                    if panel.engineClassName == "TextEntry" {
                        // Valve TextEntry::SetText replaces its stream, calls
                        // GotoTextStart, and clears selection before layout.
                        panel.caretPosition = 0
                    }
                }
                return []
            }),
            ("GetText", { arguments in
                let panel = try requiredTextPanel(arguments, "GetText")
                let text: LuaString
                if panel.engineClassName == "TextEntry" {
                    text = panel.text
                } else {
                    text = LuaString(bytes: Array(panel.text.bytes.prefix(1_023)))
                }
                return [.string(text)]
            }),
            ("GetValue", { arguments in
                let panel = try requiredPanel(arguments, "GetValue")
                guard panel.engineClassName == "Label" || panel.engineClassName == "TextEntry" else {
                    throw unsupportedPanelMethod(panel, "GetValue")
                }
                return [.string(LuaString(bytes: Array(panel.text.bytes.prefix(8_092))))]
            }),
            ("DrawTextEntryText", { arguments in
                let panel = try requiredTextEntry(arguments, "DrawTextEntryText")
                // Some skins pass the optional color overrides directly.
                // Use DTextEntry's own getter for each missing override.
                var colors = arguments
                for (index, name) in [(1, "GetTextColor"), (2, "GetHighlightColor"), (3, "GetCursorColor")]
                    where colors.indices.contains(index) && isNil(colors[index]) {
                    let getter = try registry.indexedPanelTableValue(.string(LuaString(name)), in: panel.instanceTable)
                    switch getter {
                    case .luaFunction, .nativeFunction:
                        colors[index] = try state.call(getter, arguments: [arguments[0]]).first ?? .nilValue
                    default: break
                    }
                }
                let textColor = try requiredPanelColorTable(
                    colors,
                    index: 1,
                    state: state,
                    function: "DrawTextEntryText"
                )
                let highlightColor = try requiredPanelColorTable(
                    colors,
                    index: 2,
                    state: state,
                    function: "DrawTextEntryText"
                )
                let cursorColor = try requiredPanelColorTable(
                    colors,
                    index: 3,
                    state: state,
                    function: "DrawTextEntryText"
                )
                try registry.drawTextEntryText(
                    panel,
                    textColor: textColor,
                    highlightColor: highlightColor,
                    cursorColor: cursorColor
                )
                return []
            }),
            ("DrawFilledRect", { arguments in
                let panel = try requiredPanel(arguments, "DrawFilledRect")
                try registry.drawFilledRect(panel)
                return []
            }),
            ("DrawOutlinedRect", { arguments in
                let panel = try requiredPanel(arguments, "DrawOutlinedRect")
                try registry.drawOutlinedRect(panel)
                return []
            }),
            ("GetCaretPos", { arguments in
                let panel = try requiredTextEntry(arguments, "GetCaretPos")
                return [.number(Double(panel.caretPosition))]
            }),
            ("SetCaretPos", { arguments in
                let panel = try requiredTextEntry(arguments, "SetCaretPos")
                let requested = try requiredNumber(arguments, 1, "SetCaretPos")
                let characterCount = utf8CharacterCount(in: panel.text.bytes)
                if requested <= 0 {
                    panel.caretPosition = 0
                } else if requested >= Double(characterCount) {
                    panel.caretPosition = characterCount
                } else {
                    panel.caretPosition = Int(requested.rounded(.towardZero))
                }
                return []
            }),
            ("SetAllowNonAsciiCharacters", { arguments in
                let panel = try requiredTextEntry(arguments, "SetAllowNonAsciiCharacters")
                panel.allowsNonASCIICharacters = try requiredBoolean(
                    arguments,
                    1,
                    "SetAllowNonAsciiCharacters"
                )
                return []
            }),
            ("SetAllowNumericInputOnly", { arguments in
                let panel = try requiredTextEntry(arguments, "SetAllowNumericInputOnly")
                panel.allowsNumericInputOnly = try requiredBoolean(arguments, 1, "SetAllowNumericInputOnly")
                return []
            }),
            ("SetMaximumCharCount", { arguments in
                let panel = try requiredTextEntry(arguments, "SetMaximumCharCount")
                panel.maximumCharacterCount = try requiredCoercibleInteger(arguments, 1, "SetMaximumCharCount")
                return []
            }),
            ("GetMaximumCharCount", { arguments in
                let panel = try requiredTextEntry(arguments, "GetMaximumCharCount")
                return [.number(Double(panel.maximumCharacterCount))]
            }),
            ("SetExpensiveShadow", { arguments in
                let panel = try requiredLabel(arguments, "SetExpensiveShadow")
                let distance = try requiredNumber(arguments, 1, "SetExpensiveShadow")
                let color = try requiredPanelColorTable(
                    arguments,
                    index: 2,
                    state: state,
                    function: "SetExpensiveShadow"
                )
                panel.expensiveShadow = GMLuaTextShadowSnapshot(
                    distance: distance,
                    color: color
                )
                return []
            }),
            ("SetFontInternal", { arguments in
                let panel = try requiredTextPanel(arguments, "SetFontInternal")
                panel.fontName = try requiredLuaString(arguments, 1, "SetFontInternal")
                return []
            }),
            ("SetFont", { arguments in
                let panel = try requiredTextPanel(arguments, "SetFont")
                panel.fontName = try requiredLuaString(arguments, 1, "SetFont")
                return []
            }),
            ("GetFont", { arguments in
                let panel = try requiredTextPanel(arguments, "GetFont")
                return [.string(panel.fontName)]
            }),
            ("SetTextInset", { arguments in
                let panel = try requiredTextPanel(arguments, "SetTextInset")
                guard panel.engineClassName == "Label" ||
                        panel.engineClassName == "TextEntry" else {
                    throw unsupportedPanelMethod(panel, "SetTextInset")
                }
                let x = try requiredCoercibleInteger(
                    arguments,
                    1,
                    "SetTextInset"
                )
                let y = try requiredCoercibleInteger(
                    arguments,
                    2,
                    "SetTextInset"
                )
                panel.textInsetX = x
                panel.textInsetY = y
                // Valve Label::SetTextInset updates TextImage draw width but
                // does not invalidate Label layout. Our content measurement
                // reads these live insets, so no cached draw width is needed.
                // Invalidating here requeues DTab from its own PerformLayout
                // forever because ApplySchemeSettings sets the insets again.
                if panel.engineClassName != "Label" {
                    try registry.invalidateLayout(identifier: panel.identifier, layoutNow: false)
                }
                return []
            }),
            ("GetTextInset", { arguments in
                let panel = try requiredLabel(arguments, "GetTextInset")
                return [
                    .number(Double(panel.textInsetX)),
                    .number(Double(panel.textInsetY))
                ]
            }),
            ("GetContentSize", { arguments in
                let panel = try requiredLabel(arguments, "GetContentSize")
                let measurement = try registry.labelContentSize(panel)
                return [
                    .number(Double(measurement.width)),
                    .number(Double(measurement.height))
                ]
            }),
            ("GetTextSize", { arguments in
                let panel = try requiredLabel(arguments, "GetTextSize")
                let measurement = try registry.labelTextSize(panel)
                return [
                    .number(Double(measurement.width)),
                    .number(Double(measurement.height))
                ]
            }),
            ("SizeToContents", { arguments in
                let panel = try requiredPanel(arguments, "SizeToContents")
                if panel.engineClassName == "Label" {
                    let measurement = try registry.withPanelState { try registry.labelContentSize(panel) }
                    try registry.setPanelSize(
                        panel,
                        width: Double(measurement.width),
                        height: Double(measurement.height)
                    )
                } else {
                    // The native base Panel implementation sizes generic
                    // controls from their direct child extent. Scripted
                    // controls such as DNumSlider rely on this path, while
                    // Label-derived controls retain measured-text semantics.
                    let measurement = registry.childrenSize(of: panel.identifier)
                    try registry.setPanelSize(
                        panel,
                        width: measurement.width,
                        height: measurement.height
                    )
                }
                return []
            }),
            ("SizeToContentsX", { arguments in
                let panel = try requiredLabel(arguments, "SizeToContentsX")
                let additionalWidth = try optionalCoercibleNumber(
                    arguments,
                    1,
                    0,
                    "SizeToContentsX"
                )
                let measurement = try registry.labelContentSize(panel)
                panel.width = floor(Double(measurement.width) + additionalWidth)
                try registry.invalidateLayout(identifier: panel.identifier, layoutNow: false)
                return []
            }),
            ("SizeToContentsY", { arguments in
                let panel = try requiredLabel(arguments, "SizeToContentsY")
                let additionalHeight = try optionalCoercibleNumber(
                    arguments,
                    1,
                    0,
                    "SizeToContentsY"
                )
                let measurement = try registry.labelContentSize(panel)
                panel.height = floor(Double(measurement.height) + additionalHeight)
                try registry.invalidateLayout(identifier: panel.identifier, layoutNow: false)
                return []
            }),
            ("SetWrap", { arguments in
                let panel = try requiredLabel(arguments, "SetWrap")
                panel.wrapsText = try requiredBoolean(arguments, 1, "SetWrap")
                try registry.invalidateLayout(identifier: panel.identifier, layoutNow: false)
                return []
            }),
            ("SetFGColor", { arguments in
                let panel = try requiredTextPanel(arguments, "SetFGColor")
                panel.foregroundColor = try requiredPanelColor(
                    arguments,
                    state: state,
                    function: "SetFGColor"
                )
                return []
            }),
            ("GetFGColor", { arguments in
                let panel = try requiredTextPanel(arguments, "GetFGColor")
                guard let color = panel.foregroundColor else {
                    throw LuaError.runtime(
                        "Panel:GetFGColor has no logical scheme color before ApplySchemeSettings"
                    )
                }
                return [try makeColorValue(color, state: state)]
            }),
            ("SetContentAlignment", { arguments in
                let panel = try requiredLabel(arguments, "SetContentAlignment")
                let alignment = try requiredInteger(arguments, 1, "SetContentAlignment")
                guard (1...9).contains(alignment) else {
                    throw LuaError.runtime(
                        "bad argument #1 to 'SetContentAlignment' (alignment 1 through 9 expected)"
                    )
                }
                panel.contentAlignment = alignment
                try registry.invalidateLayout(identifier: panel.identifier, layoutNow: false)
                return []
            }),
            ("GetContentAlignment", { arguments in
                let panel = try requiredLabel(arguments, "GetContentAlignment")
                return [.number(Double(panel.contentAlignment))]
            }),
            ("SetImage", { arguments in
                let panel = try requiredPanel(arguments, "SetImage")
                panel.imageName = try requiredLuaString(arguments, 1, "SetImage")
                return []
            }),
            ("GetImage", { arguments in
                let panel = try requiredPanel(arguments, "GetImage")
                return [panel.imageName.map(LuaValue.string) ?? .nilValue]
            }),
            ("SetModel", { arguments in
                let panel = try requiredModelImage(arguments, "SetModel")
                let modelPath = try requiredLuaString(arguments, 1, "SetModel")
                let skin: Int
                if arguments.indices.contains(2), !isNil(arguments[2]) {
                    skin = try requiredInteger(arguments, 2, "SetModel")
                } else {
                    skin = 0
                }
                let bodyGroups: LuaString?
                if arguments.indices.contains(3), !isNil(arguments[3]) {
                    bodyGroups = try requiredLuaString(arguments, 3, "SetModel")
                } else {
                    bodyGroups = nil
                }
                panel.modelImagePath = modelPath
                panel.modelImageSkin = skin
                panel.modelImageBodyGroups = bodyGroups
                panel.modelImageSpawnIconName = nil
                panel.modelImagePreviewChecked = false
                panel.modelImagePreview = .unavailable
                return []
            }),
            ("SetSpawnIcon", { arguments in
                let panel = try requiredModelImage(arguments, "SetSpawnIcon")
                panel.modelImageSpawnIconName = try requiredLuaString(
                    arguments,
                    1,
                    "SetSpawnIcon"
                )
                panel.modelImagePreviewChecked = false
                panel.modelImagePreview = .unavailable
                return []
            }),
            ("SetVisible", { arguments in
                let panel = try requiredPanel(arguments, "SetVisible")
                // Native VGUI uses Lua truth-value conversion. Stock
                // dtree_node.lua passes nil when both expander predicates are
                // false, which lua_toboolean correctly treats as false.
                panel.isVisible = luaTruthValue(arguments, 1)
                return []
            }),
            ("IsVisible", { arguments in
                [.boolean(try requiredPanel(arguments, "IsVisible").isVisible)]
            }),
            ("SetEnabled", { arguments in
                let panel = try requiredPanel(arguments, "SetEnabled")
                panel.isEnabled = try requiredBoolean(arguments, 1, "SetEnabled")
                return []
            }),
            ("IsEnabled", { arguments in
                [.boolean(try requiredPanel(arguments, "IsEnabled").isEnabled)]
            }),
            ("SetAlpha", { arguments in
                let panel = try requiredPanel(arguments, "SetAlpha")
                let alpha = try requiredNumber(arguments, 1, "SetAlpha")
                panel.alpha = min(255, max(0, alpha.rounded(.towardZero)))
                return []
            }),
            ("GetAlpha", { arguments in
                [.number(try requiredPanel(arguments, "GetAlpha").alpha)]
            }),
            ("SetMouseInputEnabled", { arguments in
                let panel = try requiredPanel(arguments, "SetMouseInputEnabled")
                panel.mouseInputEnabled = try requiredBoolean(
                    arguments,
                    1,
                    "SetMouseInputEnabled"
                )
                return []
            }),
            ("IsMouseInputEnabled", { arguments in
                [.boolean(try requiredPanel(arguments, "IsMouseInputEnabled").mouseInputEnabled)]
            }),
            ("SetWorldClicker", { arguments in
                let panel = try requiredPanel(arguments, "SetWorldClicker")
                panel.isWorldClicker = try requiredBoolean(arguments, 1, "SetWorldClicker")
                return []
            }),
            ("IsWorldClicker", { arguments in
                [.boolean(try requiredPanel(arguments, "IsWorldClicker").isWorldClicker)]
            }),
            ("MouseCapture", { arguments in
                let panel = try requiredPanel(arguments, "MouseCapture")
                registry.setMouseCapture(
                    identifier: panel.identifier,
                    captured: try requiredBoolean(arguments, 1, "MouseCapture")
                )
                return []
            }),
            ("SetFocusTopLevel", { arguments in
                let panel = try requiredPanel(arguments, "SetFocusTopLevel")
                panel.isFocusTopLevel = try requiredBoolean(
                    arguments,
                    1,
                    "SetFocusTopLevel"
                )
                return []
            }),
            ("GetDockPadding", { arguments in
                let padding = try requiredPanel(
                    arguments,
                    "GetDockPadding"
                ).dockPadding
                return [
                    .number(padding.left),
                    .number(padding.top),
                    .number(padding.right),
                    .number(padding.bottom),
                ]
            }),
            ("SetKeyboardInputEnabled", { arguments in
                let panel = try requiredPanel(arguments, "SetKeyboardInputEnabled")
                registry.setKeyboardInputEnabled(
                    identifier: panel.identifier,
                    enabled: try requiredBoolean(arguments, 1, "SetKeyboardInputEnabled")
                )
                return []
            }),
            ("SetKeyBoardInputEnabled", { arguments in
                let panel = try requiredPanel(arguments, "SetKeyBoardInputEnabled")
                registry.setKeyboardInputEnabled(
                    identifier: panel.identifier,
                    enabled: try requiredBoolean(arguments, 1, "SetKeyBoardInputEnabled")
                )
                return []
            }),
            ("IsKeyboardInputEnabled", { arguments in
                [.boolean(try requiredPanel(arguments, "IsKeyboardInputEnabled").keyboardInputEnabled)]
            }),
            ("SetCursor", { arguments in
                let panel = try requiredPanel(arguments, "SetCursor")
                panel.cursorName = normalizedCursorName(
                    try requiredString(arguments, 1, "SetCursor")
                )
                return []
            }),
            ("SetDrawOnTop", { arguments in
                let panel = try requiredPanel(arguments, "SetDrawOnTop")
                registry.setDrawOnTop(
                    identifier: panel.identifier,
                    enabled: try optionalBoolean(arguments, 1, false, "SetDrawOnTop")
                )
                return []
            }),
            ("RequestFocus", { arguments in
                let panel = try requiredPanel(arguments, "RequestFocus")
                registry.focus(identifier: panel.identifier)
                return []
            }),
            ("HasFocus", { arguments in
                let panel = try requiredPanel(arguments, "HasFocus")
                return [.boolean(registry.isFocused(identifier: panel.identifier))]
            }),
            ("HasHierarchicalFocus", { arguments in
                let panel = try requiredPanel(arguments, "HasHierarchicalFocus")
                if registry.isFocused(identifier: panel.identifier) {
                    return [.boolean(true)]
                }
                guard let focusedValue = registry.keyboardFocusPanel(),
                      let focused = panelDescriptor(from: focusedValue) else {
                    return [.boolean(false)]
                }
                return [.boolean(registry.hasParent(
                    identifier: focused.identifier,
                    ancestorIdentifier: panel.identifier
                ))]
            }),
            ("MakePopup", { arguments in
                let panel = try requiredPanel(arguments, "MakePopup")
                registry.makePopup(identifier: panel.identifier)
                return []
            }),
            ("IsPopup", { arguments in
                [.boolean(try requiredPanel(arguments, "IsPopup").isPopup)]
            }),
            ("IsModal", { arguments in
                [.boolean(registry.activeModalPanel() == (try requiredPanel(arguments, "IsModal").identifier))]
            }),
            ("DoModal", { arguments in
                registry.makeModal(identifier: try requiredPanel(arguments, "DoModal").identifier)
                return []
            }),
            ("MoveToBack", { arguments in
                let panel = try requiredPanel(arguments, "MoveToBack")
                registry.moveToStackEdge(identifier: panel.identifier, front: false)
                return []
            }),
            ("MoveToFront", { arguments in
                let panel = try requiredPanel(arguments, "MoveToFront")
                registry.moveToStackEdge(identifier: panel.identifier, front: true)
                return []
            }),
            ("SetPaintBackgroundEnabled", { arguments in
                let panel = try requiredPanel(arguments, "SetPaintBackgroundEnabled")
                panel.paintBackgroundEnabled = try requiredBoolean(
                    arguments,
                    1,
                    "SetPaintBackgroundEnabled"
                )
                return []
            }),
            ("SetPaintBorderEnabled", { arguments in
                let panel = try requiredPanel(arguments, "SetPaintBorderEnabled")
                panel.paintBorderEnabled = try requiredBoolean(
                    arguments,
                    1,
                    "SetPaintBorderEnabled"
                )
                return []
            }),
            ("SetZPos", { arguments in
                let panel = try requiredPanel(arguments, "SetZPos")
                panel.zPosition = try requiredNumber(arguments, 1, "SetZPos").rounded(.towardZero)
                return []
            }),
            ("GetZPos", { arguments in
                [.number(try requiredPanel(arguments, "GetZPos").zPosition)]
            }),
            ("Prepare", { arguments in
                let panel = try requiredPanel(arguments, "Prepare")
                try registry.prepare(panel)
                return []
            }),
            ("IsMarkedForDeletion", { arguments in
                let panel = try requiredPanel(
                    arguments,
                    "IsMarkedForDeletion",
                    requireValid: false
                )
                return [.boolean(panel.isMarkedForDeletion)]
            }),
            ("Remove", { arguments in
                let panel = try requiredPanel(arguments, "Remove", requireValid: false)
                registry.markForDeletion(identifier: panel.identifier)
                return []
            })
        ]
        // Operations that can run Lua use their own short critical sections.
        // All other native panel accessors share the snapshot lock, including
        // composite setters for text, geometry and model-image state.
        let dispatching: Set<String> = [
            "OpenURL", "SetHTML", "SetParent", "SetSize", "SetWide", "SetTall",
            "SizeToChildren", "SizeToContents", "InvalidateLayout", "Prepare"
        ]
        for (name, body) in methods {
            let operation: LuaNativeFunction
            if dispatching.contains(name) {
                operation = body
            } else {
                operation = { arguments in try registry.withPanelState { try body(arguments) } }
            }
            try set(
                nativeFunction(name: "Panel:\(name)", registry: registry, operation),
                name,
                panelMetatable,
                state
            )
        }
    }
}

private let validCursorNames: Set<String> = [
    "arrow", "beam", "hourglass", "waitarrow", "crosshair", "up",
    "sizenwse", "sizenesw", "sizewe", "sizens", "sizeall", "no",
    "hand", "blank"
]

private func normalizedCursorName(_ name: String) -> String {
    validCursorNames.contains(name) ? name : "none"
}

private func isLikelyVGUIMethodName(_ name: LuaString) -> Bool {
    guard let first = name.utf8.first, first >= 65, first <= 90 else { return false }
    return name.utf8.dropFirst().allSatisfy { byte in
        (byte >= 65 && byte <= 90) ||
            (byte >= 97 && byte <= 122) ||
            (byte >= 48 && byte <= 57) ||
            byte == 95
    }
}

private func nativeFunction(
    name: String,
    registry: GMLuaVGUIRegistry,
    _ body: @escaping LuaNativeFunction
) -> LuaValue {
    .nativeFunction(
        LuaNativeFunctionBox(
            body,
            debugName: name,
            gcReferences: { [weak registry] in registry?.references ?? [] }
        )
    )
}

private func panelDescriptor(from value: LuaValue) -> GMLuaPanelValue? {
    GMLuaTypeSystem.typedObject(from: value)?.payload as? GMLuaPanelValue
}

private func requiredPanel(
    _ arguments: [LuaValue],
    _ method: String,
    requireValid: Bool = true
) throws -> GMLuaPanelValue {
    guard let first = arguments.first,
          let descriptor = panelDescriptor(from: first),
          !requireValid || GMLuaTypeSystem.typedObject(from: first)?.isValid == true else {
        throw LuaError.runtime("bad self for Panel:\(method)")
    }
    return descriptor
}

private func isTextEngineClass(_ className: String) -> Bool {
    className == "Label" || className == "TextEntry" || className == "RichText"
}

private func unsupportedPanelMethod(_ panel: GMLuaPanelValue, _ method: String) -> LuaError {
    LuaError.runtime(
        "Panel:\(method) is not implemented by engine class '\(panel.engineClassName)'"
    )
}

private func requiredTextPanel(
    _ arguments: [LuaValue],
    _ method: String
) throws -> GMLuaPanelValue {
    let panel = try requiredPanel(arguments, method)
    guard isTextEngineClass(panel.engineClassName) else {
        throw unsupportedPanelMethod(panel, method)
    }
    return panel
}

private func requiredHTMLPanel(
    _ arguments: [LuaValue],
    _ method: String
) throws -> GMLuaPanelValue {
    let panel = try requiredPanel(arguments, method)
    guard panel.engineClassName == "HTML" else {
        throw unsupportedPanelMethod(panel, method)
    }
    return panel
}

private func requiredModelImage(
    _ arguments: [LuaValue],
    _ method: String
) throws -> GMLuaPanelValue {
    let panel = try requiredPanel(arguments, method)
    guard panel.engineClassName == "ModelImage" else {
        throw unsupportedPanelMethod(panel, method)
    }
    return panel
}

private func requiredLabel(
    _ arguments: [LuaValue],
    _ method: String
) throws -> GMLuaPanelValue {
    let panel = try requiredPanel(arguments, method)
    guard panel.engineClassName == "Label" else {
        throw unsupportedPanelMethod(panel, method)
    }
    return panel
}

private func requiredTextEntry(
    _ arguments: [LuaValue],
    _ method: String
) throws -> GMLuaPanelValue {
    let panel = try requiredPanel(arguments, method)
    guard panel.engineClassName == "TextEntry" else {
        throw unsupportedPanelMethod(panel, method)
    }
    return panel
}

private func requiredLuaString(
    _ arguments: [LuaValue],
    _ index: Int,
    _ function: String
) throws -> LuaString {
    guard arguments.indices.contains(index), case let .string(value) = arguments[index] else {
        throw LuaError.runtime(
            "bad argument #\(index + 1) to '\(function)' (string expected)"
        )
    }
    return value
}

private func requiredPanelColor(
    _ arguments: [LuaValue],
    state: LuaState,
    function: String
) throws -> GMLuaPanelColorSnapshot {
    if arguments.indices.contains(1), case let .table(table) = arguments[1] {
        func component(_ name: String) throws -> Double {
            let value = try state.rawTableValue(for: .string(LuaString(name)), in: table)
            guard case let .number(number) = value, number.isFinite else {
                throw LuaError.runtime(
                    "bad argument #1 to '\(function)' (Color table with finite \(name) expected)"
                )
            }
            return number
        }
        return try GMLuaPanelColorSnapshot(
            red: component("r"),
            green: component("g"),
            blue: component("b"),
            alpha: component("a")
        )
    }

    return GMLuaPanelColorSnapshot(
        red: try requiredNumber(arguments, 1, function),
        green: try requiredNumber(arguments, 2, function),
        blue: try requiredNumber(arguments, 3, function),
        alpha: try requiredNumber(arguments, 4, function)
    )
}

private func requiredPanelColorTable(
    _ arguments: [LuaValue],
    index: Int,
    state: LuaState,
    function: String
) throws -> GMLuaPanelColorSnapshot {
    guard arguments.indices.contains(index), case let .table(table) = arguments[index] else {
        throw LuaError.runtime(
            "bad argument #\(index) to '\(function)' (Color table expected)"
        )
    }

    func component(_ name: String) throws -> Double {
        let value = try state.rawTableValue(for: .string(LuaString(name)), in: table)
        guard case let .number(number) = value, number.isFinite else {
            throw LuaError.runtime(
                "bad argument #\(index) to '\(function)' " +
                    "(Color table with finite \(name) expected)"
            )
        }
        return number
    }

    return try GMLuaPanelColorSnapshot(
        red: component("r"),
        green: component("g"),
        blue: component("b"),
        alpha: component("a")
    )
}

private func makeColorValue(
    _ color: GMLuaPanelColorSnapshot,
    state: LuaState
) throws -> LuaValue {
    let arguments: [LuaValue] = [
        .number(color.red), .number(color.green),
        .number(color.blue), .number(color.alpha)
    ]
    let constructor = state.getGlobal("Color")
    if case .luaFunction = constructor {
        if let value = try state.call(constructor, arguments: arguments).first, !isNil(value) {
            return value
        }
    } else if case .nativeFunction = constructor,
              let value = try state.call(constructor, arguments: arguments).first,
              !isNil(value) {
        return value
    }

    let table = LuaTable()
    try state.setRawTableValue(.number(color.red), for: .string("r"), in: table)
    try state.setRawTableValue(.number(color.green), for: .string("g"), in: table)
    try state.setRawTableValue(.number(color.blue), for: .string("b"), in: table)
    try state.setRawTableValue(.number(color.alpha), for: .string("a"), in: table)
    return .table(table)
}

private func requiredString(
    _ arguments: [LuaValue],
    _ index: Int,
    _ function: String
) throws -> String {
    try requiredLuaString(arguments, index, function).utf8String
}

private func optionalString(
    _ arguments: [LuaValue],
    _ index: Int,
    _ fallback: String,
    _ function: String
) throws -> String {
    guard arguments.indices.contains(index), !isNil(arguments[index]) else { return fallback }
    return try requiredString(arguments, index, function)
}

private func requiredNumber(
    _ arguments: [LuaValue],
    _ index: Int,
    _ function: String
) throws -> Double {
    guard arguments.indices.contains(index), case let .number(value) = arguments[index],
          value.isFinite else {
        throw LuaError.runtime(
            "bad argument #\(index) to '\(function)' (finite number expected)"
        )
    }
    return value
}

private func requiredInteger(
    _ arguments: [LuaValue],
    _ index: Int,
    _ function: String
) throws -> Int {
    let value = try requiredNumber(arguments, index, function)
    let integral = value.rounded(.towardZero)
    guard integral == value, integral >= Double(Int.min), integral < Double(Int.max) else {
        throw LuaError.runtime("bad argument #\(index) to '\(function)' (integer expected)")
    }
    return Int(integral)
}

private func requiredCoercibleInteger(
    _ arguments: [LuaValue],
    _ index: Int,
    _ function: String
) throws -> Int {
    guard arguments.indices.contains(index) else {
        throw LuaError.runtime(
            "bad argument #\(index) to '\(function)' (number expected)"
        )
    }
    let number: Double?
    switch arguments[index] {
    case let .number(value):
        number = value
    case let .string(value):
        number = Double(
            value.utf8String.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    default:
        number = nil
    }
    guard let number, number.isFinite else {
        throw LuaError.runtime(
            "bad argument #\(index) to '\(function)' (number expected)"
        )
    }
    let integral = number.rounded(.towardZero)
    guard integral >= Double(Int.min), integral < Double(Int.max) else {
        throw LuaError.runtime(
            "bad argument #\(index) to '\(function)' (integer range expected)"
        )
    }
    return Int(integral)
}

private func optionalCoercibleNumber(
    _ arguments: [LuaValue],
    _ index: Int,
    _ fallback: Double,
    _ function: String
) throws -> Double {
    guard arguments.indices.contains(index), !isNil(arguments[index]) else { return fallback }
    let number: Double?
    switch arguments[index] {
    case let .number(value):
        number = value
    case let .string(value):
        number = Double(value.utf8String.trimmingCharacters(in: .whitespacesAndNewlines))
    default:
        number = nil
    }
    guard let number, number.isFinite else {
        throw LuaError.runtime(
            "bad argument #\(index) to '\(function)' (number expected)"
        )
    }
    return number
}

private func requiredBoolean(
    _ arguments: [LuaValue],
    _ index: Int,
    _ function: String
) throws -> Bool {
    guard arguments.indices.contains(index), case let .boolean(value) = arguments[index] else {
        throw LuaError.runtime("bad argument #\(index) to '\(function)' (boolean expected)")
    }
    return value
}

private func luaTruthValue(_ arguments: [LuaValue], _ index: Int) -> Bool {
    guard arguments.indices.contains(index) else { return false }
    switch arguments[index] {
    case .nilValue:
        return false
    case let .boolean(value):
        return value
    default:
        return true
    }
}

private func optionalBoolean(
    _ arguments: [LuaValue],
    _ index: Int,
    _ fallback: Bool,
    _ function: String
) throws -> Bool {
    guard arguments.indices.contains(index), !isNil(arguments[index]) else { return fallback }
    return try requiredBoolean(arguments, index, function)
}

/// Byte boundaries for the decoded UTF-8 character offsets exposed by
/// TextEntry caret APIs. Invalid bytes remain one addressable unit so a Lua
/// string is never normalized or discarded merely because host text is
/// inserted into it.
private func utf8CharacterBoundaries(in bytes: [UInt8]) -> [Int] {
    var result = [0]
    var index = 0
    while index < bytes.count {
        func hasByte(_ offset: Int, in allowed: ClosedRange<UInt8>) -> Bool {
            let candidate = index + offset
            return bytes.indices.contains(candidate) && allowed.contains(bytes[candidate])
        }
        func isContinuation(_ offset: Int) -> Bool {
            hasByte(offset, in: 0x80...0xBF)
        }

        let length: Int
        switch bytes[index] {
        case 0x00...0x7F:
            length = 1
        case 0xC2...0xDF where isContinuation(1):
            length = 2
        case 0xE0 where hasByte(1, in: 0xA0...0xBF) && isContinuation(2):
            length = 3
        case 0xE1...0xEC where isContinuation(1) && isContinuation(2):
            length = 3
        case 0xEE...0xEF where isContinuation(1) && isContinuation(2):
            length = 3
        case 0xED where hasByte(1, in: 0x80...0x9F) && isContinuation(2):
            length = 3
        case 0xF0 where hasByte(1, in: 0x90...0xBF) &&
                isContinuation(2) && isContinuation(3):
            length = 4
        case 0xF1...0xF3 where
                isContinuation(1) && isContinuation(2) && isContinuation(3):
            length = 4
        case 0xF4 where hasByte(1, in: 0x80...0x8F) &&
                isContinuation(2) && isContinuation(3):
            length = 4
        default:
            length = 1
        }
        index += length
        result.append(index)
    }
    return result
}

private func utf8CharacterCount(in bytes: [UInt8]) -> Int {
    utf8CharacterBoundaries(in: bytes).count - 1
}

private func set(
    _ value: LuaValue,
    _ name: String,
    _ table: LuaTable,
    _ state: LuaState
) throws {
    try state.setRawTableValue(value, for: .string(LuaString(name)), in: table)
}

private func isNil(_ value: LuaValue) -> Bool {
    if case .nilValue = value { return true }
    return false
}
