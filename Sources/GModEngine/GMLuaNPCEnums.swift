import GModLua

/// Native GLua constants for the NPC bootstrap surface.
///
/// Values and realm availability are taken from the public Garry's Mod enum
/// reference:
/// - https://wiki.facepunch.com/gmod/Enums/SF
/// - https://wiki.facepunch.com/gmod/Enums/CT
/// - https://wiki.facepunch.com/gmod/Enums/NPC_STATE
///
/// The SF reference explicitly documents that its list is not exhaustive.
/// Accordingly this type exposes the complete *publicly documented* SF set,
/// and does not invent values for entity-specific spawnflags.
public enum GMLuaNPCEnums {
    /// SF values documented as usable outside the server realm. The public
    /// reference says every SF constant except SF_PHYS* and SF_WEAPON* is
    /// server-only.
    public static let sharedSpawnFlagConstants: [String: Int] = [
        "SF_PHYSBOX_MOTIONDISABLED": 32_768,
        "SF_PHYSBOX_ALWAYS_PICK_UP": 1_048_576,
        "SF_PHYSBOX_NEVER_PICK_UP": 2_097_152,
        "SF_PHYSBOX_NEVER_PUNT": 4_194_304,
        "SF_PHYSPROP_MOTIONDISABLED": 8,
        "SF_PHYSPROP_PREVENT_PICKUP": 512,
        "SF_PHYSPROP_IS_GIB": 4_194_304,
        "SF_WEAPON_START_CONSTRAINED": 1,
        "SF_WEAPON_NO_PLAYER_PICKUP": 2,
        "SF_WEAPON_NO_PHYSCANNON_PUNT": 4
    ]

    /// Publicly documented SF values whose engine meaning is server-only.
    public static let serverSpawnFlagConstants: [String: Int] = [
        "SF_CITIZEN_AMMORESUPPLIER": 524_288,
        "SF_CITIZEN_FOLLOW": 65_536,
        "SF_CITIZEN_IGNORE_SEMAPHORE": 2_097_152,
        "SF_CITIZEN_MEDIC": 131_072,
        "SF_CITIZEN_NOT_COMMANDABLE": 1_048_576,
        "SF_CITIZEN_RANDOM_HEAD": 262_144,
        "SF_CITIZEN_RANDOM_HEAD_FEMALE": 8_388_608,
        "SF_CITIZEN_RANDOM_HEAD_MALE": 4_194_304,
        "SF_CITIZEN_USE_RENDER_BOUNDS": 16_777_216,
        "SF_FLOOR_TURRET_CITIZEN": 512,
        "SF_NPC_ALTCOLLISION": 4_096,
        "SF_NPC_ALWAYSTHINK": 1_024,
        "SF_NPC_DROP_HEALTHKIT": 8,
        "SF_NPC_FADE_CORPSE": 512,
        "SF_NPC_FALL_TO_GROUND": 4,
        "SF_NPC_GAG": 2,
        "SF_NPC_LONG_RANGE": 256,
        "SF_NPC_NO_PLAYER_PUSHAWAY": 16_384,
        "SF_NPC_NO_WEAPON_DROP": 8_192,
        "SF_NPC_START_EFFICIENT": 16,
        "SF_NPC_TEMPLATE": 2_048,
        "SF_NPC_WAIT_FOR_SCRIPT": 128,
        "SF_NPC_WAIT_TILL_SEEN": 1,
        "SF_ROLLERMINE_FRIENDLY": 65_536
    ]

    public static let citizenTypeConstants: [String: Int] = [
        "CT_DEFAULT": 0,
        "CT_DOWNTRODDEN": 1,
        "CT_REFUGEE": 2,
        "CT_REBEL": 3,
        "CT_UNIQUE": 4
    ]

    public static let npcStateConstants: [String: Int] = [
        "NPC_STATE_INVALID": -1,
        "NPC_STATE_NONE": 0,
        "NPC_STATE_IDLE": 1,
        "NPC_STATE_ALERT": 2,
        "NPC_STATE_COMBAT": 3,
        "NPC_STATE_SCRIPT": 4,
        "NPC_STATE_PLAYDEAD": 5,
        "NPC_STATE_PRONE": 6,
        "NPC_STATE_DEAD": 7
    ]

    /// Server identifiers. Exposing an identifier does not grant a
    /// particular actor the corresponding animation or behaviour.
    /// https://wiki.facepunch.com/gmod/Enums/SCHED
    public static let scheduleConstants: [String: Int] = [
        "SCHED_NONE": 0,
        "SCHED_IDLE_STAND": 1,
        "SCHED_IDLE_WALK": 2,
        "SCHED_IDLE_WANDER": 3,
        "SCHED_WAKE_ANGRY": 4,
        "SCHED_ALERT_FACE": 5,
        "SCHED_ALERT_FACE_BESTSOUND": 6,
        "SCHED_ALERT_REACT_TO_COMBAT_SOUND": 7,
        "SCHED_ALERT_SCAN": 8,
        "SCHED_ALERT_STAND": 9,
        "SCHED_ALERT_WALK": 10,
        "SCHED_INVESTIGATE_SOUND": 11,
        "SCHED_COMBAT_FACE": 12,
        "SCHED_COMBAT_SWEEP": 13,
        "SCHED_FEAR_FACE": 14,
        "SCHED_COMBAT_STAND": 15,
        "SCHED_COMBAT_WALK": 16,
        "SCHED_CHASE_ENEMY": 17,
        "SCHED_CHASE_ENEMY_FAILED": 18,
        "SCHED_VICTORY_DANCE": 19,
        "SCHED_TARGET_FACE": 20,
        "SCHED_TARGET_CHASE": 21,
        "SCHED_SMALL_FLINCH": 22,
        "SCHED_BIG_FLINCH": 23,
        "SCHED_BACK_AWAY_FROM_ENEMY": 24,
        "SCHED_MOVE_AWAY_FROM_ENEMY": 25,
        "SCHED_BACK_AWAY_FROM_SAVE_POSITION": 26,
        "SCHED_TAKE_COVER_FROM_ENEMY": 27,
        "SCHED_TAKE_COVER_FROM_BEST_SOUND": 28,
        "SCHED_FLEE_FROM_BEST_SOUND": 29,
        "SCHED_TAKE_COVER_FROM_ORIGIN": 30,
        "SCHED_FAIL_TAKE_COVER": 31,
        "SCHED_RUN_FROM_ENEMY": 32,
        "SCHED_RUN_FROM_ENEMY_FALLBACK": 33,
        "SCHED_MOVE_TO_WEAPON_RANGE": 34,
        "SCHED_ESTABLISH_LINE_OF_FIRE": 35,
        "SCHED_ESTABLISH_LINE_OF_FIRE_FALLBACK": 36,
        "SCHED_PRE_FAIL_ESTABLISH_LINE_OF_FIRE": 37,
        "SCHED_FAIL_ESTABLISH_LINE_OF_FIRE": 38,
        "SCHED_SHOOT_ENEMY_COVER": 39,
        "SCHED_COWER": 40,
        "SCHED_MELEE_ATTACK1": 41,
        "SCHED_MELEE_ATTACK2": 42,
        "SCHED_RANGE_ATTACK1": 43,
        "SCHED_RANGE_ATTACK2": 44,
        "SCHED_SPECIAL_ATTACK1": 45,
        "SCHED_SPECIAL_ATTACK2": 46,
        "SCHED_STANDOFF": 47,
        "SCHED_ARM_WEAPON": 48,
        "SCHED_DISARM_WEAPON": 49,
        "SCHED_HIDE_AND_RELOAD": 50,
        "SCHED_RELOAD": 51,
        "SCHED_AMBUSH": 52,
        "SCHED_DIE": 53,
        "SCHED_DIE_RAGDOLL": 54,
        "SCHED_WAIT_FOR_SCRIPT": 55,
        "SCHED_AISCRIPT": 56,
        "SCHED_SCRIPTED_WALK": 57,
        "SCHED_SCRIPTED_RUN": 58,
        "SCHED_SCRIPTED_CUSTOM_MOVE": 59,
        "SCHED_SCRIPTED_WAIT": 60,
        "SCHED_SCRIPTED_FACE": 61,
        "SCHED_SCENE_GENERIC": 62,
        "SCHED_NEW_WEAPON": 63,
        "SCHED_NEW_WEAPON_CHEAT": 64,
        "SCHED_SWITCH_TO_PENDING_WEAPON": 65,
        "SCHED_GET_HEALTHKIT": 66,
        "SCHED_WAIT_FOR_SPEAK_FINISH": 67,
        "SCHED_MOVE_AWAY": 68,
        "SCHED_MOVE_AWAY_FAIL": 69,
        "SCHED_MOVE_AWAY_END": 70,
        "SCHED_FORCED_GO": 71,
        "SCHED_FORCED_GO_RUN": 72,
        "SCHED_NPC_FREEZE": 73,
        "SCHED_PATROL_WALK": 74,
        "SCHED_COMBAT_PATROL": 75,
        "SCHED_PATROL_RUN": 76,
        "SCHED_RUN_RANDOM": 77,
        "SCHED_FALL_TO_GROUND": 78,
        "SCHED_DROPSHIP_DUSTOFF": 79,
        "SCHED_FLINCH_PHYSICS": 80,
        "SCHED_FAIL": 81,
        "SCHED_FAIL_NOSTOP": 82,
        "SCHED_RUN_FROM_ENEMY_MOB": 83,
        "SCHED_DUCK_DODGE": 84,
        "SCHED_INTERACTION_MOVE_TO_PARTNER": 85,
        "SCHED_INTERACTION_WAIT_FOR_PARTNER": 86,
        "SCHED_SLEEP": 87,
    ]

    public static var allServerConstants: [String: Int] {
        sharedSpawnFlagConstants
            .merging(serverSpawnFlagConstants) { _, rhs in rhs }
            .merging(citizenTypeConstants) { _, rhs in rhs }
            .merging(npcStateConstants) { _, rhs in rhs }
            .merging(scheduleConstants) { _, rhs in rhs }
    }

    public static func install(into state: LuaState, realm: GMLuaRealm) {
        for (name, value) in sharedSpawnFlagConstants {
            state.setGlobal(name, value: .number(Double(value)))
        }

        guard realm == .server else { return }
        for constants in [serverSpawnFlagConstants, citizenTypeConstants, npcStateConstants, scheduleConstants] {
            for (name, value) in constants {
                state.setGlobal(name, value: .number(Double(value)))
            }
        }
    }
}
