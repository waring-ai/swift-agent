//
//  FloatingPanelEnvironment.swift
//  SwiftAgentUI
//
//  What a floating panel layout or modal tells the views inside it: how
//  much of the canvas its panels cover, how a panel closes itself, and
//  whether a modal is showing.
//

import SwiftUI

/// The sizes `FloatingPanelLayout` and `floatingSurface(cornerRadius:)` share.
public enum FloatingPanelMetrics {
    /// The gap between a floating panel and the edge of the canvas, and between panels.
    public static let margin: CGFloat = 12
    public static let cornerRadius: CGFloat = 18
}

/// Closes the floating panel a view is in; call it like a function.
public struct FloatingPanelDismissAction {
    private let action: () -> Void

    public init(_ action: @escaping () -> Void) {
        self.action = action
    }

    public func callAsFunction() {
        action()
    }
}

extension EnvironmentValues {
    /// How far each edge of the canvas is covered by floating panels and the bar, margins included. Zero outside a
    /// `FloatingPanelLayout`. A canvas keeps what matters inside these insets so no panel hides it.
    public var floatingPanelInsets: EdgeInsets {
        get { self[FloatingPanelInsetsKey.self] }
        set { self[FloatingPanelInsetsKey.self] = newValue }
    }

    /// Closes the floating panel the view is in; nil outside one. Panel headers show a close button when it is set.
    public var dismissFloatingPanel: FloatingPanelDismissAction? {
        get { self[FloatingPanelDismissKey.self] }
        set { self[FloatingPanelDismissKey.self] = newValue }
    }

    /// Whether the `floatingModal` a view is in is showing; false outside one. A modal's content stays alive while
    /// hidden, so a field inside one follows this to take focus when it shows and give it up when it hides, as
    /// `ChatComposer` does.
    public var isFloatingModalPresented: Bool {
        get { self[FloatingModalPresentedKey.self] }
        set { self[FloatingModalPresentedKey.self] = newValue }
    }
}

private struct FloatingPanelInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}

private struct FloatingPanelDismissKey: EnvironmentKey {
    static let defaultValue: FloatingPanelDismissAction? = nil
}

private struct FloatingModalPresentedKey: EnvironmentKey {
    static let defaultValue = false
}

/// A close button for the floating panel a view is in, or nothing outside one.
public struct FloatingPanelCloseButton: View {
    @Environment(\.dismissFloatingPanel) private var dismiss

    public init() {}

    public var body: some View {
        if let dismiss {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .background(Color.secondary.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Close")
            .accessibilityLabel("Close")
        }
    }
}
