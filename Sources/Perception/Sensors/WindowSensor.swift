import Foundation
import AppKit
import CoreGraphics
import ApplicationServices
import MacAndChibiCore

/// Reads display geometry, MacBook notch bounds, menu bar anchors, on-screen windows,
/// Spotlight/Raycast frames, and full-screen status (S9, S11, S21, S23).
@MainActor
internal final class WindowSensor {
    struct Snapshot: Sendable {
        let screen: ScreenGeometry
        let windows: [WindowInfo]
        let searchBarFrame: CGRect?
        let isFullScreenActive: Bool
    }

    private static let excludedOwnerNames: Set<String> = [
        "Dock",
        "Window Server",
        "WindowServer",
        "Wallpaper"
    ]

    private static let excludedBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.WindowServer",
        "com.apple.wallpaper.agent"
    ]

    private var cachedAXAnchors: (screenFrame: CGRect, batteryX: CGFloat?, wifiX: CGFloat?, sampledAt: Date)?

    init() {}

    func sample(now: Date = Date()) -> Snapshot {
        let primaryScreen = NSScreen.screens.first
        let activeScreen = NSScreen.main ?? primaryScreen

        guard let screen = activeScreen else {
            return Snapshot(
                screen: ScreenGeometry(),
                windows: [],
                searchBarFrame: nil,
                isFullScreenActive: false
            )
        }

        let primaryScreenHeight = primaryScreen?.frame.height ?? screen.frame.height
        let screenGeometry = buildScreenGeometry(for: screen, now: now)

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let frontmostPID = frontmostApp?.processIdentifier

        var appsByPID: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            appsByPID[app.processIdentifier] = app
        }

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []

        var windows: [WindowInfo] = []
        var searchBarFrame: CGRect?
        var assignedFrontmost = false

        for info in rawList {
            guard let pidNumber = info[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNumber.int32Value)
            if pid == ownPID { continue }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let bundleID = appsByPID[pid]?.bundleIdentifier

            if Self.excludedOwnerNames.contains(ownerName) { continue }
            if let bundleID, Self.excludedBundleIDs.contains(bundleID) { continue }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            if alpha <= 0.01 { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else {
                continue
            }

            let appKitFrame = Self.quartzToAppKit(quartzBounds, primaryScreenHeight: primaryScreenHeight)
            let windowName = info[kCGWindowName as String] as? String
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0

            // S23: Spotlight or Raycast floating search bar (typically elevated layer).
            if searchBarFrame == nil,
               Self.isSearchBarOwner(ownerName: ownerName, bundleID: bundleID),
               appKitFrame.width >= 260,
               appKitFrame.width <= screen.frame.width * 0.9,
               appKitFrame.height >= 40,
               appKitFrame.height <= 750 {
                searchBarFrame = appKitFrame
            }

            guard layer == 0 else { continue }

            // Skip Finder desktop backdrop window if it ever appears at layer 0.
            let isFinder = (bundleID == "com.apple.finder") || (ownerName == "Finder")
            if isFinder && Self.isFinderBackdrop(windowName: windowName, frame: appKitFrame, screenFrame: screen.frame) {
                continue
            }

            guard appKitFrame.width >= 260, appKitFrame.height >= 140 else { continue }

            let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let isFrontmost: Bool
            if !assignedFrontmost, let frontmostPID, pid == frontmostPID {
                isFrontmost = true
                assignedFrontmost = true
            } else {
                isFrontmost = false
            }

            windows.append(
                WindowInfo(
                    windowID: windowID,
                    ownerName: ownerName.isEmpty ? (appsByPID[pid]?.localizedName ?? "App") : ownerName,
                    bundleID: bundleID,
                    appKitFrame: appKitFrame,
                    isFrontmost: isFrontmost
                )
            )
        }

        let isFullScreenActive = detectFullScreen(
            frontmostApp: frontmostApp,
            ownPID: ownPID,
            windows: windows,
            fallbackScreen: screen
        )

        return Snapshot(
            screen: screenGeometry,
            windows: windows,
            searchBarFrame: searchBarFrame,
            isFullScreenActive: isFullScreenActive
        )
    }

    private func buildScreenGeometry(for screen: NSScreen, now: Date) -> ScreenGeometry {
        let frame = screen.frame
        let visibleFrame = screen.visibleFrame

        let rawMenuBarHeight = max(0, frame.maxY - visibleFrame.maxY)
        let fallbackMenuBarHeight = screen.safeAreaInsets.top > 0
            ? screen.safeAreaInsets.top
            : NSStatusBar.system.thickness
        let menuBarHeight = rawMenuBarHeight > 0 ? rawMenuBarHeight : fallbackMenuBarHeight

        var notchRect: CGRect?
        if screen.safeAreaInsets.top > 0,
           let leftArea = screen.auxiliaryTopLeftArea,
           let rightArea = screen.auxiliaryTopRightArea,
           !leftArea.isEmpty,
           !rightArea.isEmpty,
           rightArea.minX > leftArea.maxX {
            let notchWidth = rightArea.minX - leftArea.maxX
            let notchHeight = max(leftArea.height, rightArea.height, screen.safeAreaInsets.top)
            notchRect = CGRect(
                x: leftArea.maxX,
                y: frame.maxY - notchHeight,
                width: notchWidth,
                height: notchHeight
            )
        }

        let fallbackBatteryX = frame.maxX - 108
        let fallbackWifiX = frame.maxX - 142
        let (axBatteryX, axWifiX) = resolveMenuBarAnchors(for: frame, now: now)

        return ScreenGeometry(
            frame: frame,
            visibleFrame: visibleFrame,
            notchRect: notchRect,
            batteryAnchorX: axBatteryX ?? fallbackBatteryX,
            wifiAnchorX: axWifiX ?? fallbackWifiX,
            menuBarHeight: menuBarHeight
        )
    }

    private func resolveMenuBarAnchors(for screenFrame: CGRect, now: Date) -> (CGFloat?, CGFloat?) {
        guard AXIsProcessTrusted() else {
            cachedAXAnchors = nil
            return (nil, nil)
        }

        if let cached = cachedAXAnchors,
           cached.screenFrame == screenFrame,
           now.timeIntervalSince(cached.sampledAt) < 5.0 {
            return (cached.batteryX, cached.wifiX)
        }

        var foundBatteryX: CGFloat?
        var foundWifiX: CGFloat?

        let targetBundleIDs = ["com.apple.controlcenter", "com.apple.systemuiserver"]
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleID = app.bundleIdentifier, targetBundleIDs.contains(bundleID) else {
                continue
            }

            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            let extrasBar = Self.copyAXElementAttribute(appElement, attribute: kAXExtrasMenuBarAttribute)
                ?? Self.copyAXElementAttribute(appElement, attribute: kAXMenuBarAttribute)

            guard let bar = extrasBar else { continue }
            let items = Self.copyAXChildren(bar)

            for item in items {
                guard let centerX = Self.readAXElementCenterX(item),
                      centerX >= screenFrame.minX,
                      centerX <= screenFrame.maxX
                else {
                    continue
                }

                let label = [
                    Self.copyAXStringAttribute(item, attribute: kAXIdentifierAttribute),
                    Self.copyAXStringAttribute(item, attribute: kAXDescriptionAttribute),
                    Self.copyAXStringAttribute(item, attribute: kAXTitleAttribute)
                ]
                .compactMap { $0 }
                .joined(separator: " ")
                .lowercased()

                if foundBatteryX == nil && label.contains("battery") {
                    foundBatteryX = centerX
                }
                if foundWifiX == nil && (label.contains("wi-fi") || label.contains("wifi")) {
                    foundWifiX = centerX
                }
            }
        }

        cachedAXAnchors = (screenFrame, foundBatteryX, foundWifiX, now)
        return (foundBatteryX, foundWifiX)
    }

    private func detectFullScreen(
        frontmostApp: NSRunningApplication?,
        ownPID: pid_t,
        windows: [WindowInfo],
        fallbackScreen: NSScreen
    ) -> Bool {
        guard let frontmostApp else { return false }
        let frontPID = frontmostApp.processIdentifier
        if frontPID == ownPID { return false }

        let isFinder = (frontmostApp.bundleIdentifier == "com.apple.finder")
            || (frontmostApp.localizedName == "Finder")
        if isFinder { return false }

        if AXIsProcessTrusted() {
            let appElement = AXUIElementCreateApplication(frontPID)
            if let focusedWindow = Self.copyAXElementAttribute(appElement, attribute: kAXFocusedWindowAttribute),
               let isAXFullScreen = Self.copyAXBoolAttribute(focusedWindow, attribute: "AXFullScreen"),
               isAXFullScreen {
                return true
            }
        }

        guard let frontWindow = windows.first(where: { $0.isFrontmost }) else {
            return false
        }

        let targetScreen = Self.screenContaining(rect: frontWindow.appKitFrame) ?? fallbackScreen
        let targetFrame = targetScreen.frame
        return frontWindow.appKitFrame.width >= targetFrame.width * 0.98
            && frontWindow.appKitFrame.height >= targetFrame.height * 0.98
    }

    private static func quartzToAppKit(_ quartzRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: quartzRect.origin.x,
            y: primaryScreenHeight - quartzRect.origin.y - quartzRect.size.height,
            width: quartzRect.size.width,
            height: quartzRect.size.height
        )
    }

    private static func isSearchBarOwner(ownerName: String, bundleID: String?) -> Bool {
        if ownerName == "Spotlight" || ownerName == "Raycast" {
            return true
        }
        if bundleID == "com.apple.Spotlight" || bundleID == "com.raycast.macos" {
            return true
        }
        return false
    }

    private static func isFinderBackdrop(windowName: String?, frame: CGRect, screenFrame: CGRect) -> Bool {
        let trimmed = windowName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isBackdropTitle = trimmed.isEmpty || trimmed == "Desktop"
        let coversScreen = frame.width >= screenFrame.width * 0.99 && frame.height >= screenFrame.height * 0.99
        return isBackdropTitle && coversScreen
    }

    private static func screenContaining(rect: CGRect) -> NSScreen? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if let containing = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
            return containing
        }
        return NSScreen.screens.max { lhs, rhs in
            lhs.frame.intersection(rect).area < rhs.frame.intersection(rect).area
        }
    }

    // MARK: - Accessibility Helpers

    private static func copyAXElementAttribute(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let raw = value,
              CFGetTypeID(raw) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeDowncast(raw, to: AXUIElement.self)
    }

    private static func copyAXChildren(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? [AnyObject]
        else {
            return []
        }
        return array.compactMap { item in
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(ref, to: AXUIElement.self)
        }
    }

    private static func copyAXStringAttribute(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func copyAXBoolAttribute(_ element: AXUIElement, attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? Bool
    }

    private static func readAXElementCenterX(_ element: AXUIElement) -> CGFloat? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?

        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRaw = posRef,
              let sizeRaw = sizeRef,
              CFGetTypeID(posRaw) == AXValueGetTypeID(),
              CFGetTypeID(sizeRaw) == AXValueGetTypeID()
        else {
            return nil
        }

        let posValue = unsafeDowncast(posRaw, to: AXValue.self)
        let sizeValue = unsafeDowncast(sizeRaw, to: AXValue.self)

        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue, .cgPoint, &point),
              AXValueGetValue(sizeValue, .cgSize, &size)
        else {
            return nil
        }

        return point.x + size.width * 0.5
    }
}

private extension CGRect {
    var area: CGFloat {
        guard !isNull && !isEmpty else { return 0 }
        return width * height
    }
}
