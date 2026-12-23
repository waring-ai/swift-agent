//
//  GalleryPlaceholder.swift
//  SwiftAgentGallery
//

import SwiftUI

/// What the detail column shows with nothing to show.
struct GalleryPlaceholder: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Previews

#Preview("Placeholder") {
    GalleryPlaceholder(
        title: "Pick a conversation",
        systemImage: "sidebar.left",
        message: "Choose a mocked scenario, or open a conversation saved as JSON."
    )
    .frame(width: 600, height: 400)
}
