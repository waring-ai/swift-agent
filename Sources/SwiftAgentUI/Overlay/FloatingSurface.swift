//
//  FloatingSurface.swift
//  SwiftAgentUI
//
//  The look of anything floating over a canvas: Liquid Glass where the OS
//  has it, a material with a hairline and a soft shadow before that.
//

import SwiftUI

extension View {
    /// Floats the view over whatever is behind it, in a rounded glass or material surface.
    public func floatingSurface(cornerRadius: CGFloat = FloatingPanelMetrics.cornerRadius) -> some View {
        modifier(FloatingSurface(cornerRadius: cornerRadius))
    }
}

/// See `floatingSurface(cornerRadius:)`.
struct FloatingSurface: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, iOS 26.0, *) {
            content
                .clipShape(shape)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
        }
    }
}

/// A short label floating in a capsule, such as what a canvas shows and whether it is live.
public struct FloatingCaption<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .floatingSurface(cornerRadius: 14)
    }
}

extension FloatingCaption where Content == Label<Text, Image> {
    public init(_ title: String, systemImage: String) {
        self.init { Label(title, systemImage: systemImage) }
    }
}
