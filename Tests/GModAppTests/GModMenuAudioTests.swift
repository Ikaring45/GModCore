import Foundation
import XCTest
@testable import GModApp

final class GModMenuAudioTests: XCTestCase {
    func testPerSoundLimitTakesPrecedenceOverOtherIdleVoices() {
        let active = (1...4).map { id in
            GModMenuVoiceSlot(id: id, path: "a", bus: .gameplay, isPlaying: true, lastUse: UInt64(id))
        }
        let idle = GModMenuVoiceSlot(id: 5, path: "b", bus: .gameplay, isPlaying: false, lastUse: 0)
        XCTAssertEqual(GModMenuVoicePoolPolicy.decision(for: "a", bus: .gameplay,
            slots: active + [idle], maximumVoiceCount: 16, maximumVoicesPerSound: 4), .steal(1))
    }

    func testWorldSoundUsesListenerAxesLevelAndSourceDistanceCurve() {
        let eye = SIMD3<Double>(100, -50, 20)
        let right = SIMD3<Double>(0, -1, 0)
        func mix(_ displacement: SIMD3<Double>, level: Double = 60) -> GModGameplaySoundMix {
            GModGameplaySoundMix.spatial(source: eye + displacement, eye: eye, right: right, level: level)
        }
        XCTAssertEqual(mix(.zero), .centered)
        XCTAssertEqual(mix(right * 100, level: 0), .centered)
        XCTAssertEqual(mix(right * 100).pan, 1)
        XCTAssertEqual(mix(right * -100).pan, -1)
        XCTAssertEqual(mix(.init(250, 0, 0)).pan, 0)
        XCTAssertEqual(mix(right * 18).pan, 0.5)
        XCTAssertEqual(mix(right * 1200).gain, 0.03 / pow(10.0, 0.2), accuracy: 1e-8)
        XCTAssertLessThan(mix(right * 1200).gain, mix(right * 1200, level: 75).gain)
        XCTAssertLessThan(mix(right * 1200).gain, mix(right * 36).gain)
        XCTAssertEqual(mix(.init(.infinity, 0, 0)), .centered)
        XCTAssertEqual(mix(right, level: .nan), .centered)
    }

    func testPendingAudioIgnoresLateReadAfterStopAndSamePathRestart() throws {
        var queue = GModPendingAudio()
        XCTAssertTrue(queue.enqueue(path: "loop", bus: .gameplay, gain: 1, pitch: 100, pan: 0, looping: true))
        let stale = try XCTUnwrap(queue.first)
        queue.cancel { $0.looping }
        XCTAssertTrue(queue.enqueue(path: "loop", bus: .gameplay, gain: 1, pitch: 100, pan: 0, looping: true))
        let fresh = try XCTUnwrap(queue.first)
        XCTAssertFalse(queue.consume(stale.id))
        XCTAssertTrue(queue.consume(fresh.id))
        XCTAssertNil(queue.first)
        for i in 0..<GModPendingAudio.capacity {
            XCTAssertTrue(queue.enqueue(path: String(i), bus: i == 0 ? .menu : .gameplay,
                                        gain: 1, pitch: 100, pan: 0, looping: false))
        }
        XCTAssertFalse(queue.enqueue(path: "overflow", bus: .gameplay, gain: 1, pitch: 100, pan: 0, looping: false))
        queue.cancel { $0.bus == .gameplay }
        XCTAssertEqual(queue.first?.path, "0")
        queue.cancel { _ in true }
        XCTAssertNil(queue.first)
    }

    func testWavePitchPreservesCacheAndHandlesOddChunks() throws {
        var wave = Data("RIFF".utf8)
        wave.append(contentsOf: [48, 0, 0, 0])
        wave.append(Data("WAVEJUNK".utf8))
        wave.append(contentsOf: [1, 0, 0, 0, 42, 0])
        wave.append(Data("fmt ".utf8))
        wave.append(contentsOf: [16, 0, 0, 0, 1, 0, 1, 0])
        wave.append(contentsOf: [16, 39, 0, 0, 32, 78, 0, 0, 2, 0, 16, 0])
        wave.append(Data("data".utf8))
        wave.append(contentsOf: [2, 0, 0, 0, 1, 0])
        let result = try XCTUnwrap(GModSourceWavePitch.adjusted(wave, pitch: 110))
        XCTAssertEqual(Array(result[34..<42]), [248, 42, 0, 0, 240, 85, 0, 0])
        XCTAssertEqual(Array(wave[34..<42]), [16, 39, 0, 0, 32, 78, 0, 0])
        XCTAssertEqual(result.suffix(14), wave.suffix(14))
        XCTAssertEqual(GModSourceWavePitch.adjusted(wave, pitch: 100), wave)
        XCTAssertNil(GModSourceWavePitch.adjusted(wave, pitch: .infinity))
        XCTAssertNil(GModSourceWavePitch.adjusted(wave.prefix(40), pitch: 105))
    }

    func testStockLuaSoundNamesResolveInsideSoundWithoutLosingNamespace() {
        for file in ["ui_click.wav", "ui_hover.wav", "ui_return.wav"] {
            XCTAssertEqual(
                GModMenuSoundPath.normalize(
                    "garrysmod/\(file)",
                    origin: .lua
                ),
                "sound/garrysmod/\(file)"
            )
        }
        XCTAssertEqual(
            GModMenuSoundPath.normalize(
                "npc/roller/mine/rmine_chirp_answer1.wav",
                origin: .lua
            ),
            "sound/npc/roller/mine/rmine_chirp_answer1.wav"
        )
        XCTAssertEqual(
            GModMenuSoundPath.normalize(
                "sound/buttons/button15.wav",
                origin: .lua
            ),
            "sound/buttons/button15.wav"
        )
    }

    func testHTMLSoundResolutionDistinguishesLogicalAndRelativePaths() {
        let document = URL(string: "asset://garrysmod/html/menu.html")!
        XCTAssertEqual(
            GModMenuSoundPath.normalize(
                "garrysmod/ui_hover.wav",
                origin: .html,
                documentURL: document
            ),
            "sound/garrysmod/ui_hover.wav"
        )
        XCTAssertEqual(
            GModMenuSoundPath.normalize(
                "../sound/ui/buttonclick.wav",
                origin: .html,
                documentURL: document
            ),
            "sound/ui/buttonclick.wav"
        )
        XCTAssertEqual(
            GModMenuSoundPath.normalize(
                "audio/click.mp3?revision=2",
                origin: .html,
                documentURL: document
            ),
            "html/audio/click.mp3"
        )
        XCTAssertEqual(
            GModMenuSoundPath.normalize(
                "asset://garrysmod/sound/ui/click.wav",
                origin: .html
            ),
            "sound/ui/click.wav"
        )
    }

    func testSoundNormalizationRejectsTraversalRemoteAndUnsupportedMedia() {
        XCTAssertNil(GModMenuSoundPath.normalize(
            "../../escape.wav",
            origin: .html,
            documentURL: URL(string: "asset://garrysmod/html/menu.html")!
        ))
        XCTAssertNil(GModMenuSoundPath.normalize(
            "https://example.invalid/click.wav",
            origin: .html
        ))
        XCTAssertNil(GModMenuSoundPath.normalize("ui/click.ogg", origin: .lua))
    }

    func testBoundedDataCacheEvictsLeastRecentlyUsedAndRejectsOversize() {
        var cache = GModMenuBoundedDataCache(
            maximumByteCount: 6,
            maximumEntryCount: 2
        )
        XCTAssertTrue(cache.insert(Data([1, 2]), for: "a"))
        XCTAssertTrue(cache.insert(Data([3, 4]), for: "b"))
        XCTAssertEqual(cache.data(for: "a"), Data([1, 2]))
        XCTAssertTrue(cache.insert(Data([5, 6, 7]), for: "c"))

        XCTAssertNil(cache.data(for: "b"))
        XCTAssertEqual(cache.data(for: "a"), Data([1, 2]))
        XCTAssertEqual(cache.data(for: "c"), Data([5, 6, 7]))
        XCTAssertLessThanOrEqual(cache.byteCount, 6)
        XCTAssertLessThanOrEqual(cache.count, 2)
        XCTAssertFalse(cache.insert(Data(repeating: 0, count: 7), for: "large"))
    }

    func testVoicePolicyCreatesConcurrentSameSoundVoicesBeforeStealing() {
        let first = GModMenuVoiceSlot(
            id: 1,
            path: "sound/ui/click.wav",
            bus: .menu,
            isPlaying: true,
            lastUse: 1
        )
        XCTAssertEqual(
            GModMenuVoicePoolPolicy.decision(
                for: first.path,
                bus: .menu,
                slots: [first],
                maximumVoiceCount: 16,
                maximumVoicesPerSound: 4
            ),
            .create
        )

        let fourPlaying = (1...4).map {
            GModMenuVoiceSlot(
                id: $0,
                path: first.path,
                bus: .menu,
                isPlaying: true,
                lastUse: UInt64($0)
            )
        }
        XCTAssertEqual(
            GModMenuVoicePoolPolicy.decision(
                for: first.path,
                bus: .menu,
                slots: fourPlaying,
                maximumVoiceCount: 16,
                maximumVoicesPerSound: 4
            ),
            .steal(1)
        )

        var idle = first
        idle = GModMenuVoiceSlot(
            id: idle.id,
            path: idle.path,
            bus: idle.bus,
            isPlaying: false,
            lastUse: idle.lastUse
        )
        XCTAssertEqual(
            GModMenuVoicePoolPolicy.decision(
                for: first.path,
                bus: .menu,
                slots: [idle],
                maximumVoiceCount: 16,
                maximumVoicesPerSound: 4
            ),
            .reuse(1)
        )

        XCTAssertEqual(
            GModMenuVoicePoolPolicy.decision(
                for: first.path,
                bus: .gameplay,
                slots: [first],
                maximumVoiceCount: 16,
                maximumVoicesPerSound: 4
            ),
            .create
        )
    }

    @MainActor
    func testAudioAndDeveloperSettingsPersistWithSafeDefaults() {
        let suite = "GModMenuSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = GModMenuAudioSettingsStore(defaults: defaults)
        XCTAssertEqual(audio.settings, GModMenuAudioSettings())
        audio.save(GModMenuAudioSettings(
            masterVolume: 1.5,
            menuVolume: -1,
            gameplayVolume: 0.4
        ))
        XCTAssertEqual(audio.settings.masterVolume, 1)
        XCTAssertEqual(audio.settings.menuVolume, 0)
        XCTAssertEqual(audio.settings.gameplayVolume, 0.4)
        XCTAssertEqual(
            GModMenuAudioSettingsStore(defaults: defaults).settings,
            GModMenuAudioSettings(
                masterVolume: 1,
                menuVolume: 0,
                gameplayVolume: 0.4
            )
        )

        let volumes = GModMenuAudioSettings(
            masterVolume: 0.5,
            menuVolume: 0.4,
            gameplayVolume: 0.8
        )
        XCTAssertEqual(volumes.effectiveMenuVolume, 0.2, accuracy: 0.0001)
        XCTAssertEqual(
            volumes.effectiveGameplayVolume,
            0.4,
            accuracy: 0.0001
        )

        let developer = GModDeveloperDiagnosticsSettingsStore(defaults: defaults)
        XCTAssertFalse(developer.isEnabled)
        developer.setEnabled(true)
        XCTAssertTrue(
            GModDeveloperDiagnosticsSettingsStore(defaults: defaults).isEnabled
        )
    }

    func testTypedAudioDiagnosticsOnlyCreateProblemsForFailures() throws {
        XCTAssertNil(GModAudioProblemMapper.record(for: GModAudioDiagnostic(
            code: .playing,
            severity: .info,
            bus: .gameplay,
            message: "playing",
            logicalPath: "sound/ui/click.wav"
        )))

        let warning = try XCTUnwrap(GModAudioProblemMapper.record(
            for: GModAudioDiagnostic(
                code: .cacheBypassed,
                severity: .warning,
                bus: .gameplay,
                message: "bounded cache bypass",
                logicalPath: "sound/ui/large.wav"
            )
        ))
        XCTAssertEqual(warning.kind, .audio)
        XCTAssertEqual(warning.severity, .warning)
        XCTAssertEqual(warning.source, "CLIENT surface.PlaySound")
        XCTAssertTrue(warning.detail.contains("sound/ui/large.wav"))
    }
}
