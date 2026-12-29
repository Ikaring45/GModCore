import GModEngine

extension GModPlayableSession {
    /// Called after SERVER Think and before the shared FIFO drains. Animation
    /// selection made during Think therefore starts at that tick's exact time.
    func advanceCanonicalWeaponAnimations() throws {
        let snapshots = sourceAdapter.canonicalEntitySnapshots
        let time = sourceAdapter.serverGlobals.currentTime
        let active = Set(snapshots.filter { $0.kind == .player }.compactMap { $0.weaponInventory.activeWeapon })
        for weapon in snapshots where weapon.kind == .weapon && active.contains(weapon.identity) &&
            (weapon.lifecycle == .spawned || weapon.lifecycle == .active) {
            var updated = try weapon.weaponRuntime.advancingAnimation(to: time)
            // Mounted c_ viewmodels put the arms and weapon on the same
            // ACT_VM_IDLE pose. Sequence 0 can instead be a delta fire layer.
            // Never overwrite an animation selected by Lua or use guessed FPS.
            if updated.animationSequence < 0,
               let resolve = serverRuntime.viewModelSequenceResolver,
               let definition = try? serverRuntime.scriptedWeaponRenderDefinition(className: weapon.className),
               definition.useHands, let model = definition.drawableViewModel,
               let idle = try? resolve(model, .activity(name: "ACT_VM_IDLE", currentSequence: -1)),
               idle.frameCount > 0 {
                updated.animationSequence = idle.index
                updated.animationSequenceName = idle.name
                updated.animationSequenceDuration = idle.duration
                updated.animationFrameCount = idle.frameCount
                updated.animationSequenceLoops = idle.loops
                updated.animationCycle = 0
                updated.animationCycleRate = idle.cycleRate
                updated.animationLastAdvanceTime = time
            }
            guard updated != weapon.weaponRuntime else { continue }
            let state = updated
            _ = try sourceAdapter.updateCanonicalEntity(weapon.identity) { $0.weaponRuntime = state }
        }
    }
}
