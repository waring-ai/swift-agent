//
//  FloatingModal.swift
//  SwiftAgentUI
//
//  A floating surface that drops from the top centre of the view it covers,
//  over a dimmed backdrop, such as a chat with one agent summoned over an
//  app. Like the floating panels it stays alive while hidden.
//

import SwiftUI

extension View {
    /// Presents `content` in a floating surface that drops from the top centre of this view while `isPresented`.
    ///
    /// The surface is `width` by `height` points, shrunk to fit inside the margins. A click on the dimmed backdrop,
    /// Escape when `dismissesOnEscape`, or a `FloatingPanelCloseButton` inside it, such as the one in
    /// `AgentChatHeader`, sets `isPresented` to false. The content stays alive while hidden, so a draft or a scroll
    /// position survives closing it; it can read `isFloatingModalPresented` to take or give up keyboard focus.
    ///
    /// Apply it to the root of a window for an overlay centred on the whole window.
    public func floatingModal<Content: View>(
        isPresented: Binding<Bool>,
        width: CGFloat = 640,
        height: CGFloat = 560,
        dismissesOnEscape: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        modifier(FloatingModal(
            isPresented: isPresented,
            size: CGSize(width: width, height: height),
            dismissesOnEscape: dismissesOnEscape,
            panel: content()
        ))
    }
}

/// See `floatingModal(isPresented:width:height:dismissesOnEscape:content:)`.
struct FloatingModal<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let size: CGSize
    let dismissesOnEscape: Bool
    let panel: Panel

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { proxy in
                    let fitted = Self.fittedSize(size, in: proxy.size)
                    ZStack(alignment: .top) {
                        backdrop
                        surface(fitted)
                        escapeShortcut
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.86), value: isPresented)
            }
    }

    // MARK: - Parts

    private var backdrop: some View {
        Color.black
            .opacity(isPresented ? 0.18 : 0)
            .contentShape(Rectangle())
            .onTapGesture { isPresented = false }
            .allowsHitTesting(isPresented)
            .accessibilityHidden(true)
    }

    private func surface(_ fitted: CGSize) -> some View {
        panel
            .frame(width: fitted.width, height: fitted.height)
            .floatingSurface()
            .environment(\.dismissFloatingPanel, FloatingPanelDismissAction { isPresented = false })
            .environment(\.isFloatingModalPresented, isPresented)
            .accessibilityAddTraits(.isModal)
            .scaleEffect(isPresented ? 1 : 0.96, anchor: .top)
            .offset(y: isPresented ? 0 : -28)
            .opacity(isPresented ? 1 : 0)
            .allowsHitTesting(isPresented)
            .accessibilityHidden(!isPresented)
            .padding(.top, FloatingPanelMetrics.margin)
    }

    /// Escape closes the surface. A button that isn't there while hidden, so Escape means nothing else then.
    @ViewBuilder
    private var escapeShortcut: some View {
        if isPresented && dismissesOnEscape {
            Button("Close") { isPresented = false }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Layout

    /// `preferred` shrunk to fit `available` inside the margins: one at the top, one at each side and one below.
    static func fittedSize(_ preferred: CGSize, in available: CGSize) -> CGSize {
        let margin = FloatingPanelMetrics.margin
        return CGSize(
            width: max(0, min(preferred.width, available.width - margin * 2)),
            height: max(0, min(preferred.height, available.height - margin * 2))
        )
    }
}

// MARK: - Previews

#Preview("Floating modal") {
    struct Demo: View {
        @State private var isPresented = true

        var body: some View {
            Button("Show") { isPresented = true }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.gray.opacity(0.15))
                .floatingModal(isPresented: $isPresented, width: 480, height: 320) {
                    VStack {
                        HStack {
                            Text("Floating modal").font(.headline)
                            Spacer()
                            FloatingPanelCloseButton()
                        }
                        Spacer()
                    }
                    .padding()
                }
        }
    }

    return Demo().frame(width: 900, height: 600)
}
