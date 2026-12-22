import Foundation

/// Universal character-agnostic semantic pose identifiers.
/// Character packs map each `PoseID` to their own sprite assets (with graceful fallback to core poses).
public enum PoseID: String, CaseIterable, Sendable, Codable {
    // Core idle & locomotion
    case idle_sit
    case idle_stand
    case idle_blink
    case idle_quirk_a
    case idle_quirk_b
    case walk_1
    case walk_2
    case walk_a
    case walk_b
    case stroll_0
    case stroll_1
    case stroll_2
    case stroll_3
    case run_0
    case run_1
    case run_2
    case run_3
    case run_4
    case run_5

    // Jumping, falling, throwing & impacts
    case jump_crouch
    case jump_up
    case fall_straight
    case air_tumble
    case wall_bonk
    case somersault_joy
    case drag_dangle

    // Wall clinging & biomechanical v2 climbing
    case wall_cling
    case wall_climb_0
    case wall_climb_1
    case climb_reach_left
    case climb_pull_left
    case climb_reach_right
    case climb_pull_right
    case wall_slide_down
    case wall_ledge_vault

    // Anchors, perches & notches
    case perch_sit
    case hang_tired
    case hang_play_0
    case hang_play_1
    case peek_anchor
    case notch_peek_0
    case notch_peek_1
    case notch_peek_2
    case notch_peek_3
    case notch_invert_0
    case notch_invert_1
    case notch_invert_2
    case notch_invert_3
    case search_hang_0
    case search_hang_1

    // System status, rhythm & interactions
    case nap
    case stretch_yawn
    case full_energy
    case high_load
    case overheated
    case milestone_rare
    case shocked_loud
    case catch_happy
    case drop_ready
    case phone_look_up
    case phone_leap_catch
    case phone_victory

    // Character-owned ability poses & v2 environmental reactions
    case ability_windup
    case ability_active
    case ability_flourish
    case ability_strike
    case wind_brace
    case recover_breath

    /// Minimal set of core poses any custom character pack should provide (optional poses fall back cleanly).
    public static let minimalRequiredPoses: [PoseID] = [
        .idle_stand,
        .idle_sit,
        .walk_1,
        .walk_2,
        .nap,
        .jump_up,
        .drag_dangle,
        .catch_happy
    ]
}
