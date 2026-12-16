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
        let allScreens: [ScreenGeometry]
        let windows: [WindowInfo]
        let searchBarFrame: CGRect?
        let isFullScreenActive: Bool
    }

    private struct Layer0WindowEntry {
        let pid: pid_t
        let frame: CGRect
    }

    private struct MenuBarStatusWindow {
        let name: String?
        let frame: CGRect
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

    private static let menuBarStatusOwners: Set<String> = [
        "Control Center",
        "ControlCenter",
        "SystemUIServer"
    ]

    private static let menuBarStatusBundleIDs: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.systemuiserver"
    ]

    private var cachedAXAnchors: [(screenFrame: CGRect, batteryX: CGFloat?, wifiX: CGFloat?, sampledAt: Date)] = []

    init() {}

    func sample(now: Date = Date()) -> Snapshot {
        let primaryScreen = NSScreen.screens.first
        let activeScreen = NSScreen.main ?? primaryScreen

        guard let screen = activeScreen else {
            let fallback = ScreenGeometry()
            return Snapshot(
                screen: fallback,
                allScreens: [fallback],
                windows: [],
                searchBarFrame: nil,
                isFullScreenActive: false
            )
        }

        let primaryScreenHeight = primaryScreen?.frame.height ?? screen.frame.height
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let frontmostPID = frontmostApp?.processIdentifier

        var appsByPID: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            appsByPID[app.processIdentifier] = app
        }

        let overlayRawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let sortedScreens = NSScreen.screens.sorted {
            if $0.frame.minX != $1.frame.minX {
                return $0.frame.minX < $1.frame.minX
            }
            return $0.frame.minY < $1.frame.minY
        }

        var screenPairs: [(nsScreen: NSScreen, geometry: ScreenGeometry)] = []
        screenPairs.reserveCapacity(sortedScreens.count)
        for nsScreen in sortedScreens {
            let geometry = buildScreenGeometry(
                for: nsScreen,
                primaryScreenHeight: primaryScreenHeight,
                overlayRawList: overlayRawList,
                appsByPID: appsByPID,
                now: now
            )
            screenPairs.append((nsScreen: nsScreen, geometry: geometry))
        }

        let allScreens = screenPairs.map(\.geometry)
        let screenGeometry = screenPairs.first(where: { $0.nsScreen === screen })?.geometry
            ?? screenPairs.first(where: { $0.nsScreen.frame == screen.frame })?.geometry
            ?? buildScreenGeometry(
                for: screen,
                primaryScreenHeight: primaryScreenHeight,
                overlayRawList: overlayRawList,
                appsByPID: appsByPID,
                now: now
            )

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []

        var windows: [WindowInfo] = []
        var layer0Entries: [Layer0WindowEntry] = []
        var occludingLayer0Rects: [CGRect] = []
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

            if let isOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue, !isOnScreen {
                continue
            }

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
            let windowScreen = Self.screenContaining(rect: appKitFrame) ?? screen
            let windowScreenFrame = windowScreen.frame
            if isFinder && Self.isFinderBackdrop(windowName: windowName, frame: appKitFrame, screenFrame: windowScreenFrame) {
                continue
            }

            let canOcclude = appKitFrame.width >= 80 && appKitFrame.height >= 60
            guard appKitFrame.width >= 260, appKitFrame.height >= 140 else {
                if canOcclude {
                    occludingLayer0Rects.append(appKitFrame)
                }
                continue
            }

            layer0Entries.append(Layer0WindowEntry(pid: pid, frame: appKitFrame))

            // CGWindowListCopyWindowInfo is ordered front-to-back; mark only the topmost matching window.
            let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let isFrontmost: Bool
            if !assignedFrontmost, let frontmostPID, pid == frontmostPID {
                isFrontmost = true
                assignedFrontmost = true
            } else {
                isFrontmost = false
            }

            let windowScreenGeo = screenPairs.first(where: { $0.nsScreen === windowScreen })?.geometry
                ?? screenPairs.first(where: { $0.nsScreen.frame == windowScreenFrame })?.geometry
                ?? screenGeometry

            let visibleSpan = Self.computeVisibleTopSpan(
                for: appKitFrame,
                playableFrame: windowScreenGeo.playableFrame,
                occludingRects: occludingLayer0Rects
            )
            let isLeftEdgeVisible = Self.computeEdgeVisible(
                edgeX: appKitFrame.minX,
                minY: appKitFrame.minY,
                maxY: appKitFrame.maxY,
                side: .left,
                playableFrame: windowScreenGeo.playableFrame,
                occludingRects: occludingLayer0Rects
            )
            let isRightEdgeVisible = Self.computeEdgeVisible(
                edgeX: appKitFrame.maxX,
                minY: appKitFrame.minY,
                maxY: appKitFrame.maxY,
                side: .right,
                playableFrame: windowScreenGeo.playableFrame,
                occludingRects: occludingLayer0Rects
            )

            windows.append(
                WindowInfo(
                    windowID: windowID,
                    ownerName: ownerName.isEmpty ? (appsByPID[pid]?.localizedName ?? "App") : ownerName,
                    bundleID: bundleID,
                    appKitFrame: appKitFrame,
                    isFrontmost: isFrontmost,
                    isTopEdgeVisible: visibleSpan != nil,
                    visibleTopSpanMinX: visibleSpan?.lowerBound,
                    visibleTopSpanMaxX: visibleSpan?.upperBound,
                    isLeftEdgeVisible: isLeftEdgeVisible,
                    isRightEdgeVisible: isRightEdgeVisible
                )
            )

            occludingLayer0Rects.append(appKitFrame)
        }

        let isFullScreenActive = detectFullScreen(
            frontmostApp: frontmostApp,
            ownPID: ownPID,
            windows: windows,
            layer0Entries: layer0Entries,
            activeScreen: screen,
            activeScreenMenuBarVisible: screenGeometry.isMenuBarVisible,
            activeScreenMenuBarHeight: screenGeometry.menuBarHeight,
            primaryScreenHeight: primaryScreenHeight,
            overlayRawList: overlayRawList,
            fallbackScreen: screen
        )

        return Snapshot(
            screen: screenGeometry,
            allScreens: allScreens.isEmpty ? [screenGeometry] : allScreens,
            windows: windows,
            searchBarFrame: searchBarFrame,
            isFullScreenActive: isFullScreenActive
        )
    }

    /// Single-window CoreGraphics bounds lookup for 30 Hz live perched-window tracking.
    internal static func liveWindowFrame(for windowID: UInt32) -> CGRect? {
        guard windowID != 0,
              let primaryScreenHeight = NSScreen.screens.first?.frame.height,
              let rawList = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]]
        else {
            return nil
        }

        for info in rawList {
            if let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
               number != windowID {
                continue
            }

            if let isOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue, !isOnScreen {
                return nil
            }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else {
                continue
            }

            let appKitFrame = quartzToAppKit(quartzBounds, primaryScreenHeight: primaryScreenHeight)
            guard !appKitFrame.isNull && !appKitFrame.isEmpty else {
                return nil
            }
            return appKitFrame
        }

        return nil
    }

    private func buildScreenGeometry(
        for screen: NSScreen,
        primaryScreenHeight: CGFloat,
        overlayRawList: [[String: Any]],
        appsByPID: [pid_t: NSRunningApplication],
        now: Date
    ) -> ScreenGeometry {
        let frame = screen.frame
        let visibleFrame = screen.visibleFrame

        let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
        let dockAutohide = dockDefaults?.bool(forKey: "autohide") ?? false
        let rawOrientation = dockDefaults?.string(forKey: "orientation")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let dockOrientation = (rawOrientation?.isEmpty == false ? rawOrientation! : "bottom")

        let playableFrame = Self.computePlayableFrame(
            frame: frame,
            visibleFrame: visibleFrame,
            dockAutohide: dockAutohide,
            dockOrientation: dockOrientation
        )

        let menuBarHeight = Self.computeMenuBarHeight(for: screen)
        let isMenuBarVisible = Self.detectMenuBarVisible(
            on: frame,
            primaryScreenHeight: primaryScreenHeight,
            overlayRawList: overlayRawList
        )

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

        let (batteryAnchorX, wifiAnchorX) = resolveMenuBarAnchors(
            for: frame,
            primaryScreenHeight: primaryScreenHeight,
            overlayRawList: overlayRawList,
            appsByPID: appsByPID,
            now: now
        )

        return ScreenGeometry(
            frame: frame,
            visibleFrame: visibleFrame,
            playableFrame: playableFrame,
            notchRect: notchRect,
            batteryAnchorX: batteryAnchorX,
            wifiAnchorX: wifiAnchorX,
            menuBarHeight: menuBarHeight,
            dockAutohide: dockAutohide,
            dockOrientation: dockOrientation,
            isMenuBarVisible: isMenuBarVisible
        )
    }

    private static func computePlayableFrame(
        frame: CGRect,
        visibleFrame: CGRect,
        dockAutohide: Bool,
        dockOrientation: String
    ) -> CGRect {
        var playable = visibleFrame
        guard dockAutohide else { return playable }

        let bezelMargin: CGFloat = 6
        switch dockOrientation {
        case "bottom":
            if visibleFrame.minY <= frame.minY + 2 {
                let targetMinY = frame.minY + bezelMargin
                let inset = max(0, targetMinY - playable.minY)
                playable.origin.y = targetMinY
                playable.size.height = max(0, playable.height - inset)
            }
        case "left":
            if visibleFrame.minX <= frame.minX + 2 {
                let targetMinX = frame.minX + bezelMargin
                let inset = max(0, targetMinX - playable.minX)
                playable.origin.x = targetMinX
                playable.size.width = max(0, playable.width - inset)
            }
        case "right":
            if visibleFrame.maxX >= frame.maxX - 2 {
                let targetMaxX = frame.maxX - bezelMargin
                let inset = max(0, playable.maxX - targetMaxX)
                playable.size.width = max(0, playable.width - inset)
            }
        default:
            break
        }

        return playable
    }

    private static func computeMenuBarHeight(for screen: NSScreen) -> CGFloat {
        let rawMenuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        let fallbackMenuBarHeight = screen.safeAreaInsets.top > 0
            ? screen.safeAreaInsets.top
            : NSStatusBar.system.thickness
        return rawMenuBarHeight > 0 ? rawMenuBarHeight : fallbackMenuBarHeight
    }

    private static func detectMenuBarVisible(
        on screenFrame: CGRect,
        primaryScreenHeight: CGFloat,
        overlayRawList: [[String: Any]]
    ) -> Bool {
        for info in overlayRawList {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 24 else { continue }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            guard ownerName == "Window Server" || ownerName == "WindowServer" else { continue }

            let windowName = info[kCGWindowName as String] as? String
            guard windowName == "Menubar" else { continue }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else {
                continue
            }

            let appKitFrame = quartzToAppKit(quartzBounds, primaryScreenHeight: primaryScreenHeight)
            let intersection = screenFrame.intersection(appKitFrame)
            if !intersection.isNull && intersection.width >= screenFrame.width * 0.5 && intersection.height > 0 {
                return true
            }
        }
        return false
    }

    private func resolveMenuBarAnchors(
        for screenFrame: CGRect,
        primaryScreenHeight: CGFloat,
        overlayRawList: [[String: Any]],
        appsByPID: [pid_t: NSRunningApplication],
        now: Date
    ) -> (CGFloat, CGFloat) {
        // Tier 1: Accessibility traversal (depth 3) when trusted.
        var (batteryX, wifiX) = resolveAXMenuBarAnchors(for: screenFrame, now: now)

        // Tier 2: Layer-25 ControlCenter / SystemUIServer status-item windows.
        let statusWindows = Self.collectLayer25StatusWindows(
            on: screenFrame,
            primaryScreenHeight: primaryScreenHeight,
            overlayRawList: overlayRawList,
            appsByPID: appsByPID
        )

        for statusWindow in statusWindows {
            guard let lowerName = statusWindow.name?.lowercased(), !lowerName.isEmpty else { continue }
            if batteryX == nil && lowerName.contains("battery") {
                batteryX = statusWindow.frame.midX
            }
            if wifiX == nil && (lowerName.contains("wi-fi") || lowerName.contains("wifi")) {
                wifiX = statusWindow.frame.midX
            }
        }

        // Tier 3: Zero-permission ControlCenter Preferred-Position estimator.
        if batteryX == nil || wifiX == nil {
            let estimated = Self.estimateControlCenterAnchors(
                on: screenFrame,
                statusWindows: statusWindows
            )
            batteryX = batteryX ?? estimated.batteryX
            wifiX = wifiX ?? estimated.wifiX
        }

        let clampedBatteryX = Self.clampMenuBarAnchorX(batteryX ?? (screenFrame.maxX - 108), in: screenFrame)
        let clampedWifiX = Self.clampMenuBarAnchorX(wifiX ?? (screenFrame.maxX - 142), in: screenFrame)
        return (clampedBatteryX, clampedWifiX)
    }

    private func resolveAXMenuBarAnchors(for screenFrame: CGRect, now: Date) -> (CGFloat?, CGFloat?) {
        guard AXIsProcessTrusted() else {
            cachedAXAnchors.removeAll()
            return (nil, nil)
        }

        if let cached = cachedAXAnchors.first(where: { $0.screenFrame == screenFrame }),
           now.timeIntervalSince(cached.sampledAt) < 5.0 {
            return (cached.batteryX, cached.wifiX)
        }

        var foundBatteryX: CGFloat?
        var foundWifiX: CGFloat?

        for app in NSWorkspace.shared.runningApplications {
            guard let bundleID = app.bundleIdentifier,
                  Self.menuBarStatusBundleIDs.contains(bundleID)
            else {
                continue
            }

            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            let extrasBar = Self.copyAXElementAttribute(appElement, attribute: kAXExtrasMenuBarAttribute)
                ?? Self.copyAXElementAttribute(appElement, attribute: kAXMenuBarAttribute)

            guard let bar = extrasBar else { continue }
            Self.traverseAXMenuBarAnchors(
                element: bar,
                depth: 0,
                maxDepth: 3,
                screenFrame: screenFrame,
                batteryX: &foundBatteryX,
                wifiX: &foundWifiX
            )

            if foundBatteryX != nil && foundWifiX != nil {
                break
            }
        }

        cachedAXAnchors.removeAll { $0.screenFrame == screenFrame || now.timeIntervalSince($0.sampledAt) >= 30.0 }
        cachedAXAnchors.append((screenFrame, foundBatteryX, foundWifiX, now))
        return (foundBatteryX, foundWifiX)
    }

    private static func traverseAXMenuBarAnchors(
        element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        screenFrame: CGRect,
        batteryX: inout CGFloat?,
        wifiX: inout CGFloat?
    ) {
        if batteryX != nil && wifiX != nil { return }

        if depth > 0,
           let axFrame = readAXElementFrame(element),
           axFrame.width > 0,
           axFrame.width <= 200,
           axFrame.midX >= screenFrame.minX,
           axFrame.midX <= screenFrame.maxX {
            let label = [
                copyAXStringAttribute(element, attribute: kAXIdentifierAttribute),
                copyAXStringAttribute(element, attribute: kAXDescriptionAttribute),
                copyAXStringAttribute(element, attribute: kAXTitleAttribute)
            ]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()

            if batteryX == nil && label.contains("battery") {
                batteryX = axFrame.midX
            }
            if wifiX == nil && (label.contains("wi-fi") || label.contains("wifi")) {
                wifiX = axFrame.midX
            }
        }

        guard depth < maxDepth else { return }
        for child in copyAXChildren(element) {
            traverseAXMenuBarAnchors(
                element: child,
                depth: depth + 1,
                maxDepth: maxDepth,
                screenFrame: screenFrame,
                batteryX: &batteryX,
                wifiX: &wifiX
            )
            if batteryX != nil && wifiX != nil { return }
        }
    }

    private static func collectLayer25StatusWindows(
        on screenFrame: CGRect,
        primaryScreenHeight: CGFloat,
        overlayRawList: [[String: Any]],
        appsByPID: [pid_t: NSRunningApplication]
    ) -> [MenuBarStatusWindow] {
        var results: [MenuBarStatusWindow] = []

        for info in overlayRawList {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 25 else { continue }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber).map { pid_t($0.int32Value) }
            let bundleID = pid.flatMap { appsByPID[$0]?.bundleIdentifier }

            let isMenuBarOwner = menuBarStatusOwners.contains(ownerName)
                || (bundleID.map { menuBarStatusBundleIDs.contains($0) } ?? false)
            guard isMenuBarOwner else { continue }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else {
                continue
            }

            let appKitFrame = quartzToAppKit(quartzBounds, primaryScreenHeight: primaryScreenHeight)
            guard appKitFrame.maxY >= screenFrame.maxY - 46,
                  appKitFrame.width >= 16,
                  appKitFrame.width <= 120,
                  appKitFrame.midX >= screenFrame.minX,
                  appKitFrame.midX <= screenFrame.maxX
            else {
                continue
            }

            let windowName = info[kCGWindowName as String] as? String
            results.append(MenuBarStatusWindow(name: windowName, frame: appKitFrame))
        }

        return results
    }

    private static func estimateControlCenterAnchors(
        on screenFrame: CGRect,
        statusWindows: [MenuBarStatusWindow]
    ) -> (batteryX: CGFloat, wifiX: CGFloat) {
        let ccDefaults = UserDefaults(suiteName: "com.apple.controlcenter")

        let isBatteryVisible = (ccDefaults?.object(forKey: "NSStatusItem VisibleCC Battery") as? NSNumber)?.intValue != 0
        let isWifiVisible = (ccDefaults?.object(forKey: "NSStatusItem VisibleCC WiFi") as? NSNumber)?.intValue != 0

        let batteryPref = (ccDefaults?.object(forKey: "NSStatusItem Preferred Position Battery") as? NSNumber)
            .map { CGFloat($0.doubleValue) }
        let wifiPref = (ccDefaults?.object(forKey: "NSStatusItem Preferred Position WiFi") as? NSNumber)
            .map { CGFloat($0.doubleValue) }

        var pairedBatteryX: CGFloat?
        var pairedWifiX: CGFloat?

        if statusWindows.count >= 2, let ccDict = ccDefaults?.dictionaryRepresentation() {
            let prefix = "NSStatusItem Preferred Position "
            var rankedVisibleItems: [(key: String, preferredPos: CGFloat)] = []

            for (rawKey, rawValue) in ccDict where rawKey.hasPrefix(prefix) {
                guard let number = rawValue as? NSNumber else { continue }
                let itemKey = String(rawKey.dropFirst(prefix.count))
                let visibleKey = "NSStatusItem VisibleCC \(itemKey)"
                let visible = (ccDict[visibleKey] as? NSNumber)?.intValue != 0
                if visible {
                    rankedVisibleItems.append((key: itemKey, preferredPos: CGFloat(number.doubleValue)))
                }
            }

            rankedVisibleItems.sort { $0.preferredPos < $1.preferredPos }
            let sortedWindowsRightToLeft = statusWindows.sorted { $0.frame.midX > $1.frame.midX }

            if rankedVisibleItems.count == sortedWindowsRightToLeft.count {
                for (index, item) in rankedVisibleItems.enumerated() {
                    let lowerKey = item.key.lowercased()
                    let x = sortedWindowsRightToLeft[index].frame.midX
                    if lowerKey == "battery" {
                        pairedBatteryX = x
                    } else if lowerKey == "wifi" || lowerKey == "wi-fi" {
                        pairedWifiX = x
                    }
                }
            }
        }

        let estimatedBatteryX: CGFloat
        if let pairedBatteryX {
            estimatedBatteryX = pairedBatteryX
        } else if isBatteryVisible, let batteryPref {
            estimatedBatteryX = screenFrame.maxX - (batteryPref >= 80 ? batteryPref : (92 + batteryPref * 0.5))
        } else {
            estimatedBatteryX = screenFrame.maxX - 108
        }

        let estimatedWifiX: CGFloat
        if let pairedWifiX {
            estimatedWifiX = pairedWifiX
        } else if isWifiVisible, let wifiPref {
            estimatedWifiX = screenFrame.maxX - (wifiPref >= 80 ? wifiPref : (130 + wifiPref * 0.5))
        } else {
            estimatedWifiX = screenFrame.maxX - 142
        }

        return (
            clampMenuBarAnchorX(estimatedBatteryX, in: screenFrame),
            clampMenuBarAnchorX(estimatedWifiX, in: screenFrame)
        )
    }

    private static func clampMenuBarAnchorX(_ x: CGFloat, in screenFrame: CGRect) -> CGFloat {
        let maxAllowed = screenFrame.maxX - 28
        let minAllowed = min(screenFrame.midX + 40, maxAllowed)
        return min(maxAllowed, max(minAllowed, x))
    }

    private func detectFullScreen(
        frontmostApp: NSRunningApplication?,
        ownPID: pid_t,
        windows: [WindowInfo],
        layer0Entries: [Layer0WindowEntry],
        activeScreen: NSScreen,
        activeScreenMenuBarVisible: Bool,
        activeScreenMenuBarHeight: CGFloat,
        primaryScreenHeight: CGFloat,
        overlayRawList: [[String: Any]],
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

        if frontWindow.appKitFrame.width >= targetFrame.width * 0.98
            && frontWindow.appKitFrame.height >= targetFrame.height * 0.98 {
            return true
        }

        // Notched MacBook full-screen video (e.g. Brave/Chrome/Safari) fills width and
        // height below the notch while either hiding the menu bar or isolating the Space.
        let targetMenuBarHeight = targetFrame == activeScreen.frame
            ? activeScreenMenuBarHeight
            : Self.computeMenuBarHeight(for: targetScreen)
        let notchClearance = max(targetScreen.safeAreaInsets.top, targetMenuBarHeight)

        if frontWindow.appKitFrame.width >= targetFrame.width * 0.98,
           frontWindow.appKitFrame.height >= (targetFrame.height - notchClearance) * 0.98 {
            let targetMenuBarVisible = targetFrame == activeScreen.frame
                ? activeScreenMenuBarVisible
                : Self.detectMenuBarVisible(
                    on: targetFrame,
                    primaryScreenHeight: primaryScreenHeight,
                    overlayRawList: overlayRawList
                )

            var uniqueLayer0PIDs: Set<pid_t> = []
            for entry in layer0Entries {
                let entryScreen = Self.screenContaining(rect: entry.frame) ?? fallbackScreen
                if entryScreen.frame == targetFrame {
                    uniqueLayer0PIDs.insert(entry.pid)
                }
            }

            if !targetMenuBarVisible || uniqueLayer0PIDs.count <= 1 {
                return true
            }
        }

        return false
    }

    /// Computes the widest non-occluded horizontal span along a window's top edge,
    /// clipped to `playableFrame` and subtracting higher Z-order windows that overlap its titlebar strip.
    static func computeVisibleTopSpan(
        for frame: CGRect,
        playableFrame: CGRect,
        occludingRects: [CGRect]
    ) -> ClosedRange<CGFloat>? {
        let startX = max(frame.minX + 16, playableFrame.minX + 16)
        let endX = min(frame.maxX - 16, playableFrame.maxX - 16)
        guard endX - startX >= 100 else { return nil }

        var visibleIntervals: [(CGFloat, CGFloat)] = [(startX, endX)]

        for occ in occludingRects {
            guard occ.minY <= frame.maxY + 24 && occ.maxY >= frame.maxY - 24 else {
                continue
            }

            visibleIntervals = subtractInterval(occ.minX - 6, occ.maxX + 6, from: visibleIntervals)
            if visibleIntervals.isEmpty {
                return nil
            }
        }

        guard let best = visibleIntervals.max(by: { ($0.1 - $0.0) < ($1.1 - $1.0) }),
              (best.1 - best.0) >= 100
        else {
            return nil
        }
        return best.0...best.1
    }

    /// Checks whether a window's left or right vertical edge has enough unoccluded clearance
    /// within `playableFrame` for side-edge climbing or hanging.
    internal static func computeEdgeVisible(
        edgeX: CGFloat,
        minY: CGFloat,
        maxY: CGFloat,
        side: ScreenSide,
        playableFrame: CGRect,
        occludingRects: [CGRect]
    ) -> Bool {
        let clearance = side == .left ? (edgeX - playableFrame.minX) : (playableFrame.maxX - edgeX)
        guard clearance >= 52 else { return false }

        let startY = max(minY + 24, playableFrame.minY + 24)
        let endY = min(maxY - 24, playableFrame.maxY - 24)
        guard endY - startY >= 90 else { return false }

        var visibleVertical: [(CGFloat, CGFloat)] = [(startY, endY)]

        for occ in occludingRects {
            guard occ.minX <= edgeX + 28 && occ.maxX >= edgeX - 28 else {
                continue
            }

            visibleVertical = subtractInterval(occ.minY - 6, occ.maxY + 6, from: visibleVertical)
            if visibleVertical.isEmpty {
                return false
            }
        }

        return visibleVertical.contains { ($0.1 - $0.0) >= 90 }
    }

    private static func subtractInterval(
        _ cutMin: CGFloat,
        _ cutMax: CGFloat,
        from intervals: [(CGFloat, CGFloat)]
    ) -> [(CGFloat, CGFloat)] {
        var nextIntervals: [(CGFloat, CGFloat)] = []
        nextIntervals.reserveCapacity(intervals.count + 1)

        for (intervalMin, intervalMax) in intervals {
            if cutMax <= intervalMin || cutMin >= intervalMax {
                nextIntervals.append((intervalMin, intervalMax))
                continue
            }
            if cutMin > intervalMin {
                nextIntervals.append((intervalMin, cutMin))
            }
            if cutMax < intervalMax {
                nextIntervals.append((cutMax, intervalMax))
            }
        }

        return nextIntervals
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

    private static func readAXElementFrame(_ element: AXUIElement) -> CGRect? {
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

        return CGRect(origin: point, size: size)
    }
}

private extension CGRect {
    var area: CGFloat {
        guard !isNull && !isEmpty else { return 0 }
        return width * height
    }
}
