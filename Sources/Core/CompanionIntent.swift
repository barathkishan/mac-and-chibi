import Foundation
import CoreGraphics

/// Screen edge side for wall interactions and climbing.
public enum ScreenSide: String, Sendable, Equatable, Codable {
    case left
    case right
}

/// Anchor position in the macOS menu bar for spatial reactions.
public enum MenuBarAnchor: Sendable, Equatable {
    case batteryIcon
    case wifiIcon
}

/// Character-agnostic high-level intention emitted by a CompanionBrain.
public enum CompanionIntent: Sendable, Equatable {
    case idleSit
    case walkTo(x: CGFloat)
    case strollTo(x: CGFloat)
    case sprintTo(x: CGFloat)
    case playfulEmote
    case wallJumpBounce(side: ScreenSide)
    case wallClimb(side: ScreenSide)
    case wallCling(side: ScreenSide)
    case wallSlideDown(side: ScreenSide)
    case climbWindowToRooftop(WindowInfo, side: ScreenSide)
    case menuBarHangPlay(x: CGFloat)
    case acrobaticHop(targetX: CGFloat)
    case signatureFlourish
    case recoverBreath
    case selfRecharge
    case braceWind
    case quietCallMode
    case thrown
    case perchOnWindow(WindowInfo)
    case nap
    case wakeStartled
    case fleeOffscreen
    case peekBackIn
    case stealthHide
    case quietRespect
    case warnLowBattery(anchor: MenuBarAnchor)
    case warnCriticalBattery(anchor: MenuBarAnchor)
    case relievedPowerConnected
    case celebrateFullEnergy
    case highLoadExertion
    case overheated
    case celebrateMilestone(rareHype: Bool)
    case networkLost(anchor: MenuBarAnchor)
    case audioDeviceConnected
    case externalDeviceMounted
    case vibeToMusic
    case newDownloadArrived
    case celebrateCleanup
    case suggestBreak
    case sleepyNightMood
    case peekFromNotch
    case peekFromWindowEdge(WindowInfo, side: ScreenSide)
    case remoteClipboardCaught
    case perchOnSearchBar(CGRect)
    case reactVolumeLoud
    case reactVolumeMuted
    case reactThemeFlash(isLight: Bool)
    case reactAppCrashed
    case greetWakeUp(isEarlyMorning: Bool)
    case photobombPose
    case reactCapsLockYelling
    case teaseCursor(target: CGPoint)
    case dodgeCursor(awayFrom: CGPoint)
    case processingDrop(kind: DropContentKind)
    case clipboardCaught(kind: DropContentKind)
    case agentNotification(needsInput: Bool)
    case remoteServerHighLoad
    case remoteServerPaused
    case lateNightStreakNoticed
    case celebrateMarathonSurvived
    case doubleClickReact
    case dangling
}
