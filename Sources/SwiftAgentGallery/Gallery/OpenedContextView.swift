//
//  OpenedContextView.swift
//  SwiftAgentGallery
//

import SwiftAgentUI
import SwiftUI

/// A conversation opened from a file, in the inspector.
struct OpenedContextView: View {
    let document: OpenedContext
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(document.name, systemImage: "doc.text")
                    .font(.headline)
                Text("\(document.context.entries.count) entries · \(document.context.sections.count) sections")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Close", action: onClose)
            }
            .padding(12)
            Divider()
            AgentInspector(context: document.context)
        }
    }
}

// MARK: - Previews

#Preview("Opened context") {
    OpenedContextView(document: GalleryFixtures.openedContext, onClose: {})
        .frame(width: 1_000, height: 720)
}
