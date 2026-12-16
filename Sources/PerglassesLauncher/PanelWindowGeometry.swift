import CoreGraphics

/// Layout constants describing the floating Quick Access panel window and its pinned top search bar.
public struct PanelWindowMetrics: Sendable, Equatable {
    public let width: CGFloat
    public let expandedHeight: CGFloat
    public let panelWidth: CGFloat
    public let capsuleHeight: CGFloat
    public let shadowPadding: CGFloat
    public let topScreenFraction: CGFloat

    public init(
        width: CGFloat,
        expandedHeight: CGFloat,
        panelWidth: CGFloat,
        capsuleHeight: CGFloat,
        shadowPadding: CGFloat,
        topScreenFraction: CGFloat
    ) {
        self.width = width
        self.expandedHeight = expandedHeight
        self.panelWidth = panelWidth
        self.capsuleHeight = capsuleHeight
        self.shadowPadding = shadowPadding
        self.topScreenFraction = topScreenFraction
    }
}

/// Shared by SwiftUI layout, AppKit hit testing and geometry tests. Coordinates start at
/// the top left of the painted panel, inside the transparent shadow allowance.
public enum PanelLayout {
    public static let width: CGFloat = 780
    public static let capsuleHeight: CGFloat = 52
    public static let orbGap: CGFloat = 8
    public static let resultsGap: CGFloat = 10
    public static let expandedHeight: CGFloat = 480
    public static let cornerRadius: CGFloat = 18
    public static let headerHorizontalPadding: CGFloat = 18
    public static let headerSpacing: CGFloat = 10
    public static let headerIconBoxWidth: CGFloat = 24
    public static let footerHeight: CGFloat = 30
    public static let rowMinHeight: CGFloat = 52
    public static let capsuleDragInset: CGFloat = 8
    public static let cardDragInset: CGFloat = 6

    public static func resultsHeight(for visibleHeight: CGFloat) -> CGFloat {
        let minimum = max(2 * cornerRadius, footerHeight + rowMinHeight)
        return max(minimum, min(visibleHeight, expandedHeight) - capsuleHeight - resultsGap)
    }

    public static func hitRegion(at point: CGPoint, rtl: Bool, scopeCount: Int,
                                 cardHeight: CGFloat?, controlHit: Bool) -> PanelWindowGeometry.Region {
        let p = CGPoint(x: rtl ? width - point.x : point.x, y: point.y)
        let stride = capsuleHeight + orbGap
        let capsuleWidth = width - CGFloat(scopeCount) * stride
        if p.y < capsuleHeight {
            if p.x >= capsuleWidth {
                for index in 0..<scopeCount {
                    let left = capsuleWidth + orbGap + CGFloat(index) * stride
                    if hypot(p.x - left - capsuleHeight / 2, p.y - capsuleHeight / 2) <= capsuleHeight / 2 {
                        return .content
                    }
                }
                return .outside
            }
            let rect = CGRect(x: 0, y: 0, width: capsuleWidth, height: capsuleHeight)
            let region = PanelWindowGeometry.region(at: p, in: rect, radius: capsuleHeight / 2,
                horizontalInset: headerHorizontalPadding, verticalInset: capsuleDragInset)
            guard region != .outside else { return .outside }
            if controlHit { return .content }
            // The decorative icon and the gap before the field or browse chip are draggable.
            if p.x < headerHorizontalPadding + headerIconBoxWidth + headerSpacing { return .drag }
            return region
        }
        guard let cardHeight else { return .outside }
        let rect = CGRect(x: 0, y: capsuleHeight + resultsGap, width: width, height: cardHeight)
        let region = PanelWindowGeometry.region(at: p, in: rect, radius: cornerRadius,
                                                horizontalInset: cardDragInset, verticalInset: cardDragInset)
        return controlHit && region == .drag ? .content : region
    }
}

/// Pure, deterministic geometry for the Quick Access floating panel.
///
/// The panel keeps a constant `expandedHeight` frame from initial presentation across
/// empty -> first-character -> multi-row results -> cleared transitions so AppKit never
/// mutates `NSWindow.frame` (avoiding bottom-left origin shifts and WindowServer backing-store
/// reallocation jumps), while transparent hit-testing passes clicks through below the header
/// whenever results are collapsed.
public enum PanelWindowGeometry {
    public enum Region { case outside, drag, content }

    public static func region(at point: CGPoint, in rect: CGRect, radius: CGFloat,
                              horizontalInset: CGFloat, verticalInset: CGFloat) -> Region {
        guard !rect.isEmpty, rect.size.width > 0, rect.size.height > 0,
              rect.width.isFinite, rect.height.isFinite, rect.contains(point) else { return .outside }
        let radius = max(0, min(radius, rect.width / 2, rect.height / 2))
        let outline = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        guard outline.contains(point) else { return .outside }
        return rect.insetBy(dx: horizontalInset, dy: verticalInset).contains(point) ? .content : .drag
    }

    /// Keep the header in place whenever the visible content fits. Ignore the transparent backing
    /// below it, including the shadow. On a short display prioritize the header.
    public static func fittingContent(in frame: CGRect, visibleFrame: CGRect,
                                      contentHeight: CGFloat, shadowPadding: CGFloat) -> CGRect {
        let top = frame.maxY - shadowPadding
        let target = min(visibleFrame.maxY, max(top, visibleFrame.minY + contentHeight))
        // Only the painted width counts. On narrower displays let either edge be reached.
        let left = visibleFrame.minX - shadowPadding
        let right = visibleFrame.maxX + shadowPadding - frame.width
        let x = min(max(frame.minX, min(left, right)), max(left, right))
        return frame.offsetBy(dx: x - frame.minX, dy: target - top)
    }

    /// Computes an integral, top-anchored window frame sized to `metrics.expandedHeight`
    /// so expanding/collapsing results never hits `minY` clamping or shifts `maxY`/`minX`.
    public static func placedWindowFrame(visibleFrame: CGRect, metrics: PanelWindowMetrics) -> CGRect {
        let x = floor(visibleFrame.midX - metrics.width / 2)
        let desiredTop = floor(visibleFrame.maxY - visibleFrame.height * metrics.topScreenFraction)
        let maxAllowedTop = floor(visibleFrame.maxY + metrics.shadowPadding)
        let minAllowedTop = floor(visibleFrame.minY - metrics.shadowPadding + metrics.expandedHeight)
        let anchoredTop = min(maxAllowedTop, max(desiredTop, minAllowedTop))
        let y = anchoredTop - metrics.expandedHeight
        return CGRect(x: x, y: y, width: metrics.width, height: metrics.expandedHeight)
    }

    /// Screen-space frame (AppKit bottom-left coordinates) of the pinned top search bar (`headerRow`).
    public static func headerRectInScreen(windowFrame: CGRect, metrics: PanelWindowMetrics) -> CGRect {
        let headerMaxY = windowFrame.maxY - metrics.shadowPadding
        let headerMinY = headerMaxY - metrics.capsuleHeight
        let headerMinX = windowFrame.minX + metrics.shadowPadding
        return CGRect(x: headerMinX, y: headerMinY, width: metrics.panelWidth, height: metrics.capsuleHeight)
    }

    /// The display a saved origin belongs to: the one containing its painted header center, or the
    /// nearest/most-overlapping display if that display is no longer present.
    public static func screenIndex(forSavedOrigin savedOrigin: CGPoint,
                                   screens: [(frame: CGRect, visibleFrame: CGRect)],
                                   metrics: PanelWindowMetrics) -> Int? {
        guard let first = screens.first, savedOrigin.x.isFinite, savedOrigin.y.isFinite else { return nil }
        let saved = CGRect(origin: savedOrigin,
                           size: CGSize(width: metrics.width, height: metrics.expandedHeight))
        let header = headerRectInScreen(windowFrame: saved, metrics: metrics)
        let anchor = CGPoint(x: header.midX, y: header.midY)
        func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let shared = a.intersection(b)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        func distanceSquared(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let dx = max(0, max(a.minX - b.maxX, b.minX - a.maxX))
            let dy = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
            return dx * dx + dy * dy
        }
        if let containing = screens.firstIndex(where: { $0.frame.contains(anchor) }) {
            return containing
        }
        var best = 0
        var bestOverlap = overlap(header, first.frame)
        var bestDistance = distanceSquared(header, first.frame)
        for candidate in screens.indices.dropFirst() {
            let shared = overlap(header, screens[candidate].frame)
            let distance = distanceSquared(header, screens[candidate].frame)
            if shared > bestOverlap || (shared == bestOverlap && distance < bestDistance) {
                best = candidate
                bestOverlap = shared
                bestDistance = distance
            }
        }
        return best
    }

    /// Restores a saved window origin on the display it belonged to, clamped so the whole painted
    /// panel stays inside that display's visible frame. Returns nil when there are no displays.
    public static func restoredWindowFrame(savedOrigin: CGPoint,
                                           screens: [(frame: CGRect, visibleFrame: CGRect)],
                                           metrics: PanelWindowMetrics,
                                           contentHeight: CGFloat) -> CGRect? {
        guard let index = screenIndex(forSavedOrigin: savedOrigin, screens: screens, metrics: metrics) else {
            return nil
        }
        let saved = CGRect(origin: savedOrigin,
                           size: CGSize(width: metrics.width, height: metrics.expandedHeight))
        return fittingContent(in: saved, visibleFrame: screens[index].visibleFrame,
                              contentHeight: contentHeight, shadowPadding: metrics.shadowPadding)
    }
}
