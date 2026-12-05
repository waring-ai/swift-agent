//
//  FloatingPanelLayout.swift
//  SwiftAgentUI
//
//  A canvas that fills the space, such as a graph of agents or a document,
//  with panels floating over its leading and trailing edges and a bar along
//  the bottom. The canvas is never resized as panels come and go; it is told
//  how much of it they cover instead, so it can keep its content in view.
//

import SwiftUI

/// A full-size canvas with floating panels over its edges and a floating bar along the bottom.
///
/// Panels stay alive while hidden, so a draft, a scroll position or a selection inside one survives closing and
/// opening it. The canvas reads `floatingPanelInsets` from the environment to keep content clear of them, and each
/// panel gets a `dismissFloatingPanel` action that its header's close button uses.
///
/// In a narrow window, the leading panel narrows first; once there is no room for both, the trailing panel floats over
/// the leading one. When the space between the panels is narrower than `bottomMinWidth`, the bar spans the whole width
/// and the panels end above it.
public struct FloatingPanelLayout<Canvas: View, Leading: View, Trailing: View, Bottom: View>: View {
    @Binding private var isShowingLeading: Bool
    @Binding private var isShowingTrailing: Bool
    private let leadingWidth: CGFloat
    private let trailingWidth: CGFloat
    private let bottomMaxWidth: CGFloat
    private let bottomMinWidth: CGFloat
    private let canvas: Canvas
    private let leading: Leading
    private let trailing: Trailing
    private let bottom: Bottom

    @State private var bottomHeight: CGFloat = 0

    // MARK: - Init

    public init(
        isShowingLeading: Binding<Bool>,
        isShowingTrailing: Binding<Bool>,
        leadingWidth: CGFloat = 300,
        trailingWidth: CGFloat = 400,
        bottomMaxWidth: CGFloat = 760,
        bottomMinWidth: CGFloat = 440,
        @ViewBuilder canvas: () -> Canvas,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder bottom: () -> Bottom
    ) {
        _isShowingLeading = isShowingLeading
        _isShowingTrailing = isShowingTrailing
        self.leadingWidth = leadingWidth
        self.trailingWidth = trailingWidth
        self.bottomMaxWidth = bottomMaxWidth
        self.bottomMinWidth = bottomMinWidth
        self.canvas = canvas()
        self.leading = leading()
        self.trailing = trailing()
        self.bottom = bottom()
    }

    // MARK: - Body

    public var body: some View {
        GeometryReader { proxy in
            let widths = Self.fittedWidths(
                leading: leadingWidth,
                trailing: trailingWidth,
                available: proxy.size.width,
                showsTrailing: isShowingTrailing
            )
            let insets = coveredInsets(widths)
            let barSpansWidth = Self.barSpansWidth(
                available: proxy.size.width,
                insets: insets,
                minimum: bottomMinWidth
            )
            ZStack {
                canvas
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .environment(\.floatingPanelInsets, insets)
                bar(insets: barSpansWidth ? EdgeInsets() : insets)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                panels(widths)
                    .padding(.bottom, barSpansWidth ? insets.bottom : 0)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .clipped()
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: isShowingLeading)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: isShowingTrailing)
    }

    // MARK: - Parts

    private func panels(_ widths: (leading: CGFloat, trailing: CGFloat)) -> some View {
        HStack(spacing: 0) {
            leading
                .modifier(FloatingPanelChrome(
                    width: widths.leading,
                    edge: .leading,
                    isShowing: isShowingLeading,
                    dismiss: FloatingPanelDismissAction { isShowingLeading = false }
                ))
            Spacer(minLength: 0)
            trailing
                .modifier(FloatingPanelChrome(
                    width: widths.trailing,
                    edge: .trailing,
                    isShowing: isShowingTrailing,
                    dismiss: FloatingPanelDismissAction { isShowingTrailing = false }
                ))
        }
        .padding(FloatingPanelMetrics.margin)
    }

    private func bar(insets: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            bottom
                .frame(minWidth: 0, maxWidth: bottomMaxWidth)
                .background(
                    GeometryReader { bar in
                        Color.clear.preference(key: FloatingBarHeightKey.self, value: bar.size.height)
                    }
                )
        }
        .frame(maxWidth: .infinity)
        .padding(.leading, insets.leading + FloatingPanelMetrics.margin)
        .padding(.trailing, insets.trailing + FloatingPanelMetrics.margin)
        .padding(.bottom, FloatingPanelMetrics.margin)
        .onPreferenceChange(FloatingBarHeightKey.self) { bottomHeight = $0 }
    }

    // MARK: - Layout

    /// The panels' widths in `available` points. Each fits inside the margins. While the trailing panel shows, the
    /// leading one narrows to leave the canvas `minimumCanvas`, down to `minimumLeading`; narrower than that, it keeps
    /// its width and the trailing panel floats over it.
    static func fittedWidths(
        leading: CGFloat,
        trailing: CGFloat,
        available: CGFloat,
        showsTrailing: Bool,
        minimumCanvas: CGFloat = 160,
        minimumLeading: CGFloat = 220
    ) -> (leading: CGFloat, trailing: CGFloat) {
        let margin = FloatingPanelMetrics.margin
        let inside = max(0, available - margin * 2)
        let trailingWidth = min(trailing, inside)
        let fullLeading = min(leading, inside)
        guard showsTrailing else { return (fullLeading, trailingWidth) }
        let room = inside - trailingWidth - margin - minimumCanvas
        let leadingWidth = room >= min(leading, minimumLeading) ? min(leading, room) : fullLeading
        return (leadingWidth, trailingWidth)
    }

    /// Whether the bar is too cramped between the panels, and should span the width under them instead.
    static func barSpansWidth(available: CGFloat, insets: EdgeInsets, minimum: CGFloat) -> Bool {
        available - insets.leading - insets.trailing - FloatingPanelMetrics.margin * 2 < minimum
    }

    private func coveredInsets(_ widths: (leading: CGFloat, trailing: CGFloat)) -> EdgeInsets {
        let margin = FloatingPanelMetrics.margin
        return EdgeInsets(
            top: 0,
            leading: isShowingLeading ? widths.leading + margin : 0,
            bottom: bottomHeight > 0 ? bottomHeight + margin : 0,
            trailing: isShowingTrailing ? widths.trailing + margin : 0
        )
    }
}

// MARK: - Convenience inits

extension FloatingPanelLayout where Leading == EmptyView {
    /// A canvas with a trailing panel and a bottom bar.
    public init(
        isShowingTrailing: Binding<Bool>,
        trailingWidth: CGFloat = 400,
        bottomMaxWidth: CGFloat = 760,
        @ViewBuilder canvas: () -> Canvas,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder bottom: () -> Bottom
    ) {
        self.init(
            isShowingLeading: .constant(false),
            isShowingTrailing: isShowingTrailing,
            trailingWidth: trailingWidth,
            bottomMaxWidth: bottomMaxWidth,
            canvas: canvas,
            leading: { EmptyView() },
            trailing: trailing,
            bottom: bottom
        )
    }
}

extension FloatingPanelLayout where Leading == EmptyView, Bottom == EmptyView {
    /// A canvas with a trailing panel.
    public init(
        isShowingTrailing: Binding<Bool>,
        trailingWidth: CGFloat = 400,
        @ViewBuilder canvas: () -> Canvas,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            isShowingTrailing: isShowingTrailing,
            trailingWidth: trailingWidth,
            canvas: canvas,
            trailing: trailing,
            bottom: { EmptyView() }
        )
    }
}

// MARK: - Panel chrome

/// A full-height floating panel that slides in from its edge, and stays alive while hidden.
private struct FloatingPanelChrome: ViewModifier {
    let width: CGFloat
    let edge: HorizontalEdge
    let isShowing: Bool
    let dismiss: FloatingPanelDismissAction

    func body(content: Content) -> some View {
        content
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .floatingSurface()
            .environment(\.dismissFloatingPanel, dismiss)
            .offset(x: isShowing ? 0 : (edge == .leading ? -36 : 36))
            .opacity(isShowing ? 1 : 0)
            .allowsHitTesting(isShowing)
            .accessibilityHidden(!isShowing)
            .frame(width: isShowing ? width : 0, alignment: edge == .leading ? .leading : .trailing)
    }
}

private struct FloatingBarHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Previews

#Preview("Floating panels") {
    struct Demo: View {
        @State private var leading = true
        @State private var trailing = true

        var body: some View {
            FloatingPanelLayout(isShowingLeading: $leading, isShowingTrailing: $trailing) {
                InsetsProbe()
            } leading: {
                Text("Leading").frame(maxWidth: .infinity, maxHeight: .infinity)
            } trailing: {
                VStack {
                    HStack { Spacer(); FloatingPanelCloseButton() }
                    Spacer()
                }
                .padding()
            } bottom: {
                Text("Bar").padding().frame(maxWidth: .infinity).floatingSurface()
            }
        }
    }

    struct InsetsProbe: View {
        @Environment(\.floatingPanelInsets) private var insets

        var body: some View {
            Color.gray.opacity(0.15)
                .overlay(Rectangle().stroke(.blue).padding(insets))
        }
    }

    return Demo().frame(width: 1_000, height: 600)
}
