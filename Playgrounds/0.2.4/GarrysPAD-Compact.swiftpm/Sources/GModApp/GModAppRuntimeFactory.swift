import Foundation
import GModEngine
import GModGameAssets
import GModGameSession
import GModLua
import GModMetal

struct GModMapPakMountToken: Sendable, Equatable {
    fileprivate let generation: UInt64
}

private final class GModMountedContentSource: @unchecked Sendable {
    private struct MapPakMount {
        let token: GModMapPakMountToken
        let fileSystem: SourceBSPPakFileSystem
        let studio: GModInstalledStudioReader?
    }

    private let lock = NSLock()
    private var source: GModContentPackAssetSource?
    private var mapPakMount: MapPakMount?
    private var contentEpochStorage: UInt64 = 0

    func mount(_ replacement: GModContentPackAssetSource) {
        lock.lock()
        source = replacement
        advanceContentEpochLocked()
        lock.unlock()
    }

    func unmount() {
        lock.lock()
        if source != nil {
            source = nil
            advanceContentEpochLocked()
        }
        lock.unlock()
    }

    func mountMapPak(
        _ replacement: SourceBSPPakFileSystem, studio: GModInstalledStudioReader? = nil
    ) -> GModMapPakMountToken {
        lock.lock()
        let token = GModMapPakMountToken(
            generation: advanceContentEpochLocked()
        )
        mapPakMount = MapPakMount(token: token, fileSystem: replacement, studio: studio)
        lock.unlock()
        return token
    }

    @discardableResult
    func unmountMapPak(owner token: GModMapPakMountToken) -> Bool {
        lock.lock()
        guard mapPakMount?.token == token else {
            lock.unlock()
            return false
        }
        mapPakMount = nil
        advanceContentEpochLocked()
        lock.unlock()
        return true
    }

    func contentEpoch() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return contentEpochStorage
    }

    func data(
        for logicalPath: String,
        maximumByteCount: UInt64 = 64 * 1_024 * 1_024
    ) throws -> Data? {
        lock.lock()
        let current = source
        let currentMapPak = mapPakMount?.fileSystem
        let studio = mapPakMount?.studio
        lock.unlock()
        if let mapData = try currentMapPak?.data(
            for: logicalPath,
            maximumByteCount: maximumByteCount,
            maximumCompressedByteCount: maximumByteCount
        ) {
            return mapData
        }
        if let studio, logicalPath.lowercased().hasPrefix("materials/"),
           case let .data(data) = studio.read(path: logicalPath, pathID: "GAME",
                                               maximumBytes: Int(clamping: maximumByteCount)) {
            return data
        }
        return try current?.data(
            for: logicalPath,
            maximumByteCount: maximumByteCount
        )
    }

    func mountedBase() -> GModContentPackAssetSource? {
        lock.lock()
        defer { lock.unlock() }
        return source
    }

    @discardableResult
    private func advanceContentEpochLocked() -> UInt64 {
        precondition(
            contentEpochStorage < UInt64.max,
            "process content mount epoch exhausted"
        )
        contentEpochStorage += 1
        return contentEpochStorage
    }
}

/// Production construction seam shared by the server console runtime and the
/// retained client surface runtime. Keeping one measurer here prevents the App
/// layer from registering fonts yet accidentally leaving CLIENT on logical
/// estimates.
public final class GModAppRuntimeFactory: @unchecked Sendable {
    public let fontRegistrationReport: GModBundledFontRegistrationReport?
    public let surfaceTextureResolver: GModMetalSurfaceSourceMaterialResolver
    public let surfaceTextRasterizer: GModMetalCoreTextRasterizer

    private let textMeasurer: any GMLuaTextMeasurer

    private static let processMountedContentSource = GModMountedContentSource()

    // VMT/VTF/PNG decoding and CoreText glyph creation are relatively expensive. The
    // concrete resolvers are thread-safe and deliberately shared at process
    // scope so recreating a SwiftUI model does not discard immutable results.
    private static let processSurfaceTextureResolver =
        GModMetalSurfaceSourceMaterialResolver(
            contentEpochProvider: {
                processMountedContentSource.contentEpoch()
            },
            preferDX80Studio: GModInstalledStudioReader.usesDX80Studio,
            loader: { logicalPath in
                if let mounted = try processMountedContentSource.data(
                    for: logicalPath
                ) {
                    return mounted
                }
                do {
                    return try GModGameAssets.clientContentData(
                        for: logicalPath
                    )
                } catch let error as GModGameAssetError {
                    switch error {
                    case .missingResource:
                        return nil
                    case .invalidManifest, .invalidContentPath:
                        throw error
                    }
                }
            }
        )

    /// Resolves a bounded generic asset through the exact active content-pack
    /// mount used by Metal: loose ZIP files first, then nested VPKs, then the
    /// audited package fallback. The active source changes transactionally
    /// only after ContentModel validates a replacement ZIP.
    func mountedContentData(
        for logicalPath: String,
        maximumByteCount: UInt64
    ) throws -> Data? {
        if let mounted = try Self.processMountedContentSource.data(
            for: logicalPath,
            maximumByteCount: maximumByteCount
        ) {
            return mounted
        }
        do {
            let bundled = try GModGameAssets.clientContentData(
                for: logicalPath
            )
            return UInt64(bundled.count) <= maximumByteCount
                ? bundled
                : nil
        } catch let error as GModGameAssetError {
            switch error {
            case .missingResource:
                return nil
            case .invalidManifest, .invalidContentPath:
                throw error
            }
        }
    }

    private static let processSurfaceTextRasterizer =
        GModMetalCoreTextRasterizer(
            fontNameResolver: { requestedName, weight, italic in
                GModBundledFontRegistry.shared.resolvedPostScriptName(
                    requestedName: requestedName,
                    weight: weight,
                    italic: italic
                )
            }
        )

    public convenience init() {
        let measurer = GModCoreTextMeasurer()
        self.init(
            textMeasurer: measurer,
            fontRegistrationReport: measurer.registrationReport
        )
    }

    public init(
        textMeasurer: any GMLuaTextMeasurer,
        fontRegistrationReport: GModBundledFontRegistrationReport? = nil
    ) {
        self.textMeasurer = textMeasurer
        self.fontRegistrationReport = fontRegistrationReport
        surfaceTextureResolver = Self.processSurfaceTextureResolver
        surfaceTextRasterizer = Self.processSurfaceTextRasterizer
    }

    public func makeRuntime(
        realm: GMLuaRealm,
        logger: @escaping (String) -> Void,
        bootstrapMode: GMLuaBootstrapMode = .strict,
        initialViewport: GMLuaViewportSize = .logicalDesktopDefault
    ) -> GMLuaRuntime {
        GMLuaRuntime(
            realm: realm,
            logger: { message in
                Swift.print("[GarrysPAD] \(message)")
                logger(message)
            },
            bootstrapMode: bootstrapMode,
            initialViewport: initialViewport,
            textMeasurer: textMeasurer
        )
    }

    /// Builds the trusted MENU utility realm with the same CoreText
    /// measurement boundary used by gameplay VGUI. The original Home DHTML is
    /// hosted separately; Settings, Problems, and Console therefore avoid
    /// falling back to logical glyph estimates.
    public func makeMenuSession(
        fileSystem: any LuaVirtualFileSystem & Sendable,
        engineConVarCatalog: GMLuaEngineConVarCatalog? = nil,
        initialViewport: GMLuaViewportSize = .logicalDesktopDefault,
        languageConfiguration: GMLuaLanguageConfiguration = .empty,
        permissionsHost: GMLuaPermissionsHost? = nil,
        permissionSessionTransport: GMLuaPermissionSessionTransport? = nil,
        logger: @escaping (String) -> Void
    ) -> GMLuaMenuSession {
        GMLuaMenuSession(
            fileSystem: fileSystem,
            engineConVarCatalog: engineConVarCatalog,
            initialViewport: initialViewport,
            textMeasurer: textMeasurer,
            languageConfiguration: languageConfiguration,
            permissionsHost: permissionsHost,
            permissionSessionTransport: permissionSessionTransport,
            logger: { message in
                // MENU's UI sink intentionally retains only selected errors.
                // stdout must receive ordinary print/Msg and errors as well.
                Swift.print("[GarrysPAD][MENU] \(message)")
                logger(message)
            }
        )
    }

    @discardableResult
    public func mountContentPack(
        _ pack: GarrysPADContentPack
    ) throws -> GModContentPackAssetSource {
        let source = try prepareContentPack(pack)
        activateContentPack(source)
        return source
    }

    func prepareContentPack(
        _ pack: GarrysPADContentPack
    ) throws -> GModContentPackAssetSource {
        try GModContentPackAssetSource(pack: pack)
    }

    func activateContentPack(_ source: GModContentPackAssetSource) {
        Self.processMountedContentSource.mount(source)
        clearContentCaches()
    }

    func unmountContentPack() {
        Self.processMountedContentSource.unmount()
        clearContentCaches()
    }

    /// Installs the active BSP's immutable map-local GAME layer ahead of loose
    /// game content, matching Source's `LUMP_PAKFILE` search priority. The
    /// session owns parsing and validation; the App reuses that exact index.
    @discardableResult
    func mountMapPak(
        _ mapPakFileSystem: SourceBSPPakFileSystem, studio: GModInstalledStudioReader? = nil
    ) -> GModMapPakMountToken {
        let token = Self.processMountedContentSource.mountMapPak(
            mapPakFileSystem, studio: studio
        )
        clearContentCaches()
        return token
    }

    @discardableResult
    func unmountMapPak(_ token: GModMapPakMountToken) -> Bool {
        let unmounted = Self.processMountedContentSource.unmountMapPak(
            owner: token
        )
        if unmounted {
            clearContentCaches()
        }
        return unmounted
    }

    func clearContentCaches() {
        Self.processSurfaceTextureResolver.removeAllCachedTextures()
        Self.processSurfaceTextRasterizer.removeAllCachedGlyphs()
        NotificationCenter.default.post(
            name: GModMenuAudioSettingsStore.clearContentCachesNotification,
            object: nil
        )
    }

    func cacheDiagnostics() -> (textures: Int, textureBytes: Int, glyphs: Int,
        glyphBytes: Int) {
        (
            Self.processSurfaceTextureResolver.cachedEntryCount,
            Self.processSurfaceTextureResolver.cachedTextureByteCount,
            Self.processSurfaceTextRasterizer.cachedGlyphCount,
            Self.processSurfaceTextRasterizer.cachedGlyphByteCount
        )
    }

    func mountedContentPack() -> GModContentPackAssetSource? {
        Self.processMountedContentSource.mountedBase()
    }

    func mountedContentPackURLForTesting() -> URL? {
        mountedContentPack()?.pack.archiveURL
    }

    public func makePlayableSession(
        configuration: GModPlayableSessionConfiguration = .init(),
        logger: @escaping @Sendable (_ realm: GMLuaRealm, _ message: String) -> Void
    ) throws -> GModPlayableSession {
        try GModPlayableSession(
            configuration: configuration,
            textMeasurer: textMeasurer,
            logger: logger
        )
    }

    public func makePlayableSessionLane() -> GModPlayableSessionLane {
        GModPlayableSessionLane(textMeasurer: textMeasurer)
    }
}
