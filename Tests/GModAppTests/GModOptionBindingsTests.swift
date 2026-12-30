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

    func testDisconnectCancelsOnlyPulsesWithoutATouchOwner() {
        var hardware = GModHeldHardwareInput()
        hardware.keys = [44: .jump, 8: .use, 21: .reload]
        hardware.primary = true
        hardware.secondary = true
        XCTAssertEqual(hardware.exclusiveButtons(touch: [], jumpPressed: false),
                       [.jump, .use, .reload, .attack, .attack2])
        XCTAssertEqual(hardware.exclusiveButtons(touch: [.attack, .use], jumpPressed: true),
                       [.reload, .attack2])
    }

    func testFreeCursorReleasesMouseAndKeepsIndependentTouchAndKeyboardOwners() {
        var hardware = GModHeldHardwareInput()
        hardware.keys = [26: .forward, 13: .fire]
        hardware.primary = true
        hardware.secondary = true
        XCTAssertEqual(hardware.releaseMouse(touch: []), .attack2)
        XCTAssertEqual(hardware.forward, 1)
        XCTAssertEqual(hardware.buttons, .attack)
        hardware.secondary = true
        XCTAssertTrue(hardware.releaseMouse(touch: .attack2).isEmpty)
        XCTAssertFalse(hardware.secondary)
    }

    func testPhysicalEdgesSuppressAutoRepeatAndCommandShortcuts() {
        var edges = GModKeyboardEdges()
        XCTAssertTrue(edges.admit(20, pressed: true)) // Q
        XCTAssertFalse(edges.admit(20, pressed: true))
        XCTAssertTrue(edges.admit(20, pressed: false))
        for command in [227, 231] {
            XCTAssertFalse(edges.admit(command, pressed: true))
            XCTAssertFalse(edges.admit(6, pressed: true)) // Cmd+C
            XCTAssertTrue(edges.admit(command, pressed: false))
            XCTAssertFalse(edges.admit(6, pressed: true))
            XCTAssertTrue(edges.admit(6, pressed: false))
        }
        XCTAssertTrue(edges.admit(6, pressed: true))
    }

    func testLookAndAttackWithoutMouseAndExistingKeyOverrides() {
        let bindings = GModOptionBindings()
        var hardware = GModHeldHardwareInput()
        for code in [79, 82, 13, 14, 16, 23] { // right, up, J, K, M, T
            hardware.keys[code] = GModOptionBindings.name(usage: code).flatMap { bindings.action(for: $0) }
        }
        XCTAssertEqual(hardware.lookDelta(seconds: 0), .zero)
        XCTAssertEqual(hardware.lookDelta(seconds: 0.5), SIMD2<Float>(-70, -50))
        XCTAssertEqual(hardware.buttons, [.attack, .attack2])
        XCTAssertEqual(hardware.reach, 1)
        XCTAssertTrue(hardware.rotating)
        hardware.keys[80] = .lookLeft
        hardware.keys[81] = .lookDown
        hardware.keys[17] = .nearer
        XCTAssertEqual(hardware.lookDelta(seconds: 1), .zero)
        XCTAssertEqual(hardware.reach, 0)
        hardware.primary = true
        hardware.keys[13] = nil
        hardware.keys[14] = nil
        XCTAssertEqual(hardware.buttons, [.attack])
        hardware.primary = false
        XCTAssertTrue(hardware.buttons.isEmpty)
        let existing = GModOptionBindings(saved: ["forward": "↑", "left": "J"])
        XCTAssertEqual(existing[.forward], "↑")
        XCTAssertEqual(existing[.lookUp], "W")
        XCTAssertEqual(existing[.left], "J")
        XCTAssertEqual(existing[.fire], "A")
        XCTAssertEqual(GModOptionBindings(saved: existing.mapping), existing)
    }

    func testWeaponRowIsDistinctFromDeviceKeypadAndSharedTouchOwnership() {
        XCTAssertEqual((30...39).compactMap { GModOptionBindings.weaponSlot(usage: $0) }, Array(0...9))
        XCTAssertNil(GModOptionBindings.weaponSlot(usage: 89))
        XCTAssertNil(GModOptionBindings.deviceKey(usage: 30))
        XCTAssertEqual((84...99).compactMap { GModOptionBindings.deviceKey(usage: $0) },
                       [47, 48, 49, 50, 51, 38, 39, 40, 41, 42, 43, 44, 45, 46, 37, 52])
        var owners = GModDeviceKeyOwners()
        XCTAssertTrue(owners.change(38, pressed: true, keyboard: true))
        XCTAssertFalse(owners.change(38, pressed: true, keyboard: false))
        XCTAssertFalse(owners.change(38, pressed: false, keyboard: true))
        XCTAssertTrue(owners.keyboardKeys.isEmpty)
        XCTAssertEqual(owners.pressed, [38])
        XCTAssertTrue(owners.change(38, pressed: false, keyboard: false))
        XCTAssertFalse(owners.change(38, pressed: false, keyboard: false))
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
