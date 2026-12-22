import Foundation
import AppKit
import CoreGraphics
import CoreAudio
import CoreMediaIO
import ApplicationServices

/// Detects active screen sharing/recording (S10) and read-only camera/microphone usage (S30)
/// without triggering Screen Recording, Camera, or Microphone TCC permission prompts.
@MainActor
internal final class ScreenShareSensor {
    private static let sharingAppBundleIDs: Set<String> = [
        "us.zoom.xos",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "com.hnc.Discord",
        "com.tinyspeck.slackmacgap",
        "com.loom.desktop",
        "com.apple.QuickTimePlayerX",
        "com.cisco.webexmeetingsapp",
        "com.obsproject.obs-studio"
    ]

    private static let sharingAppOwnerNames: Set<String> = [
        "zoom.us",
        "Zoom",
        "Microsoft Teams",
        "Microsoft Teams (work or school)",
        "MSTeams",
        "Discord",
        "Slack",
        "Loom",
        "QuickTime Player",
        "Webex",
        "Cisco Webex",
        "OBS",
        "OBS Studio"
    ]

    private static let explicitSharingTitlePhrases: [String] = [
        "is sharing your screen",
        "sharing your screen",
        "stop sharing",
        "screen sharing",
        "screen recording",
        "is recording",
        "recording toolbar",
        "share toolbar"
    ]

    init() {}

    func sample(
        rawWindows: [RawWindowEntry],
        appsByPID: [pid_t: AppMetadata]
    ) -> Bool {
        if checkControlCenterAXRecordingIndicator(appsByPID: appsByPID) {
            return true
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let primaryFrame = NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        for entry in rawWindows {
            if entry.ownerPID == ownPID { continue }
            if entry.alpha <= 0.01 { continue }
            if !entry.isOnScreen { continue }
            // Exclude negative-layer desktop elements (matches prior .excludeDesktopElements behavior).
            if entry.layer < 0 { continue }

            let ownerName = entry.ownerName
            let bundleID = appsByPID[entry.ownerPID]?.bundleID
            let windowName = entry.windowName
            let layer = entry.layer
            let bounds = entry.quartzBounds

            // 1. Built-in macOS screen recording overlay (Cmd+Shift+5 / screencaptureui).
            if ownerName == "screencaptureui" || ownerName == "Screenshot" || bundleID == "com.apple.screencaptureui" {
                if bounds.width > 10 && bounds.height > 10 {
                    return true
                }
            }

            // 2. macOS built-in Screen Sharing / VNC indicator.
            if ownerName == "Screen Sharing"
                || ownerName == "ScreensharingAgent"
                || ownerName == "AppleVNCServer"
                || bundleID == "com.apple.ScreenSharing" {
                return true
            }

            // 3. ControlCenter / WindowServer privacy or screen sharing indicator.
            if ownerName == "Control Center"
                || ownerName == "ControlCenter"
                || ownerName == "Window Server"
                || ownerName == "WindowServer"
                || bundleID == "com.apple.controlcenter" {
                if let title = windowName?.lowercased(),
                   title.contains("screen sharing")
                    || title.contains("screen recording")
                    || title.contains("sharing")
                    || title.contains("recording") {
                    return true
                }
            }

            // 4. Explicit sharing/recording window titles when readable.
            if let title = windowName?.lowercased() {
                let isFloatingOrControl = layer > 0 || Self.isSharingApp(ownerName: ownerName, bundleID: bundleID)
                if isFloatingOrControl, Self.explicitSharingTitlePhrases.contains(where: { title.contains($0) }) {
                    return true
                }
                if title.contains("is sharing your screen") || title.contains("stop sharing") {
                    return true
                }
            }

            // 5. Conferencing/capture app floating share mini-toolbars & screen-share border overlays.
            if Self.isSharingApp(ownerName: ownerName, bundleID: bundleID), layer > 0 {
                let isMiniToolbar = bounds.width >= 140
                    && bounds.width <= 850
                    && bounds.height >= 22
                    && bounds.height <= 95

                let isFullScreenShareBorder = bounds.width >= primaryFrame.width * 0.90
                    && bounds.height >= primaryFrame.height * 0.90

                if isMiniToolbar || isFullScreenShareBorder {
                    return true
                }
            }

            // 6. OBS active recording/streaming indicator when title is available.
            if (ownerName == "OBS" || ownerName == "OBS Studio" || bundleID == "com.obsproject.obs-studio"),
               let title = windowName?.lowercased(),
               title.contains("recording") || title.contains("streaming") {
                return true
            }
        }

        return false
    }

    /// S30: Read-only hardware probe for active camera (CoreMediaIO) or microphone (CoreAudio).
    /// Never triggers macOS Camera or Microphone TCC permission prompts.
    func sampleCameraOrMicActive() -> Bool {
        Self.isAnyCameraRunning() || Self.isDefaultMicrophoneRunning()
    }

    // MARK: - S30 CoreMediaIO & CoreAudio Probes

    private static func isAnyCameraRunning() -> Bool {
        var devicesAddress = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        var dataSize: UInt32 = 0
        let sizeStatus = CMIOObjectGetPropertyDataSize(
            CMIOObjectID(kCMIOObjectSystemObject),
            &devicesAddress,
            0,
            nil,
            &dataSize
        )

        let stride = MemoryLayout<CMIODeviceID>.size
        guard sizeStatus == OSStatus(kCMIOHardwareNoError),
              dataSize >= UInt32(stride)
        else {
            return false
        }

        let deviceCount = Int(dataSize) / stride
        guard deviceCount > 0 else { return false }

        var deviceIDs = [CMIODeviceID](repeating: 0, count: deviceCount)
        var dataUsed: UInt32 = 0
        let listStatus = deviceIDs.withUnsafeMutableBytes { rawBuffer in
            CMIOObjectGetPropertyData(
                CMIOObjectID(kCMIOObjectSystemObject),
                &devicesAddress,
                0,
                nil,
                dataSize,
                &dataUsed,
                rawBuffer.baseAddress
            )
        }

        guard listStatus == OSStatus(kCMIOHardwareNoError), dataUsed > 0 else {
            return false
        }

        let validCount = min(deviceCount, Int(dataUsed) / stride)
        let runningSize = UInt32(MemoryLayout<UInt32>.size)

        for index in 0..<validCount {
            let deviceID = deviceIDs[index]
            guard deviceID != CMIOObjectID(kCMIOObjectUnknown) else { continue }

            var runningAddress = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
            )
            guard CMIOObjectHasProperty(deviceID, &runningAddress) else { continue }

            var isRunning: UInt32 = 0
            var runningUsed: UInt32 = 0
            let runStatus = CMIOObjectGetPropertyData(
                deviceID,
                &runningAddress,
                0,
                nil,
                runningSize,
                &runningUsed,
                &isRunning
            )

            if runStatus == OSStatus(kCMIOHardwareNoError),
               runningUsed >= runningSize,
               isRunning != 0 {
                return true
            }
        }

        return false
    }

    private static func isDefaultMicrophoneRunning() -> Bool {
        var inputDeviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var inputDeviceID = AudioDeviceID(kAudioObjectUnknown)
        var deviceSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let deviceStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &inputDeviceAddress,
            0,
            nil,
            &deviceSize,
            &inputDeviceID
        )

        guard deviceStatus == noErr,
              inputDeviceID != AudioDeviceID(kAudioObjectUnknown)
        else {
            return false
        }

        for scope in [kAudioDevicePropertyScopeInput, kAudioObjectPropertyScopeGlobal] {
            var runningAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectHasProperty(inputDeviceID, &runningAddress) else { continue }

            var isRunning: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            let runStatus = AudioObjectGetPropertyData(
                inputDeviceID,
                &runningAddress,
                0,
                nil,
                &runningSize,
                &isRunning
            )
            if runStatus == noErr, runningSize >= UInt32(MemoryLayout<UInt32>.size) {
                return isRunning != 0
            }
        }

        return false
    }

    // MARK: - ControlCenter AX Indicator

    private func checkControlCenterAXRecordingIndicator(appsByPID: [pid_t: AppMetadata]) -> Bool {
        guard AXIsProcessTrusted() else { return false }

        for (pid, appMeta) in appsByPID where appMeta.bundleID == "com.apple.controlcenter" {
            let appElement = AXUIElementCreateApplication(pid)
            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXExtrasMenuBarAttribute as CFString, &barRef) == .success,
                  let barRaw = barRef,
                  CFGetTypeID(barRaw) == AXUIElementGetTypeID()
            else {
                continue
            }

            let barElement = unsafeDowncast(barRaw, to: AXUIElement.self)
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(barElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AnyObject]
            else {
                continue
            }

            for child in children {
                let ref = child as CFTypeRef
                guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { continue }
                let item = unsafeDowncast(ref, to: AXUIElement.self)

                let text = [
                    copyString(item, attribute: kAXIdentifierAttribute),
                    copyString(item, attribute: kAXDescriptionAttribute),
                    copyString(item, attribute: kAXTitleAttribute)
                ]
                .compactMap { $0 }
                .joined(separator: " ")
                .lowercased()

                if text.contains("screen recording")
                    || text.contains("screen sharing")
                    || text.contains("stop recording") {
                    return true
                }
            }
        }

        return false
    }

    private func copyString(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func isSharingApp(ownerName: String, bundleID: String?) -> Bool {
        if sharingAppOwnerNames.contains(ownerName) {
            return true
        }
        if let bundleID, sharingAppBundleIDs.contains(bundleID) {
            return true
        }
        return false
    }
}
