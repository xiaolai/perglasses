import AppKit
import SwiftUI

/// Adaptive Liquid Glass surface using native `.glassEffect()` on macOS 26+ (which natively
/// adapts to Reduce Transparency without altering view identity) and accessible material fallback on older macOS.
struct AdaptiveGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive = false
    var tint: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.glassEffect(resolvedGlass, in: shape)
        } else {
            content.background {
                AdaptiveGlassFallbackBackground(shape: shape, tint: tint)
            }
        }
    }

    @available(iOS 26, macOS 26, *)
    private var resolvedGlass: Glass {
        let base: Glass = tint.map { .regular.tint($0) } ?? .regular
        return interactive ? base.interactive() : base
    }
}

private struct AdaptiveGlassFallbackBackground<S: InsettableShape>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let tint: Color?

    var body: some View {
        if reduceTransparency {
            shape
                .fill(tint ?? Color(nsColor: .windowBackgroundColor))
                .overlay(shape.strokeBorder(tint ?? Color(nsColor: .separatorColor), lineWidth: PerglassesTokens.borderWidth))
        } else if let tint {
            shape
                .fill(tint)
                .overlay(
                    shape.strokeBorder(
                        Color.primary.opacity(PerglassesTokens.glassFallbackBorderOpacity),
                        lineWidth: PerglassesTokens.hairlineWidth
                    )
                )
        } else {
            shape
                .fill(.ultraThinMaterial)
                .overlay(
                    shape.strokeBorder(
                        Color.primary.opacity(PerglassesTokens.glassFallbackBorderOpacity),
                        lineWidth: PerglassesTokens.hairlineWidth
                    )
                )
        }
    }
}

/// Groups sibling Liquid Glass surfaces on macOS 26/27 so they share a unified rendering pass.
struct AdaptiveGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26, macOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}
