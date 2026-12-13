import CoreGraphics

/// Layout constants describing the floating Quick Access panel window and its pinned top search bar.
public struct PanelWindowMetrics: Sendable, Equatable {
    public let width: CGFloat
    public let expandedHeight: CGFloat
    public let emptyRegionHeight: CGFloat
    public let panelWidth: CGFloat
    public let capsuleHeight: CGFloat
    public let shadowPadding: CGFloat
    public let topScreenFraction: CGFloat

    public init(
        width: CGFloat,
        expandedHeight: CGFloat,
        emptyRegionHeight: CGFloat,
        panelWidth: CGFloat,
        capsuleHeight: CGFloat,
        shadowPadding: CGFloat,
        topScreenFraction: CGFloat
    ) {
        self.width = width
        self.expandedHeight = expandedHeight
        self.emptyRegionHeight = emptyRegionHeight
        self.panelWidth = panelWidth
        self.capsuleHeight = capsuleHeight
        self.shadowPadding = shadowPadding
        self.topScreenFraction = topScreenFraction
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
    /// Computes an integral, top-anchored window frame sized to `metrics.expandedHeight`
    /// so expanding/collapsing results never hits `minY` clamping or shifts `maxY`/`minX`.
    public static func placedWindowFrame(visibleFrame: CGRect, metrics: PanelWindowMetrics) -> CGRect {
        let x = floor(visibleFrame.midX - metrics.width / 2)
        let desiredTop = floor(visibleFrame.maxY - visibleFrame.height * metrics.topScreenFraction)
        let maxAllowedTop = floor(visibleFrame.maxY + metrics.shadowPadding)
        let minAllowedTop = floor(visibleFrame.minY - metrics.shadowPadding + metrics.expandedHeight)
        let anchoredTop = max(minAllowedTop, min(desiredTop, maxAllowedTop))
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

    /// Returns true if a point at `distanceFromTop` inside the panel's content view should receive
    /// pointer events, passing clicks through below the empty search bar region when collapsed.
    public static func isInteractivePoint(
        distanceFromTop: CGFloat,
        isExpanded: Bool,
        emptyRegionHeight: CGFloat
    ) -> Bool {
        if isExpanded { return true }
        return distanceFromTop >= 0 && distanceFromTop <= emptyRegionHeight
    }
}
