import AppKit
import SwiftUI

/// Native Apple Liquid Glass helpers for macOS 26/27+ with clean semantic
/// fallbacks for macOS 13–15.
extension View {
    /// Applies a genuine Apple Liquid Glass card surface on macOS 26+.
    @ViewBuilder
    func silowellGlassCard(
        cornerRadius: CGFloat = 14,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            if let tint {
                self.glassEffect(
                    interactive ? .regular.tint(tint).interactive() : .regular.tint(tint),
                    in: shape
                )
            } else {
                self.glassEffect(
                    interactive ? .regular.interactive() : .regular,
                    in: shape
                )
            }
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
        }
    }

    /// Applies a genuine Apple Liquid Glass capsule surface on macOS 26+.
    @ViewBuilder
    func silowellGlassCapsule(
        interactive: Bool = true,
        tint: Color? = nil
    ) -> some View {
        if #available(macOS 26.0, *) {
            if let tint {
                self.glassEffect(
                    interactive ? .regular.tint(tint).interactive() : .regular.tint(tint),
                    in: Capsule()
                )
            } else {
                self.glassEffect(
                    interactive ? .regular.interactive() : .regular,
                    in: Capsule()
                )
            }
        } else {
            self
                .background(.regularMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
        }
    }

    /// Applies Apple's native Liquid Glass button style on macOS 26+.
    @ViewBuilder
    func silowellGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }

    /// Explicitly disables macOS 26/27's automatic scroll edge blur pocket so
    /// scroll content moves cleanly across the shared window glass backdrop.
    @ViewBuilder
    func silowellScrollEdgeEffect() -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }
}

/// Native window backdrop using Apple's translucent sidebar/window vibrancy.
struct SiloWellGlassWindowBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

/// Adaptive semantic Liquid Glass palette replacing the old warm paper colors.
enum SilowellGlassPalette {
    static let primaryText = Color.primary.opacity(0.92)
    static let secondaryText = Color.primary.opacity(0.72)
    static let placeholder = Color.primary.opacity(0.54)
    static let separator = Color(nsColor: .separatorColor)
    static let accent = Color.accentColor
    static let destructive = Color(nsColor: .systemRed)
    static let subtleFill = Color.primary.opacity(0.055)
    static let cardFill = Color(nsColor: .controlBackgroundColor).opacity(0.55)
}

/// Unified Liquid Glass search field whose placeholder uses consistent muted
/// styling and smoothly fades out on focus.
struct EditorialSearchField: View {
    let placeholder: String
    @Binding var text: String
    var height: CGFloat = 36
    var clearAccessibilityLabel: String = "Clear search"
    var accessibilityIdentifier: String = ""
    var useCommandF: Bool = false

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsPlaceholder: Bool {
        text.isEmpty && !isFocused
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isFocused ? Color.primary.opacity(0.88) : Color.primary.opacity(0.62))

            ZStack(alignment: .leading) {
                Text(placeholder)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.primary.opacity(0.52))
                    .opacity(showsPlaceholder ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showsPlaceholder)
                    .allowsHitTesting(false)

                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.primary.opacity(0.92))
                    .focused($isFocused)
                    .accessibilityLabel(placeholder)
                    .accessibilityIdentifier(accessibilityIdentifier)
                    .modifier(OptionalSearchShortcutModifier(enabled: useCommandF))
            }

            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.primary.opacity(0.58))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 6))
                .accessibilityLabel(clearAccessibilityLabel)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: height)
        .silowellGlassCard(cornerRadius: 10, interactive: false)
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.white.opacity(0.55) : (isHovered ? Color.white.opacity(0.32) : Color.clear),
                    lineWidth: isFocused ? 1.1 : 0.8
                )
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isFocused)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

private struct OptionalSearchShortcutModifier: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.keyboardShortcut("f", modifiers: [.command])
        } else {
            content
        }
    }
}

/// ScrollView with a sleek 4pt floating Liquid Glass scrollbar on the RIGHT edge
/// and macOS's wide native NSScroller completely hidden.
/// Uses an isolated ObservableObject for thumb position so scrolling NEVER
/// invalidates or rebuilds the scrollable content closure.
struct SiloWellThinScrollView<Content: View>: View {
    let dynamicTrailingGutter: CGFloat
    let onScrollOffsetChange: ((CGFloat) -> Void)?
    @ViewBuilder let content: () -> Content

    @StateObject private var thumbModel = ScrollThumbModel()
    @State private var isHovered = false
    @State private var isScrollable = false

    init(
        dynamicTrailingGutter: CGFloat = 0,
        onScrollOffsetChange: ((CGFloat) -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.dynamicTrailingGutter = dynamicTrailingGutter
        self.onScrollOffsetChange = onScrollOffsetChange
        self.content = content
    }

    var body: some View {
        if #available(macOS 15.0, *) {
            ScrollView {
                ZStack(alignment: .topLeading) {
                    HideNativeScrollerBridge()
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                    content()
                        .padding(.trailing, isScrollable ? dynamicTrailingGutter : 0)
                }
            }
            .scrollIndicators(.hidden)
            .silowellScrollEdgeEffect()
            .onScrollGeometryChange(for: ScrollMetrics.self) { geo in
                ScrollMetrics(
                    offsetY: geo.contentOffset.y,
                    contentHeight: max(1, geo.contentSize.height),
                    containerHeight: max(1, geo.containerSize.height)
                )
            } action: { oldMetrics, metrics in
                thumbModel.update(metrics)
                if let onScrollOffsetChange, abs(metrics.offsetY - oldMetrics.offsetY) > 1 {
                    onScrollOffsetChange(metrics.offsetY)
                }
                if dynamicTrailingGutter > 0 {
                    let needed = metrics.contentHeight > metrics.containerHeight + 2
                    if needed != isScrollable {
                        isScrollable = needed
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                ScrollThumbOverlay(model: thumbModel, isHovered: isHovered)
                    .allowsHitTesting(false)
            }
            .onHover { isHovered = $0 }
        } else {
            ScrollView {
                content()
            }
        }
    }
}

@MainActor
private final class ScrollThumbModel: ObservableObject {
    @Published var metrics = ScrollMetrics(offsetY: 0, contentHeight: 1, containerHeight: 1)

    func update(_ newMetrics: ScrollMetrics) {
        if metrics != newMetrics {
            metrics = newMetrics
        }
    }
}

private struct ScrollThumbOverlay: View {
    @ObservedObject var model: ScrollThumbModel
    let isHovered: Bool

    var body: some View {
        let metrics = model.metrics
        if metrics.contentHeight > metrics.containerHeight + 2 {
            GeometryReader { proxy in
                let trackHeight = max(24, proxy.size.height - 12)
                let visibleRatio = min(1, max(0.08, metrics.containerHeight / metrics.contentHeight))
                let thumbHeight = max(28, trackHeight * visibleRatio)
                let maxOffset = max(1, metrics.contentHeight - metrics.containerHeight)
                let progress = min(1, max(0, metrics.offsetY / maxOffset))
                let thumbY = 6 + progress * max(0, trackHeight - thumbHeight)

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Capsule()
                        .fill(Color.white.opacity(isHovered ? 0.56 : 0.34))
                        .frame(width: isHovered ? 5 : 3.5, height: thumbHeight)
                        .padding(.trailing, 3)
                        .padding(.top, thumbY)
                        .animation(.easeOut(duration: 0.14), value: isHovered)
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
            }
        }
    }
}

private struct HideNativeScrollerBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> ScrollerHidingView {
        ScrollerHidingView()
    }

    func updateNSView(_ nsView: ScrollerHidingView, context: Context) {}
}

private final class ScrollerHidingView: NSView {
    private var scrollerObservation: NSKeyValueObservation?
    private weak var observedScrollView: NSScrollView?

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        hideEnclosingScrollers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hideEnclosingScrollers()
        DispatchQueue.main.async { [weak self] in
            self?.hideEnclosingScrollers()
        }
    }

    override func layout() {
        super.layout()
        hideEnclosingScrollers()
    }

    func hideEnclosingScrollers() {
        var current: NSView? = self
        while let view = current {
            if let scrollView = view as? NSScrollView {
                suppress(scrollView)
                if observedScrollView !== scrollView {
                    observedScrollView = scrollView
                    scrollerObservation = scrollView.observe(\.hasVerticalScroller, options: [.new]) { [weak scrollView] _, _ in
                        guard let scrollView, scrollView.hasVerticalScroller else { return }
                        DispatchQueue.main.async {
                            scrollView.scrollerStyle = .overlay
                            scrollView.hasVerticalScroller = false
                            scrollView.verticalScroller?.alphaValue = 0
                            scrollView.verticalScroller?.isHidden = true
                        }
                    }
                }
                break
            }
            current = view.superview
        }
    }

    private func suppress(_ scrollView: NSScrollView) {
        if scrollView.scrollerStyle != .overlay {
            scrollView.scrollerStyle = .overlay
        }
        if scrollView.hasVerticalScroller {
            scrollView.hasVerticalScroller = false
        }
        if scrollView.hasHorizontalScroller {
            scrollView.hasHorizontalScroller = false
        }
        if let vScroller = scrollView.verticalScroller {
            vScroller.alphaValue = 0
            vScroller.isHidden = true
        }
        if let hScroller = scrollView.horizontalScroller {
            hScroller.alphaValue = 0
            hScroller.isHidden = true
        }
        scrollView.autohidesScrollers = true
    }
}

private struct ScrollMetrics: Equatable {
    let offsetY: CGFloat
    let contentHeight: CGFloat
    let containerHeight: CGFloat
}
