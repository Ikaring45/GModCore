import Foundation
import XCTest
import GModEngine
@testable import GModApp

final class GModAddonSelectionTests: XCTestCase {
    private func fixture() throws -> (root: URL, defaults: UserDefaults) {
        let name = "GModAddonSelectionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        return (root, defaults)
    }

    @MainActor
    func testFolderPreviewSeparatesSkippedItemsAndRequiresExplicitEnable() async throws {
        let (root, defaults) = try fixture()
        let folder = root.appendingPathComponent("example/models")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("model".utf8).write(to: folder.appendingPathComponent("crate.mdl"))
        try Data("broken".utf8).write(to: root.appendingPathComponent("broken.gma"))
        let selection = GModAddonSelection(defaults: defaults)
        selection.receive(.success(root))
        selection.setEnabled(true)
        XCTAssertFalse(selection.enabled)
        await selection.check?.value
        let preview = try XCTUnwrap(selection.preview)
        XCTAssertEqual(preview.titles, ["example"])
        XCTAssertEqual(preview.models, 1)
        XCTAssertEqual(preview.skipped, ["broken.gma"])
        XCTAssertNil(selection.launchURL)
        selection.setEnabled(true)
        XCTAssertEqual(selection.launchURL, root)
        selection.receive(.failure(CocoaError(.userCancelled)))
        XCTAssertTrue(selection.enabled)
        selection.startFailed()
        XCTAssertFalse(selection.enabled)
        XCTAssertNil(selection.launchURL)
        XCTAssertEqual(selection.notice, .startFailed)
    }

    @MainActor
    func testReplacingSelectionKeepsPriorLocationOnFailureAndClearsOnlyAddonBookmark() async throws {
        let (root, defaults) = try fixture()
        let pack = Data([1, 2, 3])
        defaults.set(pack, forKey: GModContentPackBookmarkStore.storageKey)
        let folder = root.appendingPathComponent("lua")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let selection = GModAddonSelection(defaults: defaults)
        selection.select(root)
        await selection.check?.value
        selection.setEnabled(true)
        let bad = root.appendingPathComponent("broken.gma")
        try Data("no header".utf8).write(to: bad)
        selection.select(bad)
        await selection.check?.value
        XCTAssertNotNil(selection.notice)
        XCTAssertEqual(selection.preview?.url, root)
        XCTAssertFalse(selection.enabled)
        defaults.set(Data([4, 5, 6]), forKey: GModAddonSelection.bookmarkKey)
        selection.clear()
        XCTAssertNil(selection.preview)
        XCTAssertNil(selection.launchURL)
        XCTAssertFalse(selection.hasBookmark)
        XCTAssertEqual(defaults.data(forKey: GModContentPackBookmarkStore.storageKey), pack)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bad.path))
    }

    @MainActor
    func testCancelledInspectionCannotRestoreSelectionOrEnableCode() async throws {
        let (root, defaults) = try fixture()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("lua"),
                                                withIntermediateDirectories: true)
        let selection = GModAddonSelection(defaults: defaults)
        selection.select(root)
        let first = try XCTUnwrap(selection.check)
        selection.clear()
        await first.value
        XCTAssertNil(selection.preview)
        XCTAssertFalse(selection.enabled)
        XCTAssertFalse(selection.hasBookmark)
        XCTAssertNil(selection.notice)
        // A missing or unreadable location must never be enabled silently.
        defaults.set(Data([1, 2, 3]), forKey: GModAddonSelection.bookmarkKey)
        selection.restoreIfNeeded()
        await selection.check?.value
        XCTAssertNotNil(selection.notice)
        selection.setEnabled(true)
        XCTAssertFalse(selection.enabled)
        XCTAssertFalse(selection.canEnable)
        selection.clear()
        // The user can still opt into addons from the content pack alone.
        selection.setEnabled(true)
        XCTAssertTrue(selection.enabled)
        XCTAssertNil(selection.launchURL)
        XCTAssertNil(selection.launchWorkshop)
    }

    @MainActor
    func testZIPSelectionPreviewsModelsBeforeStartingAMap() async throws {
        let (root, defaults) = try fixture()
        // Stored ZIP with lua/autorun/test.lua and models/crate.mdl.
        let archive = try XCTUnwrap(Data(base64Encoded:
            "UEsDBBQAAAAAAAAAIQCxbkHUIQAAACEAAAAUAAAAbHVhL2F1dG9ydW4vdGVzdC5sdWFlcnJvcigibmV2ZXIgcnVuIGR1cmluZyBwcmV2aWV3IilQSwMEFAAAAAAAAAAhAO5A5QUHAAAABwAAABAAAABtb2RlbHMvY3JhdGUubWRsZml4dHVyZVBLAQIUABQAAAAAAAAAIQCxbkHUIQAAACEAAAAUAAAAAAAAAAAAAACAAQAAAABsdWEvYXV0b3J1bi90ZXN0Lmx1YVBLAQIUABQAAAAAAAAAIQDuQOUFBwAAAAcAAAAQAAAAAAAAAAAAAACAAVMAAABtb2RlbHMvY3JhdGUubWRsUEsFBgAAAAACAAIAgAAAAIgAAAAAAA=="))
        let file = root.appendingPathComponent("Sample.ZIP")
        try archive.write(to: file)
        let selection = GModAddonSelection(defaults: defaults)
        selection.select(file)
        await selection.check?.value
        XCTAssertEqual(selection.preview?.titles.count, 1)
        XCTAssertEqual(selection.preview?.models, 1)
        XCTAssertNil(selection.launchURL)
        selection.setEnabled(true)
        XCTAssertEqual(selection.launchURL, file)
        selection.setEnabled(false)
        XCTAssertNil(selection.launchURL)
        XCTAssertEqual(selection.preview?.url, file)
    }

    @MainActor
    func testGMAAndLegacyArchivePreviewRequireFreshConsentOnReplacement() async throws {
        let (root, defaults) = try fixture()
        // GMAD v3 with a single models/test.mdl entry.
        let archive = try XCTUnwrap(Data(base64Encoded:
            "R01BRAMAAAAAAAAAAHsAAAAAAAAAAExvY2FsAHt9AEF1dGhvcgABAAAAAQAAAG1vZGVscy90ZXN0Lm1kbAAFAAAAAAAAAAAAAAAAAAAAaGVsbG8="))
        let selection = GModAddonSelection(defaults: defaults)
        for name in ["local.gma", "123_legacy.bin"] {
            let file = root.appendingPathComponent(name)
            try archive.write(to: file)
            selection.select(file)
            await selection.check?.value
            XCTAssertEqual(selection.preview?.titles, ["Local"])
            XCTAssertEqual(selection.preview?.models, 1)
            XCTAssertFalse(selection.enabled)
            selection.setEnabled(true)
            XCTAssertEqual(selection.launchURL, file)
        }
    }

    #if canImport(Darwin)
    @MainActor
    func testRestartRestoresLocationOnlyWhenRequestedAndNeverRestoresConsent() async throws {
        let (root, defaults) = try fixture()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("models"),
                                                withIntermediateDirectories: true)
        let first = GModAddonSelection(defaults: defaults)
        first.select(root)
        await first.check?.value
        XCTAssertTrue(first.hasBookmark)
        first.setEnabled(true)
        let next = GModAddonSelection(defaults: defaults)
        XCTAssertNil(next.preview)
        XCTAssertNil(next.check)
        XCTAssertFalse(next.enabled)
        next.restoreIfNeeded()
        await next.check?.value
        XCTAssertEqual(next.preview?.url.lastPathComponent, root.lastPathComponent)
        XCTAssertFalse(next.enabled)
        XCTAssertNil(next.launchURL)
    }
    #endif
}
