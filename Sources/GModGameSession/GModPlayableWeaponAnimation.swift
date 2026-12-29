import GModEngine

/// Input edges belong to the active weapon generation. An inventory switch
/// must restart draw even when this weapon was equipped earlier in the map.
struct GModWeaponAnimationInput {
    var weapon: SourceCanonicalEntityIdentity?
    var primary = false
    var secondary = false
    var holding = false
}

extension GModPlayableSession {
    /// Advance the authoritative clock after Think and before the CLIENT FIFO.
    /// Only transition on input edges or on a completed non-looping clip.
    func advanceCanonicalWeaponAnimations(player: SourceCanonicalEntityIdentity,
                                         buttons: SourceInputButtons,
                                         physgun: SourceCanonicalPhysgunTickReport,
                                         holding: Bool) throws {
        let previous = weaponAnimationInput
        let current = GModWeaponAnimationInput(
            weapon: sourceAdapter.canonicalSnapshot(for: player)?.weaponInventory.activeWeapon,
            primary: buttons.contains(.attack), secondary: buttons.contains(.attack2),
            holding: holding)
        weaponAnimationInput = current
        let time = sourceAdapter.serverGlobals.currentTime
        let active = Set(sourceAdapter.canonicalEntitySnapshots.lazy
            .filter { $0.kind == .player }.compactMap { $0.weaponInventory.activeWeapon })
        for id in active {
            guard let weapon = sourceAdapter.canonicalSnapshot(for: id), weapon.kind == .weapon,
                  weapon.lifecycle == .spawned || weapon.lifecycle == .active else { continue }
            var updated = try weapon.weaponRuntime.advancingAnimation(to: time)
            let local = id == current.weapon
            let switched = local && previous.weapon != current.weapon
            let isPhysgun = local && weapon.className == SourceCanonicalPhysgunWeaponDefinition.className
            let native = SourceCanonicalWeaponGameplayController.usesNativeViewModel(weapon.className)
            let completed = !updated.animationSequenceLoops && updated.animationCycle >= 1
            var request: SourceViewModelSequenceQuery?
            if isPhysgun && (physgun.events.contains { $0.kind == .freeze } ||
                             (current.secondary && !previous.secondary && previous.holding)) {
                request = .activity(name: "ACT_VM_SECONDARYATTACK", currentSequence: -1)
            } else if isPhysgun && current.primary && (switched || !previous.primary) {
                request = .activity(name: "ACT_VM_PRIMARYATTACK", currentSequence: -1)
            } else if switched && native {
                request = .activity(name: "ACT_VM_DRAW", currentSequence: -1)
            } else if isPhysgun && holding &&
                        (completed || (!previous.holding && updated.animationSequenceLoops)) {
                request = .name("hold_idle")
            } else if updated.animationSequence < 0 || (native && completed) ||
                        (isPhysgun && !holding && previous.holding && updated.animationSequenceLoops) {
                request = .activity(name: "ACT_VM_IDLE", currentSequence: -1)
            }

            // Look up the mounted model only on a transition. Missing clips
            // fall back to that model's idle, never sequence zero or a fake FPS.
            if let request, let resolve = serverRuntime.viewModelSequenceResolver,
               let definition = try? serverRuntime.scriptedWeaponRenderDefinition(className: weapon.className),
               let model = definition.drawableViewModel, native || definition.useHands {
                let idle = SourceViewModelSequenceQuery.activity(name: "ACT_VM_IDLE", currentSequence: -1)
                var clip = try? resolve(model, request)
                if clip == nil && request != idle { clip = try? resolve(model, idle) }
                if let clip, clip.frameCount > 0, clip.duration.isFinite, clip.duration >= 0,
                   clip.cycleRate.isFinite, clip.cycleRate >= 0 {
                    updated.animationSequence = clip.index
                    updated.animationSequenceName = clip.name
                    updated.animationSequenceDuration = clip.duration
                    updated.animationFrameCount = clip.frameCount
                    updated.animationSequenceLoops = clip.loops
                    updated.animationCycle = 0
                    updated.animationCycleRate = clip.cycleRate
                    updated.animationLastAdvanceTime = time
                }
            }
            guard updated != weapon.weaponRuntime else { continue }
            let state = updated
            _ = try sourceAdapter.updateCanonicalEntity(weapon.identity) { $0.weaponRuntime = state }
        }
    }
}
