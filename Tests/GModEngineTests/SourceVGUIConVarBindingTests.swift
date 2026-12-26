import XCTest
@testable import GModEngine
import GModGameAssets

final class SourceVGUIConVarBindingTests: XCTestCase {
    private func session(_ catalog: GMLuaEngineConVarCatalog) throws -> GMLuaMenuSession {
        let files = try GMLuaHostDirectoryFileSystem(rootURL: GModGameAssets.clientContentRootURL(), writable: false)
        let session = GMLuaMenuSession(fileSystem: files, engineConVarCatalog: catalog, logger: { _ in })
        _ = try session.start()
        return session
    }

    func testToggleDefersRealCatalogWriteUntilApplyAndResetDiscardsPendingEdit() throws {
        let catalog = try GMLuaEngineConVarCatalog(descriptors: [.init(name: "fixture_enabled", defaultValue: "0")])
        let menu = try session(catalog)
        let observer = GMLuaRuntime(realm: .client, logger: { _ in }, engineConVarCatalog: catalog)
        defer { _ = menu.close(); _ = observer.close() }
        let resource = try SourceVGUIResource(source: """
            Settings { Enabled { ControlName CvarToggleCheckButton cvar_name fixture_enabled cvar_value 0
                labelText Enabled xpos 20 ypos 20 wide 180 tall 28 } }
            """)
        let page = try menu.loadResource(resource) { _ in }
        try page.layout(viewportWidth: 640, viewportHeight: 480)
        _ = try menu.renderFrame(viewportWidth: 640, viewportHeight: 480)
        XCTAssertFalse(try page.isChecked(control: "Enabled"))
        for phase: GMLuaPointerPhase in [.began, .ended] {
            _ = try menu.dispatchPointerEvent(x: 30, y: 30, phase: phase, timestamp: 1,
                viewportWidth: 640, viewportHeight: 480)
        }
        XCTAssertTrue(try page.isChecked(control: "Enabled"))
        XCTAssertTrue(try page.hasBeenModified(control: "Enabled"))
        XCTAssertEqual(catalog.currentValue(for: "fixture_enabled"), "0", "A click is only a pending UI edit")
        _ = try menu.renderFrame(viewportWidth: 640, viewportHeight: 480)
        XCTAssertTrue(try page.isChecked(control: "Enabled"), "Unchanged external value must not erase the pending edit")
        try page.resetChanges()
        XCTAssertFalse(try page.isChecked(control: "Enabled"))
        XCTAssertFalse(try page.hasBeenModified(control: "Enabled"))
        try page.setChecked(true, control: "Enabled")
        try page.applyChanges()
        XCTAssertFalse(try page.hasBeenModified(control: "Enabled"))
        XCTAssertEqual(catalog.currentValue(for: "fixture_enabled"), "1")
        try observer.execute("assert(GetConVar('fixture_enabled'):GetBool())")
        XCTAssertTrue(catalog.setCurrentValue("0", for: "fixture_enabled"))
        XCTAssertTrue(try page.isChecked(control: "Enabled"), "Native external synchronization happens at Paint")
        _ = try menu.renderFrame(viewportWidth: 640, viewportHeight: 480)
        XCTAssertFalse(try page.isChecked(control: "Enabled"))
        XCTAssertFalse(try page.hasBeenModified(control: "Enabled"))
        XCTAssertTrue(page.unappliedFields.isEmpty)
    }

    func testExistingConstructorBindingAndPendingSelectionSurviveAuthoredReapplication() throws {
        let catalog = try GMLuaEngineConVarCatalog(descriptors: [.init(name: "fixture_enabled", defaultValue: "0")])
        let menu = try session(catalog)
        defer { _ = menu.close() }
        let owner = try menu.loadResource(SourceVGUIResource(source: """
            Host { MouseFilter { ControlName CvarToggleCheckButton labelText Before wide 180 tall 28 } }
            """), constructorConVars: ["mousefilter": .toggle(name: "fixture_enabled")]) { _ in }
        try owner.setChecked(true, control: "MouseFilter")
        let binding = try owner.existingPanel(control: "MouseFilter")
        let page = try menu.loadResource(SourceVGUIResource(source: """
            Page { MOUSEFILTER { ControlName CCvarToggleCheckButton fieldName UpdatedFilter
                labelText After xpos 20 ypos 20 wide 180 tall 28 } }
            """), existingPanels: [binding]) { _ in }
        XCTAssertEqual(page.reusedControls.first?.appliedBaseControlName, "CvarToggleCheckButton")
        XCTAssertTrue(try page.isChecked(control: "UpdatedFilter"))
        XCTAssertTrue(try page.hasBeenModified(control: "UpdatedFilter"))
        try page.applyChanges()
        XCTAssertEqual(catalog.currentValue(for: "fixture_enabled"), "1")
        try page.remove()
        XCTAssertTrue(try owner.isChecked(control: "MouseFilter"), "The same live constructor-bound panel survives")
    }

    func testToggleResourceBindingOverridesConstructorButCreatedInCodeSliderKeepsItsSetup() throws {
        let catalog = try GMLuaEngineConVarCatalog(descriptors: [
            .init(name: "constructor_toggle", defaultValue: "0"), .init(name: "resource_toggle", defaultValue: "1"),
            .init(name: "constructor_slider", defaultValue: "5"), .init(name: "resource_slider", defaultValue: "0.5")
        ])
        let menu = try session(catalog)
        defer { _ = menu.close() }
        let page = try menu.loadResource(SourceVGUIResource(source: """
            Settings {
                Enabled { ControlName CvarToggleCheckButton cvar_name resource_toggle cvar_value 1 wide 180 tall 28 }
                Amount { ControlName CCvarSlider cvar_name resource_slider minvalue 0 maxvalue 1
                    allowoutofrange 0 use_convar_minmax 1 xpos 20 ypos 60 wide 200 tall 40 }
            }
            """), constructorConVars: ["Enabled": .toggle(name: "constructor_toggle"),
                "Amount": .slider(name: "constructor_slider", minimum: 0, maximum: 10, allowsOutOfRange: true)]) { _ in }
        XCTAssertTrue(try page.isChecked(control: "Enabled"))
        XCTAssertEqual(try page.sliderValue(control: "Amount"), 5)
        try page.setChecked(false, control: "Enabled")
        try page.setSliderValue(12, control: "Amount")
        try page.applyChanges()
        XCTAssertEqual(catalog.currentValue(for: "constructor_toggle"), "0")
        XCTAssertEqual(catalog.currentValue(for: "resource_toggle"), "0")
        XCTAssertEqual(Double(try XCTUnwrap(catalog.currentValue(for: "constructor_slider"))), 12)
        XCTAssertEqual(catalog.currentValue(for: "resource_slider"), "0.5")
    }

    func testUnknownConVarsAndConflictingConstructorMetadataFailBeforeMutation() throws {
        let catalog = try GMLuaEngineConVarCatalog(descriptors: [.init(name: "known", defaultValue: "0")])
        let menu = try session(catalog)
        defer { _ = menu.close() }
        let resource = try SourceVGUIResource(source: """
            Test { Enabled { ControlName CvarToggleCheckButton wide 180 tall 28 } }
            """)
        let bindings: [GMLuaVGUIResourceConVarBinding] = [.toggle(name: "missing"),
            .slider(name: "known", minimum: 0, maximum: 1, allowsOutOfRange: false)]
        for binding in bindings {
            XCTAssertThrowsError(try menu.loadResource(resource, constructorConVars: ["Enabled": binding]) { _ in })
        }
        XCTAssertThrowsError(try menu.loadResource(resource) { _ in })
        XCTAssertThrowsError(try menu.loadResource(resource, constructorConVars: ["Typo": .toggle(name: "known")]) { _ in })
        XCTAssertThrowsError(try menu.loadResource(resource, constructorConVars: [
            "Enabled": .toggle(name: "known"), "ENABLED": .toggle(name: "known")]) { _ in })
        XCTAssertFalse(catalog.contains("missing"))
        XCTAssertEqual(catalog.currentValue(for: "known"), "0")
        let owner = try menu.loadResource(resource, constructorConVars: ["Enabled": .toggle(name: "known")]) { _ in }
        XCTAssertThrowsError(try menu.loadResource(resource, existingPanels: [owner.existingPanel(control: "Enabled")],
            constructorConVars: ["Enabled": .toggle(name: "missing")]) { _ in })
    }
}
