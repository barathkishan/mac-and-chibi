import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

/// Detects active screen sharing or recording without triggering Screen Recording TCC prompts (S10).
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

    func sample() -> Bool {
        if checkControlCenterAXRecordingIndicator() {
            return true
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        var appsByPID: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            appsByPID[app.processIdentifier] = app
        }

        let primaryFrame = NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []

        for info in rawList {
            guard let pidNumber = info[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNumber.int32Value)
            if pid == ownPID { continue }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            if alpha <= 0.01 { continue }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let bundleID = appsByPID[pid]?.bundleIdentifier
            let windowName = info[kCGWindowName as String] as? String
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else {
                continue
            }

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

    private func checkControlCenterAXRecordingIndicator() -> Bool {
        guard AXIsProcessTrusted() else { return false }

        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.apple.controlcenter" {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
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
