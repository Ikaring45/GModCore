import Foundation
import XCTest
import GModEngine
import GModGameAssets
import GModLua
@testable import GModGameSession

final class GModContentPackGameFileSystemTests: XCTestCase {
    private func localAddonZIP() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("local_987.ZIP")
    }

    func testLocalZIPMountsWithoutExtractingOrReadingSiblings() throws {
        let url = try localAddonZIP()
        let folder = url.deletingLastPathComponent()
        let files = [
            "addon.json": Data(#"{"title":"Model pack"}"#.utf8),
            "Models/Crate.MDL": Data("model".utf8),
            "materials/box.vmt": Data("texture".utf8),
            "lua/bin/fake.lua": Data("skip".utf8),
            "materials/executable.DLL": Data("skip".utf8),
            "other/private.lua": Data("skip".utf8)
        ]
        try makeStoredZIP(files).write(to: url)
        try makeStoredZIP(["sound/beep.wav": Data([1,2])]).write(to: folder.appendingPathComponent("beep.zip"))
        try Data([1]).write(to: folder.appendingPathComponent("broken.zip"))
        XCTAssertTrue(GMLuaAddonMounts.isArchiveName(url.lastPathComponent))
        let mounts = try GModWorkshopImport.mountAddons(selectedURL: url)
        XCTAssertEqual(mounts.addons.map(\.title), ["Model pack"])
        XCTAssertEqual(mounts.addons.first?.workshopID, "")
        XCTAssertEqual(mounts.addons.first?.models, 1)
        XCTAssertEqual(mounts.read(path: "models/crate.mdl", pathID: "GAME", maximumBytes: 5),
                       .data(Data("model".utf8)))
        XCTAssertEqual(mounts.read(path: "MODELS/crate.mdl", pathID: "GAME", maximumBytes: 4), .exceeded(actual: 5))
        for path in ["sound/beep.wav", "lua/bin/fake.lua", "materials/executable.dll", "other/private.lua"] {
            XCTAssertFalse(mounts.fileExists(at: path), path)
        }
        XCTAssertThrowsError(try mounts.files.writeFile(Data(), at: "materials/box.vmt"))
        let collection = try GModWorkshopImport.mountAddons(selectedURL: folder)
        XCTAssertEqual(collection.addons.count, 2)
        XCTAssertEqual(collection.skipped, ["broken.zip"])
        XCTAssertEqual(try collection.readFile(at: "sound/beep.wav"), Data([1,2]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["beep.zip", "broken.zip", "local_987.ZIP"])
    }

    func testLocalZIPDeflateAndBoundedMetadata() throws {
        let url = try localAddonZIP()
        // A DEFLATE archive with an explicit parent directory and a mixed-case Lua path.
        let data = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAIAHNgnl0AAAAAAgAAAAAAAAAJAAAAdG95LW1haW4vAwBQSwMEFAAAAAgAc2CeXWDuxPALAAAACQAAAB0AAAB0b3ktbWFpbi9MVUEvYXV0b3J1bi90ZXN0Lmx1YStKLSktylMwMQIAUEsBAhQAFAAAAAgAc2CeXQAAAAACAAAAAAAAAAkAAAAAAAAAAAAQAP1BAAAAAHRveS1tYWluL1BLAQIUABQAAAAIAHNgnl1g7sTwCwAAAAkAAAAdAAAAAAAAAAAAAACAASkAAAB0b3ktbWFpbi9MVUEvYXV0b3J1bi90ZXN0Lmx1YVBLBQYAAAAAAgACAIIAAABvAAAAAAA="))
        try data.write(to: url)
        XCTAssertThrowsError(try GModWorkshopImport.openLocalZIP(url, bytes: 8, count: 1, paths: 128))
        XCTAssertThrowsError(try GModWorkshopImport.openLocalZIP(url, bytes: 9, count: 0, paths: 128))
        XCTAssertThrowsError(try GModWorkshopImport.openLocalZIP(url, bytes: 9, count: 1, paths: 20))
        let mounts = try GModWorkshopImport.mountAddons(selectedURL: url)
        XCTAssertEqual(try mounts.readFile(at: "Lua/autorun/test.lua"), Data("return 42".utf8))
        XCTAssertEqual(mounts.addons.first?.size, 9)
    }

    func testLocalZIPRejectsInvalidLayoutsAndVerifiesPayloadOnRead() throws {
        let url = try localAddonZIP()
        for names in [
            ["lua/autorun/probe.lua", "other/../bad.lua"], ["lua/a", "lua/a/b"],
            ["a/lua/first.lua", "b/lua/second.lua"], ["lua/one.lua", "Lua/One.lua"],
            ["C:/lua/drive.lua"], ["lua/bin/forbidden.lua"], ["addon.json"], ["one/two/lua/a.lua"]
        ] {
            try makeStoredZIP(Dictionary(uniqueKeysWithValues: names.map { ($0, Data([1])) })).write(to: url)
            XCTAssertThrowsError(try GModWorkshopImport.mountAddons(selectedURL: url), names.joined())
        }
        let file = "models/test.mdl"
        var corrupt = makeStoredZIP([file: Data("model".utf8)])
        corrupt[30 + file.utf8.count] ^= 1
        try corrupt.write(to: url)
        let lazy = try GModWorkshopImport.mountAddons(selectedURL: url)
        XCTAssertThrowsError(try lazy.readFile(at: file)) { error in
            XCTAssertEqual(error as? GarrysPADContentPackError, .checksumMismatch(file))
        }
    }

    func testLocalZIPRunsAutorunInBothRealmsAndExposesNamedGAMEAssets() throws {
        let url = try localAddonZIP()
        let files = [
            "toy-main/addon.json": #"{"title":"Toy ZIP"}"#,
            "toy-main/lua/autorun/toy.lua": "ZIP_RUNS = (ZIP_RUNS or 0) + 1",
            "toy-main/lua/autorun/client/toy.lua": "ZIP_CLIENT = true",
            "toy-main/lua/autorun/server/toy.lua": "ZIP_SERVER = true",
            "toy-main/materials/toy.vmt": "material",
            "__MACOSX/unrelated": "skip"
        ]
        try makeStoredZIP(files.mapValues { Data($0.utf8) }).write(to: url)
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, loadAddons: true, addonDirectory: url
        ), logger: { _, _ in })
        defer { _ = try? session.close() }
        try session.serverRuntime.execute("assert(ZIP_SERVER and not ZIP_CLIENT)")
        try session.clientRuntime.execute("assert(ZIP_CLIENT and not ZIP_SERVER)")
        for runtime in [session.serverRuntime, session.clientRuntime] {
            try runtime.execute("""
                assert(ZIP_RUNS == 1)
                assert(engine.GetAddons()[1].title == 'Toy ZIP')
                assert(file.Read('materials/toy.vmt', 'GAME') == 'material')
                assert(file.Read('materials/toy.vmt', 'Toy ZIP') == 'material')
                """)
        }
    }

    func testPackedClientLayerKeepsManifestCaseAndNeedsNoBundledMaps() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClientContent-\(UUID().uuidString).zip")
        let paths = ["lua/vgui/DPanPanel.lua", "materials/gwenskin/GModDefault.png"]
        let files = Dictionary(uniqueKeysWithValues: paths.map { ("garrysmod/" + $0, Data($0.utf8)) })
        try makeStoredZIP(files).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        XCTAssertThrowsError(try GarrysPADContentPack(url: file))
        let pack = try GarrysPADContentPack(url: file, requirePlayableContent: false)
        let layer = try GModContentPackGameFileSystem(
            source: GModContentPackAssetSource(pack: pack), bundledPaths: paths
        )
        let source = GModContentPackSourceFileProvider(fileSystem: layer)
        for path in paths {
            let directory = (path as NSString).deletingLastPathComponent
            let name = (path as NSString).lastPathComponent
            XCTAssertEqual(try layer.listDirectory(at: directory).map(\.name), [name])
            XCTAssertEqual(try source.listDirectory(at: directory).map(\.name), [name])
            XCTAssertEqual(try layer.readFile(at: path.lowercased()), Data(path.utf8))
            XCTAssertEqual(try source.readFile(at: path.uppercased()), Data(path.utf8))
            XCTAssertThrowsError(try layer.readFile(at: path, maximumBytes: 1))
            XCTAssertThrowsError(try layer.writeFile(Data(), at: path))
        }
    }

    func testLooseRootsAndNestedVPKFormOneCaseInsensitiveReadOnlyGameView()
        throws
    {
        let fixture = try makeContentPackFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let pack = try GarrysPADContentPack(url: fixture.archive)
        let source = try GModContentPackAssetSource(pack: pack)
        let fileSystem = try GModContentPackGameFileSystem(source: source)

        XCTAssertTrue(fileSystem.fileExists(
            at: "MATERIALS\\SYNTHETIC\\FROM_VPK.VTF"
        ))
        XCTAssertTrue(fileSystem.directoryExists(at: "materials/SYNTHETIC"))
        XCTAssertEqual(
            try fileSystem.readFile(at: "materials/precedence.txt"),
            Data("content".utf8),
            "loose GAME content must override the same nested-VPK path"
        )
        XCTAssertEqual(
            try fileSystem.readFile(at: "scripts/platform_only.txt"),
            Data("platform".utf8)
        )
        XCTAssertEqual(
            try fileSystem.readFile(at: "materials/vpk_priority.txt"),
            Data("garrysmod-vpk".utf8),
            "the ordered garrysmod VPK must precede platform_misc"
        )
        XCTAssertEqual(
            try fileSystem.listDirectory(at: "materials/synthetic"),
            [
                LuaVirtualFileSystemEntry(name: "base.vmt", isDirectory: false),
                LuaVirtualFileSystemEntry(
                    name: "from_vpk.vtf",
                    isDirectory: false
                ),
            ]
        )
        XCTAssertThrowsError(
            try fileSystem.writeFile(Data(), at: "materials/new.vmt")
        ) { error in
            guard case GMLuaFileSystemError.readOnly("materials/new.vmt") = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testSourceProviderAdapterPreservesTheValidatedReadOnlyGameView()
        throws
    {
        let fixture = try makeContentPackFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let provider = GModContentPackSourceFileProvider(
            fileSystem: try GModContentPackGameFileSystem(
                source: GModContentPackAssetSource(
                    pack: GarrysPADContentPack(url: fixture.archive)
                )
            )
        )

        XCTAssertEqual(
            try provider.readFile(at: "MATERIALS/PRECEDENCE.TXT"),
            Data("content".utf8)
        )
        XCTAssertEqual(
            try provider.listDirectory(at: "materials/synthetic"),
            [
                SourceFileSystemEntry(
                    name: "base.vmt",
                    isDirectory: false
                ),
                SourceFileSystemEntry(
                    name: "from_vpk.vtf",
                    isDirectory: false
                ),
            ]
        )
        XCTAssertThrowsError(
            try provider.readFile(at: "scripts/absent.txt")
        ) { error in
            XCTAssertEqual(
                error as? SourceFileSystemError,
                .fileNotFound("scripts/absent.txt")
            )
        }
    }

    func testMapPakThenContentPackThenBundledPriorityAndCrossMountMaterial()
        throws
    {
        let fixture = try makeContentPackFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let source = try GModContentPackAssetSource(
            pack: GarrysPADContentPack(url: fixture.archive)
        )
        let content = try GModContentPackGameFileSystem(source: source)
        let bundled = try LuaMemoryFileSystem(initialFiles: [
            "materials/precedence.txt": Data("bundled".utf8),
        ])
        let mapPak = try SourceBSPPakFileSystem(archiveData: makeStoredZIP([
            "materials/precedence.txt": Data("map".utf8),
            "materials/synthetic/map.vmt": Data(
                (
                    "\"Patch\" { " +
                        "\"include\" \"materials/synthetic/base.vmt\" " +
                        "\"replace\" { } }"
                ).utf8
            ),
        ]))

        // SERVER and CLIENT construct independent writable overlays while
        // sharing the same immutable map/content backing.
        for realm in ["SERVER", "CLIENT"] {
            let mounted = try GModPlayableSession.makeMountedContentFileSystem(
                mapPakFileSystem: mapPak,
                contentPackFileSystem: content,
                bundledFileSystemForTesting: bundled
            )
            XCTAssertEqual(
                try mounted.readFile(at: "MATERIALS/PRECEDENCE.TXT"),
                Data("map".utf8),
                "\(realm) did not keep BSP Pak above content and bundled"
            )

            let resolver = GMLuaVPKMaterialPixelResolver(
                looseFileSystem: mounted,
                archivesInPriorityOrder: []
            )
            let material = try resolver.resolve(named: "synthetic/map")
            XCTAssertEqual(material.metadata.shaderName.utf8String, "UnlitGeneric")
            XCTAssertEqual(material.metadata.status, .resolved)
            XCTAssertEqual(
                material.metadata.baseTextureName?.utf8String,
                "materials/synthetic/from_vpk.vtf"
            )
            XCTAssertEqual(material.rgbaBytes, Data([9, 8, 7, 6]))
        }

        let emptyPak = try SourceBSPPakFileSystem(archiveData: Data())
        let withoutMapOverride = try GModPlayableSession
            .makeMountedContentFileSystem(
                mapPakFileSystem: emptyPak,
                contentPackFileSystem: content,
                bundledFileSystemForTesting: bundled
            )
        XCTAssertEqual(
            try withoutMapOverride.readFile(at: "materials/precedence.txt"),
            Data("content".utf8)
        )

        let bundledOnly = try GModPlayableSession.makeMountedContentFileSystem(
            mapPakFileSystem: emptyPak,
            bundledFileSystemForTesting: bundled
        )
        XCTAssertEqual(
            try bundledOnly.readFile(at: "materials/precedence.txt"),
            Data("bundled".utf8)
        )
    }

    func testSurfacePropertiesUseMapThenContentThenBundledGamePriority()
        throws
    {
        let manifest = #"""
        surfaceproperties_manifest
        {
            "file" "scripts/map_surface.txt"
            "file" "scripts/content_surface.txt"
            "file" "scripts/bundled_surface.txt"
        }
        """#
        let mapSurface = #"""
        "default"
        {
            "density" "1111"
            "elasticity" "0.25"
            "friction" "0.8"
            "dampening" "0.0"
        }
        """#
        let contentSurface = #"""
        "content_rubber"
        {
            "base" "default"
            "friction" "0.42"
        }
        """#
        let bundledSurface = #"""
        "bundled_stone"
        {
            "base" "content_rubber"
            "density" "2700"
        }
        """#
        let fixture = try makeContentPackFixture(gameFiles: [
            "garrysmod/scripts/surfaceproperties_manifest.txt":
                Data("not_the_selected_manifest {}".utf8),
            "garrysmod/scripts/content_surface.txt":
                Data(contentSurface.utf8),
        ])
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let content = try GModContentPackGameFileSystem(
            source: GModContentPackAssetSource(
                pack: GarrysPADContentPack(url: fixture.archive)
            )
        )
        let mapPak = try SourceBSPPakFileSystem(archiveData: makeStoredZIP([
            "scripts/surfaceproperties_manifest.txt": Data(manifest.utf8),
            "scripts/map_surface.txt": Data(mapSurface.utf8),
        ]))
        let bundled = try SourceMemoryFileProvider(utf8Files: [
            "scripts/surfaceproperties_manifest.txt":
                "also_not_the_selected_manifest {}",
            "scripts/content_surface.txt": #"""
            "wrong_lower_priority_material"
            {
                "base" "default"
            }
            """#,
            "scripts/bundled_surface.txt": bundledSurface,
        ])

        let fileSystem = try GModPlayableSession.makeSourceGameFileSystem(
            mapPakFileSystem: mapPak,
            contentPackFileSystem: content,
            bundledProviderForTesting: bundled
        )
        XCTAssertEqual(
            fileSystem.searchPaths(pathID: "GAME").map(\.name),
            ["map-pakfile", "content-pack-game", "bundled-gmod-base"]
        )
        XCTAssertEqual(
            try fileSystem.resolveFile(
                "scripts/surfaceproperties_manifest.txt",
                pathID: "GAME"
            )?.mountName,
            "map-pakfile"
        )
        XCTAssertEqual(
            try fileSystem.resolveFile(
                "scripts/content_surface.txt",
                pathID: "GAME"
            )?.mountName,
            "content-pack-game"
        )
        XCTAssertEqual(
            try fileSystem.resolveFile(
                "scripts/bundled_surface.txt",
                pathID: "GAME"
            )?.mountName,
            "bundled-gmod-base"
        )

        let attestation = try XCTUnwrap(
            GModPlayableSession.loadSurfacePropertiesAttestationIfPresent(
                from: fileSystem
            )
        )
        XCTAssertEqual(
            attestation.materials.map(\.name),
            ["default", "content_rubber", "bundled_stone"]
        )
        XCTAssertEqual(
            attestation.material(named: "content_rubber")?
                .resolvedPhysics.friction,
            0.42
        )
        XCTAssertEqual(
            attestation.material(named: "bundled_stone")?
                .resolvedPhysics.density,
            2_700
        )
    }

    func testAbsentManifestStaysUnavailableAndDeclaredContentFailuresThrow()
        throws
    {
        let emptyPak = try SourceBSPPakFileSystem(archiveData: Data())
        let bundled = try SourceMemoryFileProvider(files: [:])
        let noManifestFixture = try makeContentPackFixture()
        defer {
            try? FileManager.default.removeItem(
                at: noManifestFixture.directory
            )
        }
        let noManifestContent = try GModContentPackGameFileSystem(
            source: GModContentPackAssetSource(
                pack: GarrysPADContentPack(
                    url: noManifestFixture.archive
                )
            )
        )
        let noManifestFiles = try GModPlayableSession.makeSourceGameFileSystem(
            mapPakFileSystem: emptyPak,
            contentPackFileSystem: noManifestContent,
            bundledProviderForTesting: bundled
        )
        XCTAssertNil(try GModPlayableSession
            .loadSurfacePropertiesAttestationIfPresent(
                from: noManifestFiles
            ))

        let missingFixture = try makeContentPackFixture(gameFiles: [
            "garrysmod/scripts/surfaceproperties_manifest.txt": Data(#"""
            surfaceproperties_manifest
            {
                "file" "scripts/declared_but_missing.txt"
            }
            """#.utf8),
        ])
        defer {
            try? FileManager.default.removeItem(at: missingFixture.directory)
        }
        let missingFiles = try GModPlayableSession.makeSourceGameFileSystem(
            mapPakFileSystem: emptyPak,
            contentPackFileSystem: try GModContentPackGameFileSystem(
                source: GModContentPackAssetSource(
                    pack: GarrysPADContentPack(url: missingFixture.archive)
                )
            ),
            bundledProviderForTesting: bundled
        )
        XCTAssertThrowsError(try GModPlayableSession
            .loadSurfacePropertiesAttestationIfPresent(from: missingFiles)
        ) { error in
            XCTAssertEqual(
                error as? SourceFileSystemError,
                .fileNotFound("scripts/declared_but_missing.txt")
            )
        }

        let malformedFixture = try makeContentPackFixture(gameFiles: [
            "garrysmod/scripts/surfaceproperties_manifest.txt": Data([0xFF]),
        ])
        defer {
            try? FileManager.default.removeItem(at: malformedFixture.directory)
        }
        let malformedFiles = try GModPlayableSession.makeSourceGameFileSystem(
            mapPakFileSystem: emptyPak,
            contentPackFileSystem: try GModContentPackGameFileSystem(
                source: GModContentPackAssetSource(
                    pack: GarrysPADContentPack(url: malformedFixture.archive)
                )
            ),
            bundledProviderForTesting: bundled
        )
        XCTAssertThrowsError(try GModPlayableSession
            .loadSurfacePropertiesAttestationIfPresent(from: malformedFiles)
        ) { error in
            XCTAssertEqual(
                error as? SourceSurfacePropertiesError,
                .invalidUTF8(
                    path: "scripts/surfaceproperties_manifest.txt"
                )
            )
        }
    }

    func testSessionReusesOnlyAnUnchangedMountedBase() throws {
        let first = try makeContentPackFixture()
        defer { try? FileManager.default.removeItem(at: first.directory) }
        let replacement = try makeContentPackFixture(gameFiles: [
            "garrysmod/materials/new.txt": Data("new pack".utf8)
        ])
        defer { try? FileManager.default.removeItem(at: replacement.directory) }
        let original = try GModContentPackAssetSource.sessionBase(for: first.archive, mounted: nil)
        let same = try GModContentPackAssetSource.sessionBase(for: first.archive, mounted: original)
        XCTAssertTrue(same === original)
        XCTAssertTrue(try XCTUnwrap(same.archives.first) === original.archives.first)
        XCTAssertEqual(try same.data(for: "materials/vpk_priority.txt"), Data("garrysmod-vpk".utf8))
        XCTAssertThrowsError(try same.data(for: "materials/vpk_priority.txt", maximumByteCount: 2))
        XCTAssertEqual(try same.data(for: "materials/precedence.txt"), Data("content".utf8))
        XCTAssertThrowsError(try same.data(for: "materials/precedence.txt", maximumByteCount: 2))
        XCTAssertNil(try same.data(for: "materials/missing.vtf"))

        let otherURL = first.directory.appendingPathComponent("other.zip")
        try FileManager.default.copyItem(at: first.archive, to: otherURL)
        XCTAssertFalse(try GModContentPackAssetSource.sessionBase(for: otherURL, mounted: original) === original)
        try Data(contentsOf: replacement.archive).write(to: first.archive, options: .atomic)
        let fresh = try GModContentPackAssetSource.sessionBase(for: first.archive, mounted: original)
        XCTAssertFalse(fresh === original)
        XCTAssertEqual(try fresh.data(for: "materials/new.txt"), Data("new pack".utf8))
        try Data("invalid".utf8).write(to: first.archive, options: .atomic)
        XCTAssertThrowsError(try GModContentPackAssetSource.sessionBase(for: first.archive, mounted: fresh))
    }

    private func makeContentPackFixture(
        gameFiles: [String: Data] = [:]
    ) throws
        -> (directory: URL, archive: URL)
    {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GModContentPackGameFileSystemTests-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false
        )
        let vtf = makeRGBA8888VTF(pixel: [9, 8, 7, 6])
        let vpk = makePreloadedVPK([
            "materials/precedence.txt": Data("vpk".utf8),
            "materials/synthetic/from_vpk.vtf": vtf,
            "materials/vpk_priority.txt": Data("garrysmod-vpk".utf8),
        ])
        let platformVPK = makePreloadedVPK([
            "materials/vpk_priority.txt": Data("platform-vpk".utf8),
        ])
        let archive = directory.appendingPathComponent("GarrysPAD_Content_Test.zip")
        var files: [String: Data] = [
            "garrysmod/maps/gm_construct.bsp": Data("construct".utf8),
            "garrysmod/maps/gm_flatgrass.bsp": Data("flatgrass".utf8),
            "garrysmod/html/img/bg.jpg": Data("jpg".utf8),
            "garrysmod/garrysmod_dir.vpk": vpk,
            "garrysmod/materials/precedence.txt": Data("content".utf8),
            "garrysmod/materials/synthetic/base.vmt": Data(
                (
                    "\"UnlitGeneric\" { " +
                        "\"$basetexture\" \"synthetic/from_vpk\" }"
                ).utf8
            ),
            "platform/scripts/platform_only.txt": Data("platform".utf8),
            "platform/platform_misc_dir.vpk": platformVPK,
        ]
        for (path, data) in gameFiles {
            precondition(files[path] == nil, "duplicate test fixture path")
            files[path] = data
        }
        try makeStoredZIP(files).write(to: archive)
        return (directory, archive)
    }
}

private func makePreloadedVPK(_ files: [String: Data]) -> Data {
    struct Entry {
        let directory: String
        let stem: String
        let fileExtension: String
        let data: Data
    }
    let entries = files.map { path, data -> Entry in
        let nsPath = path as NSString
        let fileName = nsPath.lastPathComponent as NSString
        return Entry(
            directory: nsPath.deletingLastPathComponent.isEmpty
                ? " " : nsPath.deletingLastPathComponent,
            stem: fileName.deletingPathExtension,
            fileExtension: fileName.pathExtension.isEmpty
                ? " " : fileName.pathExtension,
            data: data
        )
    }
    var tree = Data()
    for fileExtension in Set(entries.map(\.fileExtension)).sorted() {
        tree.appendContentGameCString(fileExtension)
        let extensionEntries = entries.filter {
            $0.fileExtension == fileExtension
        }
        for directory in Set(extensionEntries.map(\.directory)).sorted() {
            tree.appendContentGameCString(directory)
            for entry in extensionEntries.filter({ $0.directory == directory })
                .sorted(by: { $0.stem < $1.stem }) {
                tree.appendContentGameCString(entry.stem)
                tree.appendContentGameLE(entry.data.contentGameCRC32)
                tree.appendContentGameLE(UInt16(entry.data.count))
                tree.appendContentGameLE(UInt16(0x7FFF))
                tree.appendContentGameLE(UInt32(0))
                tree.appendContentGameLE(UInt32(0))
                tree.appendContentGameLE(UInt16(0xFFFF))
                tree.append(entry.data)
            }
            tree.append(0)
        }
        tree.append(0)
    }
    tree.append(0)

    var result = Data()
    result.appendContentGameLE(UInt32(0x55AA_1234))
    result.appendContentGameLE(UInt32(1))
    result.appendContentGameLE(UInt32(tree.count))
    result.append(tree)
    return result
}

private func makeStoredZIP(_ files: [String: Data]) -> Data {
    struct IndexedEntry {
        let path: String
        let data: Data
        let offset: UInt32
        let crc32: UInt32
    }
    var result = Data()
    var indexed: [IndexedEntry] = []
    for path in files.keys.sorted() {
        let data = files[path]!
        let pathData = Data(path.utf8)
        let offset = UInt32(result.count)
        let crc = data.contentGameCRC32
        result.appendContentGameLE(UInt32(0x0403_4B50))
        result.appendContentGameLE(UInt16(20))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(crc)
        result.appendContentGameLE(UInt32(data.count))
        result.appendContentGameLE(UInt32(data.count))
        result.appendContentGameLE(UInt16(pathData.count))
        result.appendContentGameLE(UInt16(0))
        result.append(pathData)
        result.append(data)
        indexed.append(IndexedEntry(
            path: path,
            data: data,
            offset: offset,
            crc32: crc
        ))
    }

    let centralOffset = UInt32(result.count)
    for entry in indexed {
        let pathData = Data(entry.path.utf8)
        result.appendContentGameLE(UInt32(0x0201_4B50))
        result.appendContentGameLE(UInt16(20))
        result.appendContentGameLE(UInt16(20))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(entry.crc32)
        result.appendContentGameLE(UInt32(entry.data.count))
        result.appendContentGameLE(UInt32(entry.data.count))
        result.appendContentGameLE(UInt16(pathData.count))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt16(0))
        result.appendContentGameLE(UInt32(0))
        result.appendContentGameLE(entry.offset)
        result.append(pathData)
    }
    let centralSize = UInt32(result.count) - centralOffset
    result.appendContentGameLE(UInt32(0x0605_4B50))
    result.appendContentGameLE(UInt16(0))
    result.appendContentGameLE(UInt16(0))
    result.appendContentGameLE(UInt16(indexed.count))
    result.appendContentGameLE(UInt16(indexed.count))
    result.appendContentGameLE(centralSize)
    result.appendContentGameLE(centralOffset)
    result.appendContentGameLE(UInt16(0))
    return result
}

private func makeRGBA8888VTF(pixel: [UInt8]) -> Data {
    precondition(pixel.count == 4)
    var bytes = [UInt8](repeating: 0, count: 80)
    func write(_ value: UInt16, at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }
    func write(_ value: UInt32, at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }
    bytes.replaceSubrange(0..<4, with: [0x56, 0x54, 0x46, 0])
    write(UInt32(7), at: 4)
    write(UInt32(2), at: 8)
    write(UInt32(80), at: 12)
    write(UInt16(1), at: 16)
    write(UInt16(1), at: 18)
    write(UInt16(1), at: 24)
    write(Float(1).bitPattern, at: 48)
    write(UInt32(bitPattern: SourceVTFImageFormat.rgba8888.rawValue), at: 52)
    bytes[56] = 1
    write(UInt32(bitPattern: SourceVTFImageFormat.unknown.rawValue), at: 57)
    write(UInt16(1), at: 63)
    bytes.append(contentsOf: pixel)
    return Data(bytes)
}

private extension Data {
    mutating func appendContentGameCString(_ value: String) {
        append(contentsOf: value.utf8)
        append(0)
    }

    mutating func appendContentGameLE(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func appendContentGameLE(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }

    var contentGameCRC32: UInt32 {
        var crc = UInt32.max
        for byte in self {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1
                    ? (crc >> 1) ^ 0xEDB8_8320
                    : crc >> 1
            }
        }
        return ~crc
    }
}
