import Foundation
import CoreGraphics
import MacAndChibiCore

/// Universal, metadata-driven screen & surface layout calculator.
/// Handles notched & non-notched displays, fixed & auto-hide rising Docks (S33),
/// hidden menu bars, and asymmetric or negative-coordinate multi-monitor geometries
/// across any CharacterPack and scale (`48pt...128pt`).
public struct LayoutMetrics: Sendable {
    public let characterSize: CGFloat
    public let screen: ScreenGeometry
    public let allScreens: [ScreenGeometry]
    public let spriteMetrics: SpriteMetrics

    public init(
        characterSize: CGFloat,
        screen: ScreenGeometry,
        allScreens: [ScreenGeometry]? = nil,
        spriteMetrics: SpriteMetrics = SpriteMetrics()
    ) {
        self.characterSize = characterSize
        self.screen = screen
        if let allScreens, !allScreens.isEmpty {
            self.allScreens = allScreens
        } else {
            self.allScreens = [screen]
        }
        self.spriteMetrics = spriteMetrics
    }

    // MARK: - Multi-Monitor Resolution

    /// Returns the display containing `point`, or the nearest display if `point` lies outside all frames.
    /// Works identically for negative-coordinate and asymmetrically stacked displays.
    public func activeScreen(for point: CGPoint, in world: WorldState) -> ScreenGeometry {
        activeScreen(for: point, screens: world.allScreens, fallback: world.screen)
    }

    public func activeScreen(for point: CGPoint) -> ScreenGeometry {
        activeScreen(for: point, screens: allScreens, fallback: screen)
    }

    private func activeScreen(
        for point: CGPoint,
        screens: [ScreenGeometry],
        fallback: ScreenGeometry
    ) -> ScreenGeometry {
        let candidates = screens.isEmpty ? [fallback] : screens
        if let exact = candidates.first(where: { $0.frame.contains(point) }) {
            return exact
        }
        if let inclusive = candidates.first(where: {
            point.x >= $0.frame.minX && point.x <= $0.frame.maxX
                && point.y >= $0.frame.minY && point.y <= $0.frame.maxY
        }) {
            return inclusive
        }
        var bestScreen = fallback
        var bestScore = CGFloat.greatestFiniteMagnitude
        for candidate in candidates {
            let f = candidate.frame
            let dx = max(f.minX - point.x, 0, point.x - f.maxX)
            let dy = max(f.minY - point.y, 0, point.y - f.maxY)
            let distSq = dx * dx + dy * dy
            if distSq < bestScore {
                bestScore = distSq
                bestScreen = candidate
            }
        }
        return bestScreen
    }

    /// Computes the contiguous playable horizontal span across all side-by-side displays
    /// reachable from `point` whose vertical bands overlap.
    public func horizontalSpan(for point: CGPoint, in world: WorldState) -> (minX: CGFloat, maxX: CGFloat) {
        horizontalSpan(for: point, screens: world.allScreens, fallback: world.screen)
    }

    public func horizontalSpan(for point: CGPoint) -> (minX: CGFloat, maxX: CGFloat) {
        horizontalSpan(for: point, screens: allScreens, fallback: screen)
    }

    private func horizontalSpan(
        for point: CGPoint,
        screens: [ScreenGeometry],
        fallback: ScreenGeometry
    ) -> (minX: CGFloat, maxX: CGFloat) {
        let candidates = screens.isEmpty ? [fallback] : screens
        let anchor = activeScreen(for: point, screens: candidates, fallback: fallback)

        func yBandsOverlap(_ a: ScreenGeometry, _ b: ScreenGeometry) -> Bool {
            min(a.frame.maxY, b.frame.maxY) > max(a.frame.minY, b.frame.minY)
        }

        func areHorizontallyAdjacent(_ a: ScreenGeometry, _ b: ScreenGeometry) -> Bool {
            guard yBandsOverlap(a, b) else { return false }
            let touchesRight = abs(a.frame.maxX - b.frame.minX) <= 8
            let touchesLeft = abs(b.frame.maxX - a.frame.minX) <= 8
            return touchesRight || touchesLeft || a.frame.intersects(b.frame)
        }

        // BFS across horizontally contiguous displays so negative coordinates and stacked monitors
        // never confuse left/right adjacency.
        var visited = Set<Int>()
        guard let startIdx = candidates.firstIndex(of: anchor) else {
            return (anchor.playableFrame.minX, anchor.playableFrame.maxX)
        }

        var queue: [Int] = [startIdx]
        visited.insert(startIdx)
        var minX = anchor.playableFrame.minX
        var maxX = anchor.playableFrame.maxX

        var head = 0
        while head < queue.count {
            let currentIdx = queue[head]
            head += 1
            let current = candidates[currentIdx]

            for (idx, candidate) in candidates.enumerated() where !visited.contains(idx) {
                if areHorizontallyAdjacent(current, candidate) {
                    visited.insert(idx)
                    queue.append(idx)
                    minX = min(minX, candidate.playableFrame.minX)
                    maxX = max(maxX, candidate.playableFrame.maxX)
                }
            }
        }

        return (minX, maxX)
    }

    /// Returns `true` when `point` lies inside at least one connected display frame (within `margin`).
    public func isWithinAnyScreen(_ point: CGPoint, margin: CGFloat = 2, in world: WorldState) -> Bool {
        world.allScreens.contains { screen in
            let f = screen.frame
            return point.x >= f.minX - margin && point.x <= f.maxX + margin
                && point.y >= f.minY - margin && point.y <= f.maxY + margin
        }
    }

    // MARK: - Floor, Rising Auto-Hide Dock (S33) & Horizontal Clamping

    /// Computes the grounded floor Y for `point` on `targetScreen`.
    /// When a bottom auto-hide Dock is currently risen underneath `point`, elevates the floor
    /// smoothly to `max(playableFrame.minY, risingDockFrame.maxY)`.
    public func floorY(for point: CGPoint, in targetScreen: ScreenGeometry) -> CGFloat {
        var floor = targetScreen.playableFrame.minY
        if let dockFrame = targetScreen.risingDockFrame,
           !dockFrame.isNull,
           !dockFrame.isEmpty,
           targetScreen.dockOrientation.lowercased() == "bottom",
           point.x >= dockFrame.minX && point.x <= dockFrame.maxX {
            floor = max(floor, dockFrame.maxY)
        }
        return floor
    }

    /// Clamps an X coordinate to the contiguous horizontal span containing `point`,
    /// also respecting any risen left/right auto-hide Dock on the occupied display.
    public func clampX(_ x: CGFloat, for point: CGPoint, in world: WorldState) -> CGFloat {
        let span = horizontalSpan(for: point, in: world)
        let current = activeScreen(for: point, in: world)
        var leftBound = span.minX
        var rightBound = span.maxX
        applySideRisingDockBounds(
            screen: current,
            atY: point.y,
            minX: &leftBound,
            maxX: &rightBound
        )
        let halfW = characterSize * 0.5
        let minX = leftBound + halfW
        let maxX = rightBound - halfW
        guard minX <= maxX else { return (leftBound + rightBound) * 0.5 }
        return min(max(x, minX), maxX)
    }

    /// Clamps an X coordinate within a single display's playable width.
    public func clampX(_ x: CGFloat, in targetScreen: ScreenGeometry) -> CGFloat {
        let playable = targetScreen.playableFrame
        let halfW = characterSize * 0.5
        let minX = playable.minX + halfW
        let maxX = playable.maxX - halfW
        guard minX <= maxX else { return playable.midX }
        return min(max(x, minX), maxX)
    }

    private func applySideRisingDockBounds(
        screen targetScreen: ScreenGeometry,
        atY y: CGFloat,
        minX: inout CGFloat,
        maxX: inout CGFloat
    ) {
        guard let dockFrame = targetScreen.risingDockFrame,
              !dockFrame.isNull,
              !dockFrame.isEmpty else {
            return
        }
        guard y + characterSize >= dockFrame.minY && y <= dockFrame.maxY else {
            return
        }
        switch targetScreen.dockOrientation.lowercased() {
        case "left":
            minX = max(minX, dockFrame.maxX)
        case "right":
            maxX = min(maxX, dockFrame.minX)
        default:
            break
        }
    }

    // MARK: - Flush Wall Contact & Anchor Targets

    /// Exact character center X for 0px flush contact against the outer left/right screen edge
    /// (or side Dock boundary) using normalized `SpriteMetrics` for any pack and scale.
    public func wallFlushX(
        side: ScreenSide,
        at point: CGPoint,
        metrics: SpriteMetrics? = nil,
        in world: WorldState
    ) -> CGFloat {
        let resolvedMetrics = metrics ?? spriteMetrics
        let span = horizontalSpan(for: point, in: world)
        let offset = resolvedMetrics.contactOffsetFromCenter(facingRight: side == .right) * characterSize
        return side == .left ? (span.minX + offset) : (span.maxX - offset)
    }

    /// Exact character center X for 0px flush contact against a window's outer left/right vertical edge.
    public func windowClimbAnchorX(
        for window: WindowInfo,
        side: ScreenSide,
        metrics: SpriteMetrics? = nil,
        in world: WorldState
    ) -> CGFloat {
        let resolvedMetrics = metrics ?? spriteMetrics
        let wf = window.appKitFrame
        // When climbing the window's left edge, the character faces right into the window;
        // when climbing the right edge, the character faces left into the window.
        let facingRight = (side == .left)
        let offset = resolvedMetrics.contactOffsetFromCenter(facingRight: facingRight) * characterSize
        let rawX = (side == .left) ? (wf.minX - offset) : (wf.maxX + offset)
        let span = horizontalSpan(for: CGPoint(x: wf.midX, y: wf.midY), in: world)
        let minAllowed = span.minX + offset
        let maxAllowed = span.maxX - offset
        guard minAllowed <= maxAllowed else { return (span.minX + span.maxX) * 0.5 }
        return min(max(rawX, minAllowed), maxAllowed)
    }

    /// Top-aligned flush target directly under a MacBook hardware notch (0px gap).
    public func notchPeekTarget(
        notch: CGRect,
        screen targetScreen: ScreenGeometry,
        metrics: SpriteMetrics? = nil
    ) -> CGPoint {
        let playable = targetScreen.playableFrame
        let minNotchX = notch.minX + characterSize * 0.35
        let maxNotchX = notch.maxX - characterSize * 0.35
        let x: CGFloat
        if minNotchX <= maxNotchX {
            x = min(max(notch.midX, minNotchX), maxNotchX)
        } else {
            x = clampX(notch.midX, in: targetScreen)
        }
        let topRatio: CGFloat
        if let metrics, metrics.isTopAnchored {
            topRatio = min(max(metrics.visualTopRatio, 0.5), 1.0)
        } else {
            topRatio = 1.0
        }
        let y = notch.minY - characterSize * topRatio
        return CGPoint(x: x, y: max(playable.minY, y))
    }

    /// Top-aligned hang target below the menu bar (or top display bezel if menu bar is hidden)
    /// for an explicit horizontal X coordinate.
    public func menuBarHangTarget(
        x: CGFloat,
        screen targetScreen: ScreenGeometry,
        metrics: SpriteMetrics? = nil
    ) -> CGPoint {
        let playable = targetScreen.playableFrame
        let topEdgeY = targetScreen.isMenuBarVisible ? playable.maxY : max(playable.maxY, targetScreen.frame.maxY)
        let topRatio: CGFloat
        if let metrics, metrics.isTopAnchored {
            topRatio = min(max(metrics.visualTopRatio, 0.5), 1.0)
        } else {
            topRatio = 1.0
        }
        let clampedX = clampX(x, in: targetScreen)
        let targetY = max(playable.minY, topEdgeY - characterSize * topRatio)
        return CGPoint(x: clampedX, y: targetY)
    }

    /// Top-aligned hang target aligned beneath the Battery or Wi-Fi menu bar icon.
    public func menuBarHangTarget(
        anchor: MenuBarAnchor,
        screen targetScreen: ScreenGeometry,
        metrics: SpriteMetrics? = nil
    ) -> CGPoint {
        let rawX: CGFloat
        switch anchor {
        case .batteryIcon:
            rawX = targetScreen.batteryAnchorX
        case .wifiIcon:
            rawX = targetScreen.wifiAnchorX
        }
        return menuBarHangTarget(x: rawX, screen: targetScreen, metrics: metrics)
    }

    /// Rooftop perch Y coordinate clamped below the menu bar clearance ceiling.
    public func windowPerchY(for window: WindowInfo, screen targetScreen: ScreenGeometry) -> CGFloat {
        let playable = targetScreen.playableFrame
        let topLimit = max(playable.minY, playable.maxY - 40)
        return min(max(window.appKitFrame.maxY, playable.minY), topLimit)
    }

    /// Preferred rooftop perch target on a visible window, respecting traffic-light clearance
    /// and Z-order non-occluded top spans.
    public func windowPerchTarget(for window: WindowInfo, screen targetScreen: ScreenGeometry) -> CGPoint {
        let frame = window.appKitFrame
        let halfW = characterSize * 0.5
        let preferredX = frame.minX + frame.width * 0.68
        let rawX: CGFloat

        if let spanMin = window.visibleTopSpanMinX,
           let spanMax = window.visibleTopSpanMaxX,
           spanMin <= spanMax {
            let includesLeftEdge = spanMin <= frame.minX + 4
            let spanLeft = spanMin + halfW * 0.5
            let spanRight = spanMax - halfW * 0.5
            let trafficLightSafe = frame.minX + max(frame.width * 0.38, 76)
            let lowerBound = includesLeftEdge ? max(spanLeft, min(trafficLightSafe, spanRight)) : spanLeft
            let upperBound = max(lowerBound, spanRight)
            rawX = min(max(preferredX, lowerBound), upperBound)
        } else {
            let safeLeft = frame.minX + max(frame.width * 0.38, 76)
            let upperBound = frame.maxX - halfW - 8
            let lowerBound = min(safeLeft, upperBound)
            rawX = min(max(preferredX, lowerBound), max(lowerBound, upperBound))
        }

        let clampedX = clampX(rawX, in: targetScreen)
        let clampedY = windowPerchY(for: window, screen: targetScreen)
        return CGPoint(x: clampedX, y: clampedY)
    }

    /// Flush target for peeking from the left or right vertical side edge of a visible window.
    public func windowSideEdgeTarget(
        for window: WindowInfo,
        side: ScreenSide,
        metrics: SpriteMetrics? = nil,
        in world: WorldState
    ) -> CGPoint {
        let wf = window.appKitFrame
        let winScreen = activeScreen(for: CGPoint(x: wf.midX, y: wf.midY), in: world)
        let playable = winScreen.playableFrame
        let resolvedMetrics = metrics ?? spriteMetrics
        let offset = resolvedMetrics.contactOffsetFromCenter(facingRight: side == .left) * characterSize
        let rawX: CGFloat = (side == .left) ? (wf.minX - offset) : (wf.maxX + offset)
        let targetX = clampX(rawX, for: CGPoint(x: wf.midX, y: wf.midY), in: world)
        let rawY = wf.minY + wf.height * 0.62 - characterSize * 0.5
        let maxY = max(playable.minY, playable.maxY - characterSize)
        let targetY = min(max(rawY, playable.minY), maxY)
        return CGPoint(x: targetX, y: targetY)
    }

    /// Side-hang target adjacent to a floating Spotlight / Raycast search bar.
    public func searchBarSideTarget(
        for rect: CGRect,
        screen targetScreen: ScreenGeometry,
        metrics: SpriteMetrics? = nil
    ) -> (point: CGPoint, facingRight: Bool) {
        let playable = targetScreen.playableFrame
        let preferRight = (rect.maxX + characterSize <= playable.maxX)
        let resolvedMetrics = metrics ?? spriteMetrics
        let offset = resolvedMetrics.contactOffsetFromCenter(facingRight: !preferRight) * characterSize
        let rawX: CGFloat
        let facingRight: Bool
        if preferRight {
            rawX = rect.maxX + max(offset, characterSize * 0.24)
            facingRight = false
        } else {
            rawX = rect.minX - max(offset, characterSize * 0.24)
            facingRight = true
        }
        let targetX = clampX(rawX, in: targetScreen)
        let maxY = max(playable.minY, playable.maxY - characterSize)
        let targetY = min(max(rect.maxY - characterSize * 0.72, playable.minY), maxY)
        return (CGPoint(x: targetX, y: targetY), facingRight)
    }

    /// Calm bottom corner target used for quiet call/meeting mode.
    /// Picks the nearer bottom corner (preferring bottom-right when centered) and faces inward.
    public func cornerQuietTarget(
        currentPosition: CGPoint,
        in targetScreen: ScreenGeometry
    ) -> (point: CGPoint, facingRight: Bool) {
        let playable = targetScreen.playableFrame
        let halfW = characterSize * 0.5
        let margin = min(22, max(8, playable.width * 0.03))
        let leftCornerX = min(playable.midX, playable.minX + halfW + margin)
        let rightCornerX = max(playable.midX, playable.maxX - halfW - margin)

        let chooseLeft = currentPosition.x < playable.midX - 40
        let targetX = chooseLeft ? leftCornerX : rightCornerX
        let probe = CGPoint(x: targetX, y: playable.minY)
        let targetY = floorY(for: probe, in: targetScreen)
        // Face inward toward the display center.
        let facingRight = chooseLeft
        return (CGPoint(x: targetX, y: targetY), facingRight)
    }
}
