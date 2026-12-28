import XCTest
import GModEngine
@testable import GModApp

final class GModOptionBindingsTests: XCTestCase {
    @MainActor
    func testSettingsPersistSwapDuplicateKeysAndReset() throws {
        let suite = "GModCore.OptionsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = GModInputVideoSettingsStore(defaults: defaults)
        XCTAssertEqual(original.bindings[.spawn], "Q")
        XCTAssertEqual(original.bindings[.context], "C")
        original.assign("Q", to: .left)
        XCTAssertEqual(original.bindings[.spawn], "A")
        original.assign("A", to: .context)
        original.assign("invalid", to: .forward)
        original.setSandbox(.init(fieldOfView: 97, showHints: false, disableAI: true, ignorePlayers: true))
        original.setShowTools(false)
        original.setMouseEnabled(true)
        original.setMouseSensitivity(0.31)
        original.setInvertMouseY(true)

        let restored = GModInputVideoSettingsStore(defaults: defaults)
        XCTAssertEqual(restored.bindings, original.bindings)
        XCTAssertEqual(restored.bindings[.spawn], "C")
        XCTAssertEqual(restored.bindings[.context], "A")
        XCTAssertEqual(restored.bindings[.forward], "W")
        XCTAssertEqual(Set(restored.bindings.mapping.values).count, GModBoundAction.allCases.count)
        XCTAssertEqual(restored.sandbox, original.sandbox)
        XCTAssertFalse(restored.showTools)
        XCTAssertTrue(restored.invertMouseY)
        XCTAssertTrue(restored.mouseEnabled)
        XCTAssertEqual(restored.mouseSensitivity, 0.31, accuracy: 0.001)
        restored.restoreBindings()
        XCTAssertEqual(GModInputVideoSettingsStore(defaults: defaults).bindings, GModOptionBindings())
    }

    func testBothModifierKeysAndMouseHaveIndependentRelease() {
        let bindings = GModOptionBindings()
        var hardware = GModHeldHardwareInput()
        for code in [26, 7, 44, 224, 228, 225] {
            hardware.keys[code] = GModOptionBindings.name(usage: code).flatMap { bindings.action(for: $0) }
        }
        XCTAssertEqual(hardware.forward, 1)
        XCTAssertEqual(hardware.side, 1)
        XCTAssertTrue(hardware.jump)
        XCTAssertEqual(hardware.buttons, [.duck, .speed])
        hardware.primary = true
        hardware.secondary = true
        hardware.keys[224] = nil
        XCTAssertEqual(hardware.buttons, [.duck, .speed, .attack, .attack2])
        hardware.keys[228] = nil
        hardware.primary = false
        XCTAssertEqual(hardware.buttons, [.speed, .attack2])
        XCTAssertNil(GModOptionBindings.name(usage: -1))
    }

    func testGameOptionDeltaOnlyWritesChangedKeys() {
        var value = GModSandboxOptions()
        XCTAssertEqual(value.commands(changedFrom: value), [])
        value.fieldOfView = 90
        value.ignorePlayers = true
        XCTAssertEqual(value.commands(changedFrom: GModSandboxOptions()), ["fov_desired 90", "ai_ignoreplayers 1"])
        XCTAssertEqual(value.commands(changedFrom: nil), [
            "fov_desired 90", "cl_showhints 1", "ai_disabled 0", "ai_ignoreplayers 1"
        ])
    }
}
